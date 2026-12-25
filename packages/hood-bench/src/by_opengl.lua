--- The frames by hand, with nothing but the functions of OpenGL.

local ffi = require("ffi")
local gl = require("glapi")
local extra = require("hood-gl.extra")
local things = require("hood-bench.things")

local SIZE = things.SIZE

return function(it)
	it.device.ctx:makeCurrent()
	local function name(make)
		local names = ffi.new("GLuint[1]")
		make(1, names)
		return names[0]
	end

	local function program(type, stage)
		return gl.createShaderProgram(type, (stage == "compute" and it.count or it.shader):emit(stage, "glsl430"))
	end
	local vertex, fragment = program(gl.ShaderType.Vertex, "vertex"), program(gl.ShaderType.Fragment, "fragment")
	local pipelines = {}
	for index = 1, 2 do
		pipelines[index] = gl.genProgramPipelines(1)[1]
		gl.useProgramStages(pipelines[index], gl.VERTEX_SHADER_BIT, vertex)
		gl.useProgramStages(pipelines[index], gl.FRAGMENT_SHADER_BIT, fragment)
	end
	local compute = gl.genProgramPipelines(1)[1]
	gl.useProgramStages(compute, gl.COMPUTE_SHADER_BIT, program(gl.ShaderType.Compute, "compute"))

	local array = name(gl.createVertexArrays)
	gl.enableVertexArrayAttrib(array, 0)
	gl.vertexArrayAttribFormat(array, 0, 3, gl.FLOAT, 0, 0)
	gl.vertexArrayAttribBinding(array, 0, 0)
	gl.vertexArrayElementBuffer(array, it.indices.id)
	local framebuffer = gl.createFramebuffer()
	gl.namedFramebufferTexture(framebuffer, gl.COLOR_ATTACHMENT0, it.target.id, 0)

	local vertices, uniforms = { it.vertices[1].id, it.vertices[2].id }, { it.uniforms[1].id, it.uniforms[2].id }
	local numbers = { it.numbers[1].id, it.numbers[2].id }
	local TRIANGLES, U16, UNIFORM, STORAGE = gl.TRIANGLES, gl.DataType.UnsignedShort, gl.UNIFORM_BUFFER, gl.SHADER_STORAGE_BUFFER
	local black = ffi.new("float[4]", 0, 0, 0, 1)
	local BLEND = gl.BLEND

	local function pass()
		gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer)
		extra.glClearBufferfv(0x1800, 0, black)
	end
	local function begin()
		pass()
		gl.bindVertexArray(array)
		gl.bindProgramPipeline(pipelines[1])
		gl.disable(BLEND)
		gl.viewport(0, 0, SIZE, SIZE)
		gl.bindBufferBase(UNIFORM, 0, uniforms[1])
		gl.vertexArrayVertexBuffer(array, 0, vertices[1], 0, 12)
	end

	local frames = {}
	function frames.empty() begin() end
	function frames.draws()
		begin()
		for _ = 1, things.DRAWS do extra.glDrawElementsInstancedBaseVertexBaseInstance(TRIANGLES, 3, U16, nil, 1, 0, 0) end

	end
	function frames.rebinding()
		begin()
		for index = 1, things.DRAWS do
			local which = index % 2 + 1
			gl.vertexArrayVertexBuffer(array, 0, vertices[which], 0, 12)
			gl.bindBufferBase(UNIFORM, 0, uniforms[which])
			extra.glDrawElementsInstancedBaseVertexBaseInstance(TRIANGLES, 3, U16, nil, 1, 0, 0)
		end

	end
	function frames.pipelines()
		begin()
		for index = 1, things.DRAWS do
			gl.bindProgramPipeline(pipelines[index % 2 + 1])
			if index % 2 == 1 then
				gl.enable(BLEND)
				extra.glBlendFuncSeparatei(0, gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, 1, gl.ONE_MINUS_SRC_ALPHA)
			else
				gl.disable(BLEND)
			end
			extra.glDrawElementsInstancedBaseVertexBaseInstance(TRIANGLES, 3, U16, nil, 1, 0, 0)
		end

	end
	function frames.writes()
		local buffer, data = it.written.id, it.data
		for index = 0, things.WRITES - 1 do gl.namedBufferSubData(buffer, index * 64, 64, data) end
		begin()

	end
	function frames.passes()
		gl.bindProgramPipeline(pipelines[1])
		for _ = 1, 100 do pass() end

	end
	function frames.compute()
		gl.bindProgramPipeline(compute)
		for index = 1, things.DISPATCHES do
			gl.bindBufferBase(STORAGE, 0, numbers[index % 2 + 1])
			gl.dispatchCompute(1, 1, 1)
			gl.memoryBarrier(gl.ALL_BARRIER_BITS)
		end

	end
	return frames, function() gl.finish() end
end
