local ffi = require("ffi")
local wgpu = require("webgpu")

local coreShader = require("hood-core.shader")

local C = ffi.C

---@class hood-webgpu.ComputePipeline: hood.ComputePipeline
---@field handle ffi.cdata*
---@field device hood-webgpu.Device
---@field layout hood-webgpu.ResolvedLayout
---@field destroyed boolean?
local ComputePipeline = {}
ComputePipeline.__index = ComputePipeline

---@param device hood-webgpu.Device
---@param descriptor hood.ComputePipelineDescriptor
---@return hood-webgpu.ComputePipeline
function ComputePipeline.new(device, descriptor)
	local source = coreShader.source(descriptor.module, "compute", "wgsl")
	local module = device:createShaderModule(source)
	local program = descriptor.layout --[[@as hood-webgpu.BindGroupLayout]]
	local layout = program:resolve({ source })

	local info = wgpu.new("WGPUComputePipelineDescriptor", { layout = layout.pipelineLayout })
	info.compute.module = module
	local handle = C.wgpuDeviceCreateComputePipeline(device.handle, info)
	C.wgpuShaderModuleRelease(module)

	return setmetatable({ device = device, handle = handle, layout = layout }, ComputePipeline)
end

---@param handle ffi.cdata*
local function free(handle)
	C.wgpuComputePipelineRelease(handle)
end

function ComputePipeline:destroy()
	if self.destroyed then return end
	self.destroyed = true
	self.device.queue:defer(free, self.handle)
end

return ComputePipeline
