local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

local layout = require("hood-core.layout")
local vkConvert = require("hood-vk.convert")
local memory = require("hood-vk.memory")
local pass = require("hood-vk.pass")

local VKTextureView = require("hood-vk.texture_view")

--- Free an image and, when it has memory of its own, that memory: what a destruction defers.
--- A swapchain image has no memory of its own, and leaves with its swapchain.
---@param device hood-vk.Device
---@param handle vk.ffi.Image
---@param deviceMemory hood-vk.Memory?
local function freeTexture(device, handle, deviceMemory)
	device.handle:destroyImage(handle)

	if deviceMemory ~= nil then
		memory.free(device, deviceMemory)
	end
end

-- How many textures there were. The driver may give a new image the handle of one that is gone, so a handle
-- does not tell them apart.
local _serial = 0

---@class hood-vk.Texture: hood.Texture
---@field serial number? # Nothing for an image of a swapchain
---@field handle vk.ffi.Image
---@field memory hood-vk.Memory?
---@field format number
---@field width number?
---@field height number?
---@field viewType number
---@field isDepth boolean?
---@field isTransient boolean? # Whether nothing reads it after the pass that draws it
---@field usage number
---@field layout number? # Where the image currently is, as recorded by hood-vk.image
---@field isSwapchain boolean?
---@field swapchain hood-vk.Swapchain?
---@field swapchainImageIdx integer? 0-based index into the swapchain images, set when isSwapchain is true
---@field device hood-vk.Device
---@field _viewCache table<integer, hood-vk.TextureView>?
local VKTexture = {}
VKTexture.__index = VKTexture

---@param extents hood.TextureExtents
local function viewTypeFromExtents(extents)
	if extents.dim == "3d" then
		return vk.ImageViewType.TYPE_3D
	elseif extents.dim == "2d" and (extents.count and extents.count > 1) then
		return vk.ImageViewType.TYPE_2D_ARRAY
	elseif extents.dim == "2d" then
		return vk.ImageViewType.TYPE_2D
	elseif extents.dim == "1d" and (extents.count and extents.count > 1) then
		return vk.ImageViewType.TYPE_1D_ARRAY
	elseif extents.dim == "1d" then
		return vk.ImageViewType.TYPE_1D
	else
		error("Unsupported texture dimension: " .. tostring(extents.dim))
	end
end

---@param device hood-vk.Device
---@param descriptor hood.TextureDescriptor
---@return hood-vk.Texture
function VKTexture.new(device, descriptor)
	local samples = vkConvert.sampleCount[descriptor.sampleCount or 1]
	if not samples then
		error("Unsupported sample count: " .. tostring(descriptor.sampleCount))
	end

	-- An extents naming no count is one layer; reading it straight off makes an image with none.
	local layers = descriptor.extents.dim ~= "3d" and (descriptor.extents.count or 1) or 1
	local isDepth = layout.isDepthFormat(descriptor.format)

	---@type number
	local vkUsage = 0
	for _, usage in ipairs(descriptor.usages) do
		local flag = vkConvert.textureUsage[usage]
		if usage == "RENDER_ATTACHMENT" and isDepth then
			flag = vk.ImageUsageFlagBits.DEPTH_STENCIL_ATTACHMENT
		end

		vkUsage = bit.bor(vkUsage, flag)
	end

	assert(descriptor.format, "Texture format must be specified")
	local format = device:toVkFormat(descriptor.format)

	local handle = device.handle:createImage({
		imageType = vkConvert.textureType[descriptor.extents.dim],
		format = format,
		extent = {
			width = descriptor.extents.width,
			height = descriptor.extents.height,
			depth = descriptor.extents.depth or 1,
		},
		mipLevels = descriptor.mipLevelCount or 1,
		arrayLayers = layers,
		samples = samples,
		tiling = vk.ImageTiling.OPTIMAL,
		usage = vkUsage,
		sharingMode = vk.SharingMode.EXCLUSIVE,
		initialLayout = vk.ImageLayout.UNDEFINED,
	})

	-- Device-local, falling back to the types beside it if the first heap has no room. An image that
	-- lives for a pass takes memory that is only there if the GPU runs out of tile to keep it in.
	local requirements = device.handle:getImageMemoryRequirements(handle)
	local isTransient = bit.band(vkUsage, vk.ImageUsageFlagBits.TRANSIENT_ATTACHMENT) ~= 0
	local imageMemory = memory.allocate(device, requirements, vk.MemoryPropertyFlagBits.DEVICE_LOCAL,
		isTransient and vk.MemoryPropertyFlagBits.LAZILY_ALLOCATED or 0, "image")

	device.handle:bindImageMemory(handle, imageMemory.memory, imageMemory.offset)

	_serial = _serial + 1

	return setmetatable({
		device = device,
		handle = handle,
		serial = _serial,
		memory = imageMemory,
		format = format,
		textureFormat = descriptor.format,
		levels = descriptor.mipLevelCount or 1,
		width = descriptor.extents.width,
		height = descriptor.extents.height,
		isDepth = isDepth,
		isTransient = isTransient,
		viewType = viewTypeFromExtents(descriptor.extents),
		usage = vkUsage,
		layout = vk.ImageLayout.UNDEFINED,
	}, VKTexture)
end

---@param device hood-vk.Device
---@param swapchain hood-vk.Swapchain
---@param handle vk.ffi.Image
---@param format number
---@param width number
---@param height number
---@param swapchainImageIdx integer 0-based index into the swapchain's images
function VKTexture.fromSwapchainImg(device, swapchain, handle, format, width, height, swapchainImageIdx)
	return setmetatable({
		device = device,
		swapchain = swapchain,
		handle = handle,
		format = format,
		textureFormat = vkConvert.from.textureFormat[format],
		width = width,
		height = height,
		isSwapchain = true,
		swapchainImageIdx = swapchainImageIdx,
		viewType = vk.ImageViewType.TYPE_2D,
	}, VKTexture)
end

---@param self hood-vk.Texture
function VKTexture:destroy()
	if self.isSwapchain or self.destroyed then return end
	self.destroyed = true

	local device, handle, memory = self.device, self.handle, self.memory

	pass.dropFramebuffers(device, self.serial)

	-- A frame that is still drawing with this image must finish before the driver lets it go.
	self.device.queue:defer(freeTexture, device, handle, memory)
end

---@param descriptor hood.TextureViewDescriptor?
function VKTexture:createView(descriptor)
	-- A swapchain image already has a view, so one is wrapped and cached rather than created.
	if self.isSwapchain and self.swapchain then
		self._viewCache = self._viewCache or {}
		local idx = self.swapchainImageIdx --[[@as integer]]
		local cached = self._viewCache[idx]
		if not cached then
			local rawHandle = self.swapchain.imageViews[idx + 1]
			-- descriptor is ignored for swapchain views (uses pre-created config)
			cached = VKTextureView.fromHandle(self.device, self, rawHandle, nil)
			self._viewCache[idx] = cached
		end
		return cached
	end
	return VKTextureView.new(self.device, self, descriptor or {})
end

return VKTexture
