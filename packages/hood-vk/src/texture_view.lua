local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras
local vkConversions = require("hood-vk.convert")

--- Free an image view: what a destruction defers, rather than a closure.
---@param device hood-vk.Device
---@param handle vk.ffi.ImageView
local function freeView(device, handle)
	device.handle:destroyImageView(handle)
end

---@class hood-vk.TextureView: hood.TextureView
---@field handle vk.ffi.ImageView
---@field texture hood-vk.Texture
---@field baseArrayLayer integer
---@field layerCount integer
---@field levelCount integer?
---@field baseMipLevel integer?
---@field _fromSwapchain boolean
---@field device hood-vk.Device
local VKTextureView = {}
VKTextureView.__index = VKTextureView

---@param device hood-vk.Device
---@param texture hood-vk.Texture
---@param descriptor hood.TextureViewDescriptor
function VKTextureView.new(device, texture, descriptor)
	local viewType ---@type number
	if descriptor.dimension then
		viewType = vkConversions.textureViewType[descriptor.dimension]
			or error("hood: unsupported texture view dimension: " .. tostring(descriptor.dimension))
	else -- Infer from texture type
		viewType = texture.viewType
	end

	local format ---@type number
	if descriptor.format then
		format = device:toVkFormat(descriptor.format)
	else -- Infer from texture format
		format = texture.format
	end

	local aspect ---@type number
	if descriptor.aspect then
		aspect = vkConversions.textureAspect[descriptor.aspect]
	else -- Infer from texture format
		if texture.isDepth then
			aspect = vk.ImageAspectFlagBits.DEPTH
		else
			aspect = vk.ImageAspectFlagBits.COLOR
		end
	end

	local layerCount = descriptor.layerCount or vk.REMAINING_ARRAY_LAYERS
	local levelCount = descriptor.levelCount or (texture.levels or 1) - (descriptor.baseMipLevel or 0)

	local handle = device.handle:createImageView({
		image = texture.handle,
		viewType = viewType,
		format = format,
		subresourceRange = {
			aspectMask = aspect,
			baseMipLevel = descriptor.baseMipLevel or 0,
			levelCount = levelCount,
			baseArrayLayer = descriptor.baseArrayLayer or 0,
			layerCount = layerCount,
		},
		components = nil -- TODO: Support swizzling
	})

	return setmetatable({
		device = device,
		handle = handle,
		texture = texture,
		levelCount = levelCount,
		baseMipLevel = descriptor.baseMipLevel or 0,
		baseArrayLayer = descriptor.baseArrayLayer or 0,
		layerCount = layerCount,
	}, VKTextureView)
end

--- Wrap an existing VkImageView handle (e.g. from a swapchain's pre-created views)
--- without creating a new Vulkan image view.
---@param device hood-vk.Device
---@param texture hood-vk.Texture
---@param handle vk.ffi.ImageView
---@param descriptor hood.TextureViewDescriptor?
---@return hood-vk.TextureView
function VKTextureView.fromHandle(device, texture, handle, descriptor)
	return setmetatable({
		device = device,
		handle = handle,
		texture = texture,
		baseArrayLayer = descriptor and descriptor.baseArrayLayer or 0,
		layerCount = (descriptor and descriptor.layerCount) or vk.REMAINING_ARRAY_LAYERS,
		_fromSwapchain = true,
	}, VKTextureView)
end

---@param self hood-vk.TextureView
function VKTextureView:destroy()
	if self._fromSwapchain or self.destroyed then return end
	self.destroyed = true

	local device, handle = self.device, self.handle

	self.device.queue:defer(freeView, device, handle)
end

return VKTextureView
