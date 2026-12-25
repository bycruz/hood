local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants

local GLProgram = require("hood-gl.program")
local VertexLayout = require("hood-core").VertexLayout
local coreShader = require("hood-core.shader")
local glConversions = require("hood-gl.convert")

--- How the vertex buffers of a pipeline are read.
---@class hood-gl.VertexBuffers
---@field count number
---@field strides table<number, number> # By slot, from 0
---@field divisors table<number, number>
---@field attributes { type: string, size: number, offset: number, normalized: boolean?, location: number, slot: number }[]

--- The states a draw needs, as OpenGL has them. All of it is worked out once, when the pipeline is made.
---@class hood-gl.Pipeline
---@field vertexSource string
---@field fragmentSource string
---@field vertexBuffers hood-gl.VertexBuffers
---@field vertexKey string # The same for pipelines which read vertices the same way
---@field depthTest boolean
---@field depthFunc number?
---@field depthWrite boolean?
---@field cullMode number # 0 for none
---@field frontFace number
---@field targetCount number
---@field blends boolean[]
---@field masks number[]
local GLPipeline = {}
GLPipeline.__index = GLPipeline

---@param buffers hood.VertexLayout[]
---@return hood-gl.VertexBuffers
---@return string key
local function describeVertices(buffers)
	local described = { count = #buffers, strides = {}, divisors = {}, attributes = {} }
	local key = {}
	for index, buffer in ipairs(buffers) do
		described.strides[index - 1] = buffer:getStride()
		described.divisors[index - 1] = buffer:isInstanceRate() and 1 or 0
		key[#key + 1] = described.strides[index - 1] .. "/" .. described.divisors[index - 1]
	end
	for index, resolved in ipairs(VertexLayout.resolveLocations(buffers)) do
		local from = resolved.attribute
		described.attributes[index] = { type = from.type, size = from.size, offset = from.offset,
			normalized = from.normalized, location = resolved.location, slot = resolved.bufferIndex - 1 }
		key[#key + 1] = table.concat({ from.type, from.size, from.offset, from.normalized and 1 or 0, resolved.location,
			resolved.bufferIndex }, ":")
	end
	return described, table.concat(key, ",")
end

---@param device hood-gl.Device
---@param descriptor hood.PipelineDescriptor
function GLPipeline.new(device, descriptor)
	local depthStencil, primitive = descriptor.depthStencil, descriptor.primitive
	local vertexBuffers, vertexKey = describeVertices(descriptor.vertex.buffers or {})

	local blends, masks = {}, {}
	for index, target in ipairs(descriptor.fragment.targets or {}) do
		blends[index], masks[index] = target.blend == "alpha-blending", target.writeMask or 0xF
	end

	local cullMode = primitive and primitive.cullMode
	return setmetatable({
		vertexSource = coreShader.source(descriptor.vertex.module, "vertex", "glsl"),
		fragmentSource = coreShader.source(descriptor.fragment.module, "fragment", "glsl"),
		vertexBuffers = vertexBuffers,
		vertexKey = vertexKey,
		depthTest = depthStencil ~= nil,
		depthFunc = depthStencil and glConversions.compareFunction[depthStencil.depthCompare],
		depthWrite = depthStencil and depthStencil.depthWriteEnabled == true,
		cullMode = cullMode and cullMode ~= "none" and glConversions.cullMode[cullMode] or 0,
		frontFace = glConversions.frontFace[primitive and primitive.frontFace or "counter-clockwise"],
		targetCount = #blends,
		blends = blends,
		masks = masks,
	}, GLPipeline)
end

--- Built for the current context rather than at creation: contexts cannot share pipelines.
---@return number
---@param self hood-gl.Pipeline
function GLPipeline:genForCurrentContext()
	local pipeline = gl.genProgramPipelines(1)[1]
	gl.useProgramStages(pipeline, gl.VERTEX_SHADER_BIT, GLProgram.new(gl.ShaderType.Vertex, self.vertexSource).id)
	gl.useProgramStages(pipeline, gl.FRAGMENT_SHADER_BIT, GLProgram.new(gl.ShaderType.Fragment, self.fragmentSource).id)
	return pipeline
end

--- What GL has is a program pipeline per context, made when first drawn with and freed with that context.
function GLPipeline:destroy() end

return GLPipeline
