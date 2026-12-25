local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

--- Image layout transitions.
---
--- Moving an image to the layout its next use needs requires a barrier naming the stage and
--- access that produced its current contents, and both follow from the layout alone.
---
--- One layout is tracked per texture, and every barrier covers the whole subresource range: a
--- descriptor covers all of a view's layers, so a layer left in the wrong layout reads as
--- nothing.
local image = {}

-- A transition is recorded and copied by the driver before the next one starts, so the struct it
-- is described by is the module's: made per transition it is an allocation on every frame that
-- moves an image, which a readback does twice.
local transitionBarriers = vk.ImageMemoryBarrierArray(1)

--- VK_QUEUE_FAMILY_IGNORED: hood does not share images between queues.
image.QUEUE_FAMILY_IGNORED = 0xFFFFFFFF

---@type table<number, { stage: number, access: number }>
local producers = {
	[vk.ImageLayout.UNDEFINED] = { stage = vk.PipelineStageFlagBits.TOP_OF_PIPE, access = 0 },
	[vk.ImageLayout.SHADER_READ_ONLY_OPTIMAL] = {
		stage = vk.PipelineStageFlagBits.FRAGMENT_SHADER,
		access = vk.AccessFlags.SHADER_READ,
	},
	[vk.ImageLayout.COLOR_ATTACHMENT_OPTIMAL] = {
		stage = vk.PipelineStageFlagBits.COLOR_ATTACHMENT_OUTPUT,
		access = vk.AccessFlags.COLOR_ATTACHMENT_WRITE,
	},
	[vk.ImageLayout.DEPTH_STENCIL_ATTACHMENT_OPTIMAL] = {
		stage = bit.bor(vk.PipelineStageFlagBits.EARLY_FRAGMENT_TESTS,
			vk.PipelineStageFlagBits.LATE_FRAGMENT_TESTS),
		access = bit.bor(vk.AccessFlags.DEPTH_STENCIL_ATTACHMENT_READ,
			vk.AccessFlags.DEPTH_STENCIL_ATTACHMENT_WRITE),
	},
	[vk.ImageLayout.TRANSFER_DST_OPTIMAL] = {
		stage = vk.PipelineStageFlagBits.TRANSFER,
		access = vk.AccessFlags.TRANSFER_WRITE,
	},
	[vk.ImageLayout.TRANSFER_SRC_OPTIMAL] = {
		stage = vk.PipelineStageFlagBits.TRANSFER,
		access = vk.AccessFlags.TRANSFER_READ,
	},
	[vk.ImageLayout.GENERAL] = {
		stage = vk.PipelineStageFlagBits.COMPUTE_SHADER,
		access = bit.bor(vk.AccessFlags.SHADER_READ, vk.AccessFlags.SHADER_WRITE),
	},
}

--- The layout a texture is in before anything has been recorded against it.
---@param texture hood-vk.Texture
---@return number
function image.currentLayout(texture)
	return texture.layout or vk.ImageLayout.UNDEFINED
end

--- Record the barrier that moves `texture` into `newLayout`, and remember it.
---
--- A texture already there is left alone: the barrier would be a no-op, and naming the real old
--- layout is what stops the driver discarding contents it is about to read.
---@param device hood-vk.Device
---@param commandBuffer vk.ffi.CommandBuffer
---@param texture hood-vk.Texture
---@param newLayout number
---@param dstStage number # The stage that will next touch the image
---@param dstAccess number # What that stage will do with it
---@param aspect number? defaults to colour; depth attachments pass DEPTH
---@return boolean transitioned
function image.transition(device, commandBuffer, texture, newLayout, dstStage, dstAccess, aspect)
	local oldLayout = image.currentLayout(texture)

	if oldLayout == newLayout then
		return false
	end

	local producer = producers[oldLayout]
	local barrier = transitionBarriers[0]
	barrier.srcAccessMask = producer.access
	barrier.dstAccessMask = dstAccess
	barrier.oldLayout = oldLayout
	barrier.newLayout = newLayout
	barrier.srcQueueFamilyIndex = image.QUEUE_FAMILY_IGNORED
	barrier.dstQueueFamilyIndex = image.QUEUE_FAMILY_IGNORED
	barrier.image = texture.handle

	barrier.subresourceRange.aspectMask = aspect or vk.ImageAspectFlagBits.COLOR
	barrier.subresourceRange.baseMipLevel = 0
	barrier.subresourceRange.levelCount = vk.REMAINING_MIP_LEVELS
	barrier.subresourceRange.baseArrayLayer = 0
	barrier.subresourceRange.layerCount = vk.REMAINING_ARRAY_LAYERS

	device.handle.v1_0.vkCmdPipelineBarrier(commandBuffer, producer.stage, dstStage,
		0, 0, nil, 0, nil, 1, transitionBarriers)

	texture.layout = newLayout

	return true
