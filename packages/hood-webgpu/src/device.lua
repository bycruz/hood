local ffi = require("ffi")
local wgpu = require("webgpu")

local BindGroup = require("hood-webgpu.bind_group")
local BindGroupLayout = require("hood-webgpu.bind_group_layout")
local Buffer = require("hood-webgpu.buffer")
local CommandEncoder = require("hood-webgpu.command_encoder")
local ComputePipeline = require("hood-webgpu.compute_pipeline")
local Pipeline = require("hood-webgpu.pipeline")
local Queue = require("hood-webgpu.queue")
local Sampler = require("hood-webgpu.sampler")
local Texture = require("hood-webgpu.texture")
local wait = require("hood-webgpu.wait")

local C = ffi.C

---@class hood-webgpu.Device: hood.Device
---@field handle ffi.cdata*
---@field adapter hood-webgpu.Adapter
---@field queue hood-webgpu.Queue
local Device = {}
Device.__index = Device

-- The browser reports what it refuses after the call that did it, so there is no caller to raise the
-- error in. It ends the program instead of leaving it to draw nothing.
local function onError(_, _, message)
	error("WebGPU: " .. ffi.string(message.data, message.length), 0)
end

-- The graphics driver has crashed or was replaced, or the browser wants the memory. Nothing can be drawn
-- from then on, and no other call says so.
local function onLost(_, reason, message)
	if reason == C.WGPUDeviceLostReason_Unknown then
		error("WebGPU: the graphics device was lost, load the page again: "
			.. (message.data ~= nil and ffi.string(message.data, message.length) or ""), 0)
	end
end

---@param adapter hood-webgpu.Adapter
---@return hood-webgpu.Device
function Device.new(adapter)
	local descriptor = wgpu.new("WGPUDeviceDescriptor")
	descriptor.uncapturedErrorCallbackInfo.callback = onError
	descriptor.deviceLostCallbackInfo.mode = C.WGPUCallbackMode_AllowSpontaneous
	descriptor.deviceLostCallbackInfo.callback = onLost

	-- Lets the indirect draws of hood start at an instance, where the GPU can.
	local features = ffi.new("WGPUFeatureName[1]", C.WGPUFeatureName_IndirectFirstInstance)
	if C.wgpuAdapterHasFeature(adapter.handle, features[0]) ~= 0 then
		descriptor.requiredFeatureCount = 1
		descriptor.requiredFeatures = features
	end

	local handle, message = wait("WGPURequestDeviceCallback", "WGPURequestDeviceCallbackInfo", function(info)
		C.wgpuAdapterRequestDevice(adapter.handle, descriptor, info)
	end)
	if not handle then error("hood: no WebGPU device: " .. message) end

	local device = setmetatable({ handle = handle, adapter = adapter }, Device)
	device.queue = Queue.new(device)
	return device
end

--- Compile a shader. What is wrong with it is reported like every other error, with its line.
---@param module hood.ShaderModule
---@return ffi.cdata*
function Device:createShaderModule(module)
	if module.type ~= "wgsl" then
		error("Only WGSL shaders are supported in the WebGPU backend.", 3)
	end
	local source = wgpu.new("WGPUShaderSourceWGSL", { code = module.source })
	return C.wgpuDeviceCreateShaderModule(self.handle,
		wgpu.new("WGPUShaderModuleDescriptor", { nextInChain = source.chain }))
end

---@param descriptor hood.BufferDescriptor
function Device:createBuffer(descriptor)
	return Buffer.new(self, descriptor)
end

---@param descriptor hood.PipelineDescriptor
function Device:createPipeline(descriptor)
	return Pipeline.new(self, descriptor)
end

---@param descriptor hood.ComputePipelineDescriptor
function Device:createComputePipeline(descriptor)
	return ComputePipeline.new(self, descriptor)
end

---@return hood-webgpu.CommandEncoder
function Device:createCommandEncoder()
	return CommandEncoder.new(self)
end

---@param descriptor hood.BindGroupDescriptor
function Device:createBindGroup(descriptor)
	return BindGroup.new(self, descriptor)
end

---@param entries hood.BindingLayout[]
function Device:createBindGroupLayout(entries)
	return BindGroupLayout.new(self, entries)
end

---@param descriptor hood.TextureDescriptor
function Device:createTexture(descriptor)
	return Texture.new(self, descriptor)
end

---@param descriptor hood.SamplerDescriptor
function Device:createSampler(descriptor)
	return Sampler.new(self, descriptor)
end

--- The browser has the compiler, in a process of its own.
function Device:releaseCompiler() end

return Device
