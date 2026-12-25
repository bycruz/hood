local ffi = require("ffi")
local wgpu = require("webgpu")

local TextureView = require("hood-webgpu.texture_view")
local convert = require("hood-webgpu.convert")
local layout = require("hood-core.layout")

local C = ffi.C

---@class hood-webgpu.Texture: hood.Texture
---@field handle ffi.cdata*
---@field device hood-webgpu.Device
---@field format hood.TextureFormat
---@field dim hood.TextureDimension
---@field width number
---@field height number
---@field levels number
---@field layers number # Array layers, 1 for a 3D texture
---@field isDepth boolean
---@field isTransient boolean # Nothing reads what a pass leaves in it
---@field swapchain hood-webgpu.Swapchain?
---@field destroyed boolean?
local Texture = {}
Texture.__index = Texture

---@param device hood-webgpu.Device
---@param descriptor hood.TextureDescriptor
---@return hood-webgpu.Texture
function Texture.new(device, descriptor)
	local extents = descriptor.extents
	local is3d = extents.dim == "3d"
	local layers = is3d and 1 or extents.count or 1

	local info = wgpu.new("WGPUTextureDescriptor", {
		usage = convert.flags(convert.textureUsage, descriptor.usages, "texture usage"),
		dimension = convert.name(convert.textureDimension, extents.dim, "texture dimension"),
		format = convert.name(convert.textureFormat, descriptor.format, "texture format"),
		mipLevelCount = descriptor.mipLevelCount or 1,
		sampleCount = descriptor.sampleCount or 1,
	})
	info.size.width = extents.width
	info.size.height = extents.height or 1
	info.size.depthOrArrayLayers = is3d and extents.depth or layers

	local isTransient = false
	for _, usage in ipairs(descriptor.usages) do
		isTransient = isTransient or usage == "TRANSIENT"
	end

	return setmetatable({
		device = device,
		handle = C.wgpuDeviceCreateTexture(device.handle, info),
		format = descriptor.format,
		dim = extents.dim,
		width = extents.width,
		height = extents.height or 1,
		layers = layers,
		levels = descriptor.mipLevelCount or 1,
		isDepth = layout.isDepthFormat(descriptor.format),
		isTransient = isTransient,
	}, Texture)
end

--- The texture a swapchain draws to. Its handle is another one every frame.
---@param swapchain hood-webgpu.Swapchain
---@return hood-webgpu.Texture
function Texture.forSwapchain(swapchain)
	return setmetatable({
		device = swapchain.device,
		swapchain = swapchain,
		format = swapchain.format,
		dim = "2d",
		width = swapchain.width,
		height = swapchain.height,
		layers = 1,
		levels = 1,
		isDepth = false,
		isTransient = false,
	}, Texture)
end

---@param descriptor hood.TextureViewDescriptor?
---@return hood-webgpu.TextureView
function Texture:createView(descriptor)
	-- There is only one way to draw to the window, and a program asks for it every frame.
	if self.swapchain then return self.swapchain:currentView() end
	return TextureView.new(self, descriptor or {})
end

--- How far apart the rows of a write are in its data, and how many of them are a slice.
---@param descriptor hood.TextureWriteDescriptor
---@return number stride
---@return number rowsPerImage
function Texture:writeLayout(descriptor)
	local texel = convert.name(layout.texelSize, self.format, "texture format to write to")
	return descriptor.bytesPerRow or (descriptor.rowLength or descriptor.width) * texel,
		descriptor.rowsPerImage or descriptor.height
end

--- Fill in where a write goes.
---@param into ffi.cdata* # A WGPUTexelCopyTextureInfo
---@param extent ffi.cdata* # A WGPUExtent3D
---@param descriptor hood.TextureWriteDescriptor
function Texture:writeTarget(into, extent, descriptor)
	into.texture = self.handle
	into.mipLevel = descriptor.mip or 0
	into.aspect = C.WGPUTextureAspect_All
	into.origin.x = 0
	into.origin.y = descriptor.y or 0
	into.origin.z = descriptor.layer or 0
	extent.width = descriptor.width
	extent.height = descriptor.height
	extent.depthOrArrayLayers = descriptor.depth or 1
end

---@param handle ffi.cdata*
local function free(handle)
	C.wgpuTextureDestroy(handle)
	C.wgpuTextureRelease(handle)
end

function Texture:destroy()
	if self.swapchain or self.destroyed then return end
	self.destroyed = true
	self.device.queue:defer(free, self.handle)
end

return Texture
