local ffi = require("ffi")
local wgpu = require("webgpu")

local convert = require("hood-webgpu.convert")

local C = ffi.C

---@class hood-webgpu.Sampler: hood.Sampler
---@field handle ffi.cdata*
---@field device hood-webgpu.Device
---@field destroyed boolean?
local Sampler = {}
Sampler.__index = Sampler

---@param device hood-webgpu.Device
---@param descriptor hood.SamplerDescriptor
---@return hood-webgpu.Sampler
function Sampler.new(device, descriptor)
	return setmetatable({
		device = device,
		handle = C.wgpuDeviceCreateSampler(device.handle, wgpu.new("WGPUSamplerDescriptor", {
			addressModeU = convert.addressMode[descriptor.addressModeU],
			addressModeV = convert.addressMode[descriptor.addressModeV],
			addressModeW = convert.addressMode[descriptor.addressModeW],
			magFilter = convert.filterMode[descriptor.magFilter],
			minFilter = convert.filterMode[descriptor.minFilter],
			mipmapFilter = convert.mipmapFilterMode[descriptor.mipmapFilter],
			lodMinClamp = descriptor.lodMinClamp,
			lodMaxClamp = descriptor.lodMaxClamp,
			maxAnisotropy = descriptor.maxAnisotropy,
			compare = descriptor.compareOp and convert.compareFunction[descriptor.compareOp],
		})),
	}, Sampler)
end

---@param handle ffi.cdata*
local function free(handle)
	C.wgpuSamplerRelease(handle)
end

function Sampler:destroy()
	if self.destroyed then return end
	self.destroyed = true
	self.device.queue:defer(free, self.handle)
end

return Sampler
