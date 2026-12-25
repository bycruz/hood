local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants

local GLProgram = require("hood-gl.program")
local coreShader = require("hood-core.shader")

---@class hood-gl.ComputePipeline
---@field source string
local GLComputePipeline = {}
GLComputePipeline.__index = GLComputePipeline

---@param device hood-gl.Device
---@param descriptor hood.ComputePipelineDescriptor
function GLComputePipeline.new(device, descriptor)
	return setmetatable({ source = coreShader.source(descriptor.module, "compute", "glsl") }, GLComputePipeline)
end

--- Built for the current context rather than at creation: contexts cannot share pipelines.
---@return number
---@param self hood-gl.ComputePipeline
function GLComputePipeline:genForCurrentContext()
	local pipeline = gl.genProgramPipelines(1)[1]

	-- todo: destroy when pipeline is destroyed
	gl.useProgramStages(pipeline, gl.COMPUTE_SHADER_BIT, GLProgram.new(gl.ShaderType.Compute, self.source).id)
	return pipeline
end

--- A compute pipeline here is what it was made from: what GL has is a program per context, made when it is
--- first dispatched and freed with the context that made it.
function GLComputePipeline:destroy() end

return GLComputePipeline