end

--- The layout a texture rests in when nothing holds it: what a shader reads if it can be
--- sampled, an attachment layout otherwise (VUID-VkImageMemoryBarrier-oldLayout-01211).
---@param texture hood-vk.Texture
---@return number
function image.restingLayout(texture)
	if bit.band(texture.usage, vk.ImageUsageFlagBits.SAMPLED) ~= 0 then
		return vk.ImageLayout.SHADER_READ_ONLY_OPTIMAL
	end

	if texture.isDepth then
		return vk.ImageLayout.DEPTH_STENCIL_ATTACHMENT_OPTIMAL
	end

	if bit.band(texture.usage, vk.ImageUsageFlagBits.COLOR_ATTACHMENT) ~= 0 then
		return vk.ImageLayout.COLOR_ATTACHMENT_OPTIMAL
	end

	-- A texture that is only written to or copied.
	return vk.ImageLayout.GENERAL
end

--- The layouts a render pass leaves its attachments in. A pass that loads an attachment has to
--- name the layout it loads from, and a descriptor names the layout its view must be in, so an
--- attachment ends where its next reader expects it.
---@param view hood-vk.TextureView
---@param isSwapchain boolean
---@param op hood.LoadOp|hood.DepthOp
---@return number initialLayout, number finalLayout
function image.passLayouts(view, isSwapchain, op)
	local texture = view.texture

	if isSwapchain then
		-- A pass that loads goes on after another one of this frame, which left it like this.
		return op.type == "clear" and vk.ImageLayout.UNDEFINED or vk.ImageLayout.PRESENT_SRC_KHR,
			vk.ImageLayout.PRESENT_SRC_KHR
	end

	local finalLayout = image.restingLayout(texture)

	local current = image.currentLayout(texture)
	local initial = vk.ImageLayout.UNDEFINED

	if current ~= vk.ImageLayout.UNDEFINED then
		-- Loading reuses whatever layout it is already in; anything else is written from scratch.
		initial = op.type == "clear" and vk.ImageLayout.UNDEFINED or current
	end

	return initial, finalLayout
end

--- Record a barrier that makes writes visible without moving the image, for when the layout is
--- already right and only the dependency is missing. A render pass cannot record this itself:
--- barriers are not recordable within one.
---@param device hood-vk.Device
---@param commandBuffer vk.ffi.CommandBuffer
---@param scratch vk.ffi.ImageMemoryBarrier[] # A one-element array to fill in
---@param texture hood-vk.Texture
---@param layout number
---@param srcStage number
---@param srcAccess number
---@param dstAccess number
---@param dstStage number
---@param aspect number
---@param layerCount number
function image.barrier(device, commandBuffer, scratch, texture, layout, srcStage, srcAccess,
	dstAccess, dstStage, aspect, layerCount)
	local barrier = scratch[0]
	barrier.srcAccessMask = srcAccess
	barrier.dstAccessMask = dstAccess
	barrier.oldLayout = layout
	barrier.newLayout = layout
	barrier.srcQueueFamilyIndex = image.QUEUE_FAMILY_IGNORED
	barrier.dstQueueFamilyIndex = image.QUEUE_FAMILY_IGNORED
	barrier.image = texture.handle

	barrier.subresourceRange.aspectMask = aspect
	barrier.subresourceRange.baseMipLevel = 0
	barrier.subresourceRange.levelCount = 1
	barrier.subresourceRange.baseArrayLayer = 0
	barrier.subresourceRange.layerCount = layerCount

	device.handle.v1_0.vkCmdPipelineBarrier(commandBuffer, srcStage, dstStage, 0, 0, nil, 0, nil, 1, scratch)
end

--- Call `fn(arg, texture)` for every texture bound as a storage texture across the given bind
--- groups, which is the only place a dispatch states the images it writes.
---@param bindGroups table<number, hood-vk.BindGroup>
---@param fn fun(arg: any, texture: hood-vk.Texture)
---@param arg any
function image.eachStorageTexture(bindGroups, fn, arg)
	for _, bindGroup in pairs(bindGroups) do
		for _, entry in ipairs(bindGroup.entries) do
			if entry.type == "storageTexture" then
				fn(arg, (entry.texture --[[@as hood-vk.TextureView]]).texture)
			end
		end
	end
end

return image
