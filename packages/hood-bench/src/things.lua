--- What the frames are drawn with, made once by hood. The frames by hand use the same objects of the driver.

local ffi = require("ffi")
local hood = require("hood")
local S = require("lusl")

local things = { SIZE = 16, DRAWS = 1000, WRITES = 500, DISPATCHES = 200, BYTES = 64 }

local Tint = S.struct("Tint", { colour = S.vec4 })

local shader = S.shader({
	name = "bench",
	bindings = { tint = S.uniform(0, 0, Tint) },
	inputs = { at = S.location(0, S.vec3) },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io) io.position = S.vec4(io.at, 1) end,
	fragment = function(io) io.result = io.tint.colour end,
})

local count = S.shader({
	name = "count",
	bindings = { numbers = S.readWrite(0, 0, S.array(S.uint)) },
	compute = function(io) io.numbers[0] = S.uint(1) end,
})

---@param backend hood.InstanceBackend
function things.new(backend)
	local it = {}
	local adapter = assert(hood.Instance.new({ backend = backend, flags = { "headless" } }):requestAdapter({}))
	local device = adapter:requestDevice()
	it.device, it.queue = device, device.queue

	it.layout = device:createBindGroupLayout(shader)
	it.vertexLayout = hood.VertexLayout.new():withAttribute({ type = "f32", size = 3, offset = 0 })
	it.vertices, it.uniforms, it.groups, it.pipelines = {}, {}, {}, {}
	for index = 1, 2 do
		local vertices = device:createBuffer({ size = 36, usages = { "VERTEX", "COPY_DST" } })
		-- A triangle of no size, so that what is measured is not the GPU.
		device.queue:writeBuffer(vertices, 36, ffi.new("float[9]"))
		local uniform = device:createBuffer({ size = 16, usages = { "UNIFORM", "COPY_DST" } })
		device.queue:writeBuffer(uniform, 16, ffi.new("float[4]", 1, 1, 1, 1))
		it.vertices[index], it.uniforms[index] = vertices, uniform
		it.groups[index] = device:createBindGroup({ layout = it.layout, entries = {
			{ type = "uniform-buffer", binding = 0, buffer = uniform, visibility = { "FRAGMENT" } } } })
		it.pipelines[index] = device:createPipeline({
			layout = it.layout,
			vertex = { module = shader, buffers = { it.vertexLayout } },
			fragment = { module = shader, targets = { { format = "rgba8unorm", blend = index == 2 and "alpha-blending" or nil } } },
		})
	end
	it.indices = device:createBuffer({ size = 8, usages = { "INDEX", "COPY_DST" } })
	device.queue:writeBuffer(it.indices, 8, ffi.new("uint16_t[4]", 0, 1, 2))

	it.target = device:createTexture({ extents = { dim = "2d", width = things.SIZE, height = things.SIZE }, format = "rgba8unorm",
		usages = { "RENDER_ATTACHMENT", "COPY_SRC", "TEXTURE_BINDING" } })
	it.view = it.target:createView({})
	it.written = device:createBuffer({ size = things.WRITES * things.BYTES, usages = { "VERTEX", "COPY_DST" } })
	it.data = ffi.new("uint8_t[64]")

	it.countLayout = device:createBindGroupLayout(count)
	it.countPipeline = device:createComputePipeline({ layout = it.countLayout, module = count })
	it.numbers, it.countGroups = {}, {}
	for index = 1, 2 do
		it.numbers[index] = device:createBuffer({ size = 16, usages = { "STORAGE", "COPY_DST" } })
		it.countGroups[index] = device:createBindGroup({ layout = it.countLayout, entries = {
			{ type = "storage-buffer", binding = 0, buffer = it.numbers[index], visibility = { "COMPUTE" } } } })
	end
	it.shader, it.count = shader, count
	device.queue:waitIdle()
	return it
end

--- What each frame does.
things.FRAMES = {
	{ "empty", "a pass which only clears" },
	{ "draws", "1000 draws" },
	{ "rebinding", "1000 draws, each with its vertex buffer and bind group" },
	{ "pipelines", "1000 draws, each with its pipeline" },
	{ "writes", "500 buffer writes of 64 bytes" },
	{ "passes", "100 passes" },
	{ "compute", "200 dispatches, each with its bind group" },
}

return things
