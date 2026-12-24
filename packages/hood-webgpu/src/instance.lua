local ffi = require("ffi")
local wgpu = require("webgpu")

local Adapter = require("hood-webgpu.adapter")
local Surface = require("hood-webgpu.surface")
local wait = require("hood-webgpu.wait")

local C = ffi.C

---@class hood-webgpu.Instance: hood.Instance
---@field handle ffi.cdata*
local Instance = {}
Instance.__index = Instance

---@param descriptor hood.InstanceDescriptor
---@return hood-webgpu.Instance
function Instance.new(descriptor)
	-- The browser always validates and needs no window, so neither flag changes anything.
	local _ = descriptor
	return setmetatable({ handle = C.wgpuCreateInstance(nil) }, Instance)
end

---@param config hood.AdapterConfig?
---@return hood-webgpu.Adapter? # Nothing where the browser has no WebGPU
---@return string? message # Why
function Instance:requestAdapter(config)
	local preference = config and config.powerPreference
	local options = wgpu.new("WGPURequestAdapterOptions", {
		powerPreference = preference == "high-performance" and C.WGPUPowerPreference_HighPerformance
			or preference == "low-power" and C.WGPUPowerPreference_LowPower
			or C.WGPUPowerPreference_Undefined,
	})

	local handle = wait("WGPURequestAdapterCallback", "WGPURequestAdapterCallbackInfo", function(info)
		C.wgpuInstanceRequestAdapter(self.handle, options, info)
	end)

	if not handle then return nil, "hood: this browser has no WebGPU, or the page is neither on https nor on localhost" end
	return Adapter.new(self, handle)
end

---@param window winit.Window
---@return hood-webgpu.Surface
function Instance:createSurface(window)
	return Surface.new(self, window)
end

return Instance
