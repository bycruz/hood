local ffi = require("ffi")
local wgpu = require("webgpu")

local convert = require("hood-webgpu.convert")
local coreShader = require("hood-core.shader")

local C = ffi.C

---@class hood-webgpu.Pipeline: hood.Pipeline
---@field handle ffi.cdata*
---@field device hood-webgpu.Device
---@field layout hood-webgpu.ResolvedLayout
---@field destroyed boolean?
local Pipeline = {}
Pipeline.__index = Pipeline

---@param into ffi.cdata* # A WGPUVertexState
---@param buffers hood.VertexLayout[]
---@return ffi.cdata*[] # What `into` points to, for the caller to keep
local function describeBuffers(into, buffers)
	local layouts = ffi.new("WGPUVertexBufferLayout[?]", math.max(1, #buffers))
	local keep = { layouts }
	local location = 0

	for index, buffer in ipairs(buffers) do
		local attributes = ffi.new("WGPUVertexAttribute[?]", math.max(1, #buffer.attributes))
		keep[#keep + 1] = attributes

		for at, attribute in ipairs(buffer.attributes) do
			local target = attributes[at - 1]
			target.format = convert.attributeFormat(attribute, buffer:getStride())
			target.offset = attribute.offset
			-- Locations run on across the buffers, as in `VertexLayout.resolveLocations`.
			target.shaderLocation = attribute.location or location
			location = location + 1
		end

		local layout = layouts[index - 1]
		layout.stepMode = buffer:isInstanceRate() and C.WGPUVertexStepMode_Instance or C.WGPUVertexStepMode_Vertex
		layout.arrayStride = buffer:getStride()
		layout.attributeCount = #buffer.attributes
		layout.attributes = attributes
	end

	into.bufferCount = #buffers
	into.buffers = layouts
	return keep
end

---@param device hood-webgpu.Device
---@param descriptor hood.PipelineDescriptor
---@return hood-webgpu.Pipeline
function Pipeline.new(device, descriptor)
	local vertex, fragment = descriptor.vertex, descriptor.fragment
	local vertexSource = coreShader.source(vertex.module, "vertex", "wgsl")
	local fragmentSource = coreShader.source(fragment.module, "fragment", "wgsl")
	local vertexModule = device:createShaderModule(vertexSource)
	local fragmentModule = device:createShaderModule(fragmentSource)

	-- hood has no layout for a pipeline without bindings.
	local program = descriptor.layout or device:createBindGroupLayout({}) --[[@as hood-webgpu.BindGroupLayout]]
	local layout = program:resolve({ vertexSource, fragmentSource })

	-- The entry points are left to the browser, which takes the only one a module has for the stage.
	local info = wgpu.new("WGPURenderPipelineDescriptor", { layout = layout.pipelineLayout })
	info.vertex.module = vertexModule
	-- Held until the pipeline is made: `info` only has pointers.
	local _keep = describeBuffers(info.vertex, vertex.buffers or {})

	local targets = fragment.targets or {}
	local states = ffi.new("WGPUColorTargetState[?]", math.max(1, #targets))
	local blend = ffi.new("WGPUBlendState")
	blend.color.operation = C.WGPUBlendOperation_Add
	blend.color.srcFactor = C.WGPUBlendFactor_SrcAlpha
	blend.color.dstFactor = C.WGPUBlendFactor_OneMinusSrcAlpha
	blend.alpha.operation = C.WGPUBlendOperation_Add
	blend.alpha.srcFactor = C.WGPUBlendFactor_One
	blend.alpha.dstFactor = C.WGPUBlendFactor_OneMinusSrcAlpha

	for index, target in ipairs(targets) do
		local state = states[index - 1]
		state.format = convert.name(convert.textureFormat, target.format, "texture format")
		state.writeMask = target.writeMask or wgpu.WGPUColorWriteMask_All
		if target.blend == "alpha-blending" then state.blend = blend end
	end

	local fragmentState = wgpu.new("WGPUFragmentState",
		{ module = fragmentModule, targetCount = #targets, targets = states })
	info.fragment = fragmentState

	local primitive = descriptor.primitive
	info.primitive.topology = C.WGPUPrimitiveTopology_TriangleList
	info.primitive.frontFace = convert.frontFace[primitive and primitive.frontFace or "counter-clockwise"]
	info.primitive.cullMode = convert.cullMode[primitive and primitive.cullMode or "none"]

	local depth = descriptor.depthStencil
	local depthState
	if depth then
		depthState = wgpu.new("WGPUDepthStencilState", {
			format = convert.name(convert.textureFormat, depth.format, "depth format"),
			depthWriteEnabled = depth.depthWriteEnabled and C.WGPUOptionalBool_True or C.WGPUOptionalBool_False,
			depthCompare = convert.name(convert.compareFunction, depth.depthCompare, "compare function"),
		})
		info.depthStencil = depthState
	end

	local handle = C.wgpuDeviceCreateRenderPipeline(device.handle, info)
	C.wgpuShaderModuleRelease(vertexModule)
	C.wgpuShaderModuleRelease(fragmentModule)

	return setmetatable({ device = device, handle = handle, layout = layout }, Pipeline)
end

---@param handle ffi.cdata*
local function free(handle)
	C.wgpuRenderPipelineRelease(handle)
end

function Pipeline:destroy()
	if self.destroyed then return end
	self.destroyed = true
	self.device.queue:defer(free, self.handle)
end

return Pipeline
