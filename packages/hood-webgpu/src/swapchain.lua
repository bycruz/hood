local ffi = require("ffi")
local wgpu = require("webgpu")

local Texture = require("hood-webgpu.texture")
local TextureView = require("hood-webgpu.texture_view")
local convert = require("hood-webgpu.convert")

local C = ffi.C

---@class hood-webgpu.Swapchain: hood.Swapchain
---@field device hood-webgpu.Device
---@field surface hood-webgpu.Surface
---@field format hood.TextureFormat
---@field width number
---@field height number
---@field texture hood-webgpu.Texture # The same one every frame, with another handle
---@field view hood-webgpu.TextureView
---@field viewDescriptor ffi.cdata*
local Swapchain = {}
Swapchain.__index = Swapchain

---@param device hood-webgpu.Device
---@param surface hood-webgpu.Surface
---@param format hood.TextureFormat
---@return hood-webgpu.Swapchain
function Swapchain.new(device, surface, format)
	local swapchain = setmetatable({
		device = device,
		surface = surface,
		format = format,
		width = surface.window.width,
		height = surface.window.height,
		viewDescriptor = wgpu.new("WGPUTextureViewDescriptor", { format = convert.textureFormat[format] }),
	}, Swapchain)
	swapchain.texture = Texture.forSwapchain(swapchain)
	swapchain.view = TextureView.forSwapchain(swapchain.texture)
	return swapchain
end

local current = wgpu.new("WGPUSurfaceTexture")

---@return hood-webgpu.Texture? # Nothing if the window has another size now, or none
function Swapchain:getCurrentTexture()
	self:release()

	local window = self.surface.window
	if window.width ~= self.width or window.height ~= self.height then return nil end

	C.wgpuSurfaceGetCurrentTexture(self.surface.handle, current)
	if current.texture == nil then return nil end
	self.texture.handle = current.texture
	return self.texture
end

---@return hood-webgpu.TextureView
function Swapchain:currentView()
	local view = self.view
	if not view.handle then
		if not self.texture.handle then error("hood: getCurrentTexture() has to be called every frame") end
		view.handle = C.wgpuTextureCreateView(self.texture.handle, self.viewDescriptor)
	end
	return view
end

--- Let go of the frame's texture. The browser takes it back by itself.
function Swapchain:release()
	local texture, view = self.texture, self.view
	if view.handle then
		C.wgpuTextureViewRelease(view.handle)
		view.handle = nil
	end
	if texture.handle then
		C.wgpuTextureRelease(texture.handle)
		texture.handle = nil
	end
end

---@return hood-webgpu.CommandEncoder
function Swapchain:createCommandEncoder()
	return self.device:createCommandEncoder()
end

function Swapchain:present()
	self:release()
end

function Swapchain:destroy()
	self:release()
end

return Swapchain
