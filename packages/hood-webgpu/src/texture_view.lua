local ffi = require("ffi")
local wgpu = require("webgpu")

local convert = require("hood-webgpu.convert")

local C = ffi.C

---@class hood-webgpu.TextureView: hood.TextureView
---@field handle ffi.cdata*
---@field texture hood-webgpu.Texture
---@field width number # Of the mip level, which is what a pass draws to
---@field height number
---@field destroyed boolean?
local TextureView = {}
TextureView.__index = TextureView

---@param texture hood-webgpu.Texture
---@param handle ffi.cdata*?
---@param mip number
---@return hood-webgpu.TextureView
local function make(texture, handle, mip)
	return setmetatable({
		handle = handle,
		texture = texture,
		width = math.max(1, math.floor(texture.width / 2 ^ mip)),
		height = math.max(1, math.floor(texture.height / 2 ^ mip)),
	}, TextureView)
end

---@param texture hood-webgpu.Texture
---@param descriptor hood.TextureViewDescriptor
---@return hood-webgpu.TextureView
function TextureView.new(texture, descriptor)
	local dimension = descriptor.dimension
	if not dimension then
		dimension = texture.dim == "2d" and texture.layers > 1 and "2d-array" or texture.dim
	end

	local first = descriptor.baseArrayLayer or 0
	local layers = descriptor.layerCount
	if not layers then
		layers = (dimension == "cube" and 6) or (dimension:find("array", 1, true) and texture.layers - first) or 1
	end

	local mip = descriptor.baseMipLevel or 0
	return make(texture, C.wgpuTextureCreateView(texture.handle, wgpu.new("WGPUTextureViewDescriptor", {
		format = convert.name(convert.textureFormat, descriptor.format or texture.format, "texture format"),
		dimension = convert.name(convert.viewDimension, dimension, "texture view dimension"),
		aspect = convert.name(convert.textureAspect, descriptor.aspect or "all", "texture aspect"),
		baseMipLevel = mip,
		mipLevelCount = descriptor.levelCount or texture.levels - mip,
		baseArrayLayer = first,
		arrayLayerCount = layers,
	})), mip)
end

--- The view of a swapchain's texture. The swapchain sets its handle every frame.
---@param texture hood-webgpu.Texture
---@return hood-webgpu.TextureView
function TextureView.forSwapchain(texture)
	return make(texture, nil, 0)
end

---@param handle ffi.cdata*
local function free(handle)
	C.wgpuTextureViewRelease(handle)
end

function TextureView:destroy()
	if self.texture.swapchain or self.destroyed then return end
	self.destroyed = true
	self.texture.device.queue:defer(free, self.handle)
end

return TextureView
