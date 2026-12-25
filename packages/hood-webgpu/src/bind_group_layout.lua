local ffi = require("ffi")
local wgpu = require("webgpu")

local convert = require("hood-webgpu.convert")
local wgsl = require("hood-webgpu.wgsl")
local coreShader = require("hood-core.shader")

local C = ffi.C

--- What a program describes its bindings with. It has no WebGPU layout of its own: that depends on how
--- the shader declares them, so there is one for every set of declarations, made with the pipeline.
---@class hood-webgpu.BindGroupLayout: hood.BindGroupLayout
---@field device hood-webgpu.Device
---@field entries hood.BindingLayout[]
---@field resolved table<string, hood-webgpu.ResolvedLayout> # By what the shaders declare
local BindGroupLayout = {}
BindGroupLayout.__index = BindGroupLayout

---@class hood-webgpu.ResolvedLayout
---@field handle ffi.cdata*
---@field pipelineLayout ffi.cdata*

---@param device hood-webgpu.Device
---@param given hood.BindingLayout[] | hood.ShaderSource
---@return hood-webgpu.BindGroupLayout
function BindGroupLayout.new(device, given)
	local entries = coreShader.bindings(given)
	return setmetatable({ device = device, entries = entries, resolved = {} }, BindGroupLayout)
end

local sampleTypes = {
	f32 = C.WGPUTextureSampleType_Float,
	i32 = C.WGPUTextureSampleType_Sint,
	u32 = C.WGPUTextureSampleType_Uint,
}

local storageAccess = {
	read = C.WGPUStorageTextureAccess_ReadOnly,
	write = C.WGPUStorageTextureAccess_WriteOnly,
	read_write = C.WGPUStorageTextureAccess_ReadWrite,
}

---@param into ffi.cdata* # A WGPUBindGroupLayoutEntry
---@param entry hood.BindingLayout
---@param declared hood-webgpu.Binding? # Nothing for a binding no shader has
local function describe(into, entry, declared)
	into.binding = entry.binding
	into.visibility = convert.flags(convert.shaderStage, entry.visibility, "shader stage")

	local kind, type = entry.type, declared and declared.type or ""
	if kind == "uniform-buffer" then
		into.buffer.type = C.WGPUBufferBindingType_Uniform
	elseif kind == "storage-buffer" or kind == "buffer" then
		-- A buffer named "buffer" may be either one on Vulkan's own terms, and the shader knows.
		if declared and declared.space == "uniform" then
			into.buffer.type = C.WGPUBufferBindingType_Uniform
		else
			into.buffer.type = declared and declared.access == "read_write" and C.WGPUBufferBindingType_Storage
				or C.WGPUBufferBindingType_ReadOnlyStorage
		end
	elseif kind == "sampler" then
		into.sampler.type = type == "sampler_comparison" and C.WGPUSamplerBindingType_Comparison
			or C.WGPUSamplerBindingType_Filtering
	elseif kind == "texture" then
		local depth, shape, component = type:match("^texture_(depth_?)([%w_]*)$")
		if not depth then shape, component = type:match("^texture_([%w_]+)<(%w+)>$") end
		shape = shape or "2d"
		local multisampled = shape:match("^multisampled_(.*)$")
		into.texture.multisampled = multisampled and 1 or 0
		into.texture.viewDimension = convert.name(convert.viewDimension, multisampled or shape, "texture type")
		into.texture.sampleType = depth and C.WGPUTextureSampleType_Depth
			or sampleTypes[component or "f32"]
	elseif kind == "storageTexture" then
		local shape, format, access = type:match("^texture_storage_([%w_]+)<(%w+),(%w+)>$")
		-- One that no shader has still needs a format.
		into.storageTexture.viewDimension = convert.name(convert.viewDimension, shape or "2d", "texture type")
		into.storageTexture.format = convert.name(convert.textureFormat, format or "rgba8unorm", "texture format")
		into.storageTexture.access = storageAccess[access or "write"]
	else
		error("Unsupported binding type: " .. tostring(kind))
	end
end

--- The WebGPU layout for the shaders of a pipeline.
---@param sources string[]
---@return hood-webgpu.ResolvedLayout
function BindGroupLayout:resolve(sources)
	local bindings = {}
	for _, source in ipairs(sources) do wgsl.bindings(source, bindings) end

	local parts = {}
	for index, entry in ipairs(self.entries) do
		local declared = bindings[entry.binding]
		parts[index] = declared and (declared.space or "") .. "," .. (declared.access or "") .. "," .. declared.type or "-"
	end
	local key = table.concat(parts, ";")

	local resolved = self.resolved[key]
	if resolved then return resolved end

	local count = #self.entries
	local entries = ffi.new("WGPUBindGroupLayoutEntry[?]", math.max(1, count))
	for index, entry in ipairs(self.entries) do
		describe(entries[index - 1], entry, bindings[entry.binding])
	end

	local device = self.device.handle
	local layouts = ffi.new("WGPUBindGroupLayout[1]")
	layouts[0] = C.wgpuDeviceCreateBindGroupLayout(device,
		wgpu.new("WGPUBindGroupLayoutDescriptor", { entryCount = count, entries = entries }))

	resolved = {
		handle = layouts[0],
		pipelineLayout = C.wgpuDeviceCreatePipelineLayout(device,
			wgpu.new("WGPUPipelineLayoutDescriptor", { bindGroupLayoutCount = 1, bindGroupLayouts = layouts })),
	}
	self.resolved[key] = resolved
	return resolved
end

function BindGroupLayout:destroy()
	for key, resolved in pairs(self.resolved) do
		C.wgpuPipelineLayoutRelease(resolved.pipelineLayout)
		C.wgpuBindGroupLayoutRelease(resolved.handle)
		self.resolved[key] = nil
	end
end

return BindGroupLayout
