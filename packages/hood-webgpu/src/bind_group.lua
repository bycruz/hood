local ffi = require("ffi")
local wgpu = require("webgpu")

local C = ffi.C

--- The resources of a program's bindings. The WebGPU group is made when it is first drawn with, since
--- its layout is the pipeline's: see `hood-webgpu.bind_group_layout`.
---@class hood-webgpu.BindGroup: hood.BindGroup
---@field device hood-webgpu.Device
---@field layout hood-webgpu.BindGroupLayout
---@field entries hood.Binding[]
---@field groups table<hood-webgpu.ResolvedLayout, ffi.cdata*>
local BindGroup = {}
BindGroup.__index = BindGroup

---@param device hood-webgpu.Device
---@param descriptor hood.BindGroupDescriptor
---@return hood-webgpu.BindGroup
function BindGroup.new(device, descriptor)
	return setmetatable({ device = device, layout = descriptor.layout, entries = descriptor.entries, groups = {} },
		BindGroup)
end

---@param resolved hood-webgpu.ResolvedLayout
---@return ffi.cdata*
function BindGroup:create(resolved)
	local count = #self.entries
	local entries = ffi.new("WGPUBindGroupEntry[?]", math.max(1, count))

	for index, entry in ipairs(self.entries) do
		local into = entries[index - 1]
		into.binding = entry.binding
		if entry.buffer then
			into.buffer = entry.buffer.handle
			into.size = wgpu.WGPU_WHOLE_SIZE
		elseif entry.sampler then
			into.sampler = entry.sampler.handle
		elseif entry.texture then
			into.textureView = entry.texture.handle
		else
			error("Unsupported bind group entry type: " .. tostring(entry.type))
		end
	end

	local group = C.wgpuDeviceCreateBindGroup(self.device.handle, wgpu.new("WGPUBindGroupDescriptor",
		{ layout = resolved.handle, entryCount = count, entries = entries }))
	self.groups[resolved] = group
	return group
end

---@param handle ffi.cdata*
local function free(handle)
	C.wgpuBindGroupRelease(handle)
end

function BindGroup:destroy()
	for resolved, group in pairs(self.groups) do
		self.device.queue:defer(free, group)
		self.groups[resolved] = nil
	end
end

return BindGroup
