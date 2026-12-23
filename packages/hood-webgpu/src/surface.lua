local ffi = require("ffi")
local wgpu = require("webgpu")

local Swapchain = require("hood-webgpu.swapchain")
local convert = require("hood-webgpu.convert")

local C = ffi.C

--- The canvas a window is.
---@class hood-webgpu.Surface: hood.Surface
---@field handle ffi.cdata*
---@field instance hood-webgpu.Instance
---@field window winit.Window
local Surface = {}
Surface.__index = Surface

---@param instance hood-webgpu.Instance
---@param window winit.Window
---@return hood-webgpu.Surface
function Surface.new(instance, window)
	---@cast window { canvas: string? }
	local source = wgpu.new("WGPUEmscriptenSurfaceSourceCanvasHTMLSelector", { selector = window.canvas or "#canvas" })
	local handle = C.wgpuInstanceCreateSurface(instance.handle,
		wgpu.new("WGPUSurfaceDescriptor", { nextInChain = source.chain }))
	return setmetatable({ handle = handle, instance = instance, window = window }, Surface)
end

-- A canvas cannot have a format which encodes colours, but be drawn to as if it had.
---@type table<hood.TextureFormat, hood.TextureFormat>
local plainFormats = { ["bgra8unorm-srgb"] = "bgra8unorm", ["rgba8unorm-srgb"] = "rgba8unorm" }

---@param device hood-webgpu.Device
---@return hood.TextureFormat
function Surface:preferredFormat(device)
	local capabilities = wgpu.new("WGPUSurfaceCapabilities")
	C.wgpuSurfaceGetCapabilities(self.handle, device.adapter.handle, capabilities)
	local first = capabilities.formats[0]
	C.wgpuSurfaceCapabilitiesFreeMembers(capabilities)
	return first == convert.textureFormat["rgba8unorm"] and "rgba8unorm" or "bgra8unorm"
end

--- The browser shows frames at the rate of the display, whatever `presentMode` says.
---@param device hood-webgpu.Device
---@param config hood.SurfaceConfig
---@param oldSwapchain hood-webgpu.Swapchain?
---@return hood-webgpu.Swapchain?
function Surface:configure(device, config, oldSwapchain)
	local window = self.window
	if window.width < 1 or window.height < 1 then return nil end

	local format = config.format or self:preferredFormat(device)
	local plain = plainFormats[format]
	local viewFormats = ffi.new("WGPUTextureFormat[1]", convert.name(convert.textureFormat, format, "surface format"))

	if oldSwapchain then oldSwapchain:destroy() end
	C.wgpuSurfaceConfigure(self.handle, wgpu.new("WGPUSurfaceConfiguration", {
		device = device.handle,
		format = convert.textureFormat[plain or format],
		viewFormatCount = plain and 1 or 0,
		viewFormats = viewFormats,
		width = window.width,
		height = window.height,
		alphaMode = window.hasAlpha and C.WGPUCompositeAlphaMode_Premultiplied or C.WGPUCompositeAlphaMode_Opaque,
	}))
	return Swapchain.new(device, self, format)
end

function Surface:destroy()
	C.wgpuSurfaceUnconfigure(self.handle)
	C.wgpuSurfaceRelease(self.handle)
end

return Surface
