local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

--- Render passes and framebuffers.
---
--- A pipeline is created against a render pass and a framebuffer pairs one with the images a
--- draw renders into. Both are described the same way by a pipeline, which knows the formats it
--- was made for, and a frame, which knows the textures.
local pass = {}

---@class hood-vk.AttachmentSpec
---@field format number # number
---@field loadOp number # vk.AttachmentLoadOp
---@field initialLayout number # number
---@field finalLayout number # number
---@field sampled boolean # Whether the attachment can be sampled, which decides the layout it ends in
---@field begin number? # What it starts with, see `pass.beginning`
---@field transient boolean? # Whether what the pass leaves in it is dropped rather than stored

--- How an attachment starts, as one number: what is done with what is in it, and the layout that is in.
---@param spec hood-vk.AttachmentSpec
---@return number
function pass.beginning(spec)
	return tonumber(spec.initialLayout) * 4 + tonumber(spec.loadOp)
end

--- What makes two render passes interchangeable.
---
--- Vulkan pairs a pipeline with a framebuffer when the pass is *compatible*: same attachment
--- count, same formats and sample counts, same number of views. Load and store ops are not part
--- of it, so a pipeline made for a format is drawn with in any pass of that format. But they are part of
--- what a pass does, so one that loads is not the one that clears.
---
--- The layouts a pass names are part of it, though: a pass ending an attachment in
--- SHADER_READ_ONLY_OPTIMAL may only be used with an image created to be sampled
--- (VUID-vkCmdBeginRenderPass-initialLayout-00897). So a pass is keyed by its attachments and
--- whether each is sampled, and by whether the depth is stored, since one that is not would lose what
--- another pass was going to load.
---@param colorAttachments hood-vk.AttachmentSpec[]
---@param depthAttachment hood-vk.AttachmentSpec?
---@return string
function pass.signature(colorAttachments, depthAttachment)
	local parts = {}

	for i = 1, #colorAttachments do
		local spec = colorAttachments[i]
		parts[i] = tostring(spec.format) .. (spec.sampled and "s" or "r") .. tostring(pass.beginning(spec))
	end

	if depthAttachment then
		parts[#parts + 1] = "d"
		parts[#parts + 1] = tostring(depthAttachment.format) .. (depthAttachment.sampled and "s" or "r")
			.. (depthAttachment.transient and "t" or "") .. tostring(pass.beginning(depthAttachment))
	end

	return table.concat(parts, ",")
end

--- Define, or reuse, the render pass for a set of attachments. Passes are cached on the device
--- by signature, so rendering the same configuration every frame defines one pass.
---@param device hood-vk.Device
---@param colorAttachments hood-vk.AttachmentSpec[]
---@param depthAttachment hood-vk.AttachmentSpec?
---@return vk.ffi.RenderPass
function pass.define(device, colorAttachments, depthAttachment)
	local signature = pass.signature(colorAttachments, depthAttachment)
	local cached = device._renderPassCache[signature]

	if cached then
		return cached
	end

	---@type vk.AttachmentDescription[]
	local attachmentDescs = {}
	---@type vk.AttachmentReference[]
	local colorRefs = {}
	local depthRef = nil
	local hasDepth = depthAttachment ~= nil

	for i = 1, #colorAttachments do
		local spec = colorAttachments[i]

		attachmentDescs[#attachmentDescs + 1] = {
			format = spec.format,
			samples = vk.SampleCountFlagBits.COUNT_1,
			loadOp = spec.loadOp,
			storeOp = vk.AttachmentStoreOp.STORE,
			stencilLoadOp = vk.AttachmentLoadOp.DONT_CARE,
			stencilStoreOp = vk.AttachmentStoreOp.DONT_CARE,
			initialLayout = spec.initialLayout,
			finalLayout = spec.finalLayout,
		}
		colorRefs[#colorRefs + 1] = {
			attachment = #attachmentDescs - 1,
			layout = vk.ImageLayout.COLOR_ATTACHMENT_OPTIMAL,
		}
	end

	if depthAttachment then
		attachmentDescs[#attachmentDescs + 1] = {
			format = depthAttachment.format,
			samples = vk.SampleCountFlagBits.COUNT_1,
			loadOp = depthAttachment.loadOp,
			storeOp = depthAttachment.transient and vk.AttachmentStoreOp.DONT_CARE or vk.AttachmentStoreOp.STORE,
			stencilLoadOp = vk.AttachmentLoadOp.DONT_CARE,
			stencilStoreOp = vk.AttachmentStoreOp.DONT_CARE,
			initialLayout = depthAttachment.initialLayout,
			finalLayout = depthAttachment.finalLayout,
		}
		depthRef = {
			attachment = #attachmentDescs - 1,
			layout = vk.ImageLayout.DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
		}
	end

	local stageMask = vk.PipelineStageFlagBits.COLOR_ATTACHMENT_OUTPUT
	local accessMask = bit.bor(vk.AccessFlags.COLOR_ATTACHMENT_READ, vk.AccessFlags.COLOR_ATTACHMENT_WRITE)

	if hasDepth then
		stageMask = bit.bor(stageMask, vk.PipelineStageFlagBits.EARLY_FRAGMENT_TESTS,
			vk.PipelineStageFlagBits.LATE_FRAGMENT_TESTS)
		accessMask = bit.bor(accessMask, vk.AccessFlags.DEPTH_STENCIL_ATTACHMENT_READ,
			vk.AccessFlags.DEPTH_STENCIL_ATTACHMENT_WRITE)
	end

	local handle = device.handle:createRenderPass({
		attachments = attachmentDescs,
		subpasses = {
			{
				pipelineBindPoint = vk.PipelineBindPoint.GRAPHICS,
				colorAttachments = colorRefs,
				depthStencilAttachment = depthRef,
			},
		},
		dependencies = {
			{
				srcSubpass = vk.SUBPASS_EXTERNAL,
				dstSubpass = 0,
				srcStageMask = stageMask,
				dstStageMask = stageMask,
				srcAccessMask = accessMask,
				dstAccessMask = accessMask,
			},
		},
	})

	device._renderPassCache[signature] = handle

	return handle
end

--- What tells one attachment from another: the texture, and the layer and level of it which are drawn to.
---@param view hood-vk.TextureView
---@return number
function pass.attachmentKey(view)
	return view.texture.serial * 65536 + view.baseArrayLayer * 16 + (view.baseMipLevel or 0)
end

--- The framebuffer pairing a render pass with one frame's images, cached by what it was made from.
---@param device hood-vk.Device
---@param renderPass vk.ffi.RenderPass
---@param attachments vk.ffi.ImageView[] # one per attachment, in pass order
---@param keys number[] # What each of them is, see `pass.attachmentKey`
---@param width number
---@param height number
---@return vk.ffi.Framebuffer
function pass.framebuffer(device, renderPass, attachments, keys, width, height)
	local name = tostring(renderPass) .. "," .. width .. "," .. height .. "," .. table.concat(keys, ",")
	local cached = device._framebufferCache[name]
	if cached then return cached.handle end

	local framebuffer = device.handle:createFramebuffer({
		renderPass = renderPass, attachmentCount = #keys, pAttachments = attachments,
		width = width, height = height, layers = 1,
	})

	local serials = {}
	for i = 1, #keys do serials[i] = math.floor(keys[i] / 65536) end
	device._framebufferCache[name] = { handle = framebuffer, serials = serials }

	return framebuffer
end

---@param device hood-vk.Device
---@param framebuffer vk.ffi.Framebuffer
local function freeFramebuffer(device, framebuffer)
	device.handle:destroyFramebuffer(framebuffer)
end

--- Lets go of the framebuffers of a texture that is gone.
---@param device hood-vk.Device
---@param serial number
function pass.dropFramebuffers(device, serial)
	for name, framebuffer in pairs(device._framebufferCache) do
		for _, used in ipairs(framebuffer.serials) do
			if used == serial then
				device.queue:defer(freeFramebuffer, device, framebuffer.handle)
				device._framebufferCache[name] = nil
				break
			end
		end
	end
end

return pass
