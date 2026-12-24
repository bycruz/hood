-- Tests of the WebGPU backend, which run in a browser. They print a line each and "done" at the end.
-- See `web/test/hood.sh` in lj for how to build and run them.
local ffi = require("ffi")
local hood = require("hood")
local winit = require("winit")

local function readback(device, texture, width, height, layer, size)
	local stride = math.ceil(width * (size or 4) / 256) * 256
	local buffer = device:createBuffer({ size = stride * height, usages = { "MAP_READ" } })
	local encoder = device:createCommandEncoder()
	encoder:copyTextureToBuffer({ texture = texture, origin = { z = layer } }, { buffer = buffer, bytesPerRow = stride },
		{ width = width, height = height })
	device.queue:submit(encoder:finish())
	buffer:mapAsync()
	local bytes = ffi.string(buffer:getMappedRange(), stride * height)
	buffer:unmap()
	buffer:destroy()
	return function(x, y)
		return bytes:byte(y * stride + x * (size or 4) + 1, y * stride + x * (size or 4) + (size or 4))
	end
end

local failed = 0
local function check(name, got, want)
	if type(got) == "table" then got = table.concat(got, " ") end
	if got ~= want then failed = failed + 1 end
	print((got == want and "ok " or "FAILED ") .. name .. (got == want and "" or ": " .. tostring(got) .. ", not " .. tostring(want)))
end

local instance = hood.Instance.new({ backend = "webgpu" })
local device = assert(instance:requestAdapter({ powerPreference = "high-performance" }), "no adapter"):requestDevice()
local queue = device.queue

local COLOR = [[
struct Out { @builtin(position) at: vec4f, @location(0) @interpolate(flat) color: vec4f }
@vertex fn vs(@location(0) at: vec3f, @location(1) color: vec4f) -> Out { return Out(vec4f(at, 1), color); }
]]
local PLAIN = "@fragment fn fs(@location(0) @interpolate(flat) color: vec4f) -> @location(0) vec4f { return color; }"

local vertexLayout = hood.VertexLayout.new()
	:withAttribute({ type = "f32", size = 3, offset = 0 })
	:withAttribute({ type = "u8", size = 4, offset = 12, normalized = true })
ffi.cdef("typedef struct { float x, y, z; uint8_t r, g, b, a; } Vertex;")

--- A quad across the left or right half, or all of it.
local function quad(from, to, z, r, g, b, a)
	return ffi.new("Vertex[4]", { { from, 1, z, r, g, b, a }, { to, 1, z, r, g, b, a }, { from, -1, z, r, g, b, a },
		{ to, -1, z, r, g, b, a } })
end
local BYTES = 4 * ffi.sizeof("Vertex")

local indices = device:createBuffer({ size = 12, usages = { "INDEX", "COPY_DST" } })
queue:writeBuffer(indices, 12, ffi.new("uint16_t[6]", 0, 1, 2, 2, 1, 3))

local empty = device:createBindGroupLayout({})
local function pipeline(options)
	options = options or {}
	return device:createPipeline({
		layout = options.layout or empty,
		vertex = { module = { type = "wgsl", source = options.vertex or COLOR }, buffers = options.buffers or { vertexLayout } },
		fragment = {
			module = { type = "wgsl", source = options.fragment or PLAIN },
			targets = { { format = "rgba8unorm", blend = options.blend, writeMask = options.writeMask } },
		},
		depthStencil = options.depthStencil,
		primitive = options.primitive,
	})
end

local SIZE = 8
local target = device:createTexture({ extents = { dim = "2d", width = SIZE, height = SIZE }, format = "rgba8unorm",
	usages = { "RENDER_ATTACHMENT", "COPY_SRC" } })
local targetView = target:createView({})

local function render(record, depth, load)
	local encoder = device:createCommandEncoder()
	if type(record) == "table" then record.before(encoder) end
	encoder:beginRendering({
		colorAttachments = { { op = load and { type = "load" } or { type = "clear", color = { r = 0, g = 0, b = 0, a = 1 } }, texture = targetView } },
		depthStencilAttachment = depth and { op = { type = "clear", depth = 1 }, texture = depth },
	})
	if type(record) == "table" then record = record.draw end
	record(encoder)
	encoder:endRendering()
	queue:submit(encoder:finish())
	return readback(device, target, SIZE, SIZE)
end

local plain = pipeline()
local vertices = device:createBuffer({ size = 4 * BYTES, usages = { "VERTEX", "COPY_DST" }, mapped = true })
queue:writeBuffer(vertices, BYTES, quad(-1, 0, 0.5, 255, 0, 0, 255))
queue:writeBuffer(vertices, BYTES, quad(0, 1, 0.25, 0, 255, 0, 255), BYTES)
queue:writeBuffer(vertices, BYTES, quad(-1, 1, 0.75, 0, 0, 255, 128), 2 * BYTES)

local function bind(encoder, with)
	encoder:setPipeline(with)
	encoder:setViewport(0, 0, SIZE, SIZE)
	encoder:setIndexBuffer(indices, "u16")
	encoder:setVertexBuffer(0, vertices)
end

check("buffers are not mapped", vertices.isMapped, false)

local at = render(function(encoder)
	bind(encoder, plain)
	encoder:drawIndexed(6)
	encoder:drawIndexed(6, 1, 0, 4)
end)
check("left quad", { at(1, 1) }, "255 0 0 255")
check("right quad, by its base vertex", { at(6, 6) }, "0 255 0 255")

at = render(function(encoder)
	bind(encoder, pipeline({ blend = "alpha-blending" }))
	encoder:drawIndexed(6)
	encoder:setVertexBuffer(0, vertices, 2 * BYTES)
	encoder:drawIndexed(6)
end)
check("blending", { at(1, 1) }, "127 0 128 255")

at = render(function(encoder)
	bind(encoder, plain)
	encoder:setViewport(2, 2, 3, 100)
	encoder:setVertexBuffer(0, vertices, 2 * BYTES)
	encoder:drawIndexed(6)
end)
check("viewport, inside", { at(2, 2) }, "0 0 255 128")
check("viewport, left of it", { at(1, 4) }, "0 0 0 255")
check("viewport, right of it", { at(5, 4) }, "0 0 0 255")

at = render(function(encoder)
	bind(encoder, pipeline({ writeMask = hood.ColorWrites.Red, primitive = { cullMode = "back", frontFace = "clockwise" } }))
	encoder:drawIndexed(6)
	encoder:drawIndexed(6, 1, 0, 4)
end)
check("write mask", { at(1, 1) }, "255 0 0 255")
check("write mask, other channels", { at(6, 6) }, "0 0 0 255")

at = render(function(encoder)
	bind(encoder, pipeline({ primitive = { cullMode = "back", frontFace = "counter-clockwise" } }))
	encoder:drawIndexed(6)
end)
check("culling", { at(1, 1) }, "0 0 0 255")

-- Depth: the nearer one is drawn first.
local depthTexture = device:createTexture({ extents = { dim = "2d", width = SIZE, height = SIZE }, format = "depth24plus",
	usages = { "RENDER_ATTACHMENT", "TRANSIENT" } })
at = render(function(encoder)
	bind(encoder, pipeline({ depthStencil = { format = "depth24plus", depthWriteEnabled = true, depthCompare = "less-equal" } }))
	encoder:drawIndexed(6)
	encoder:setVertexBuffer(0, vertices, 2 * BYTES)
	encoder:drawIndexed(6)
end, depthTexture:createView({}))
check("depth, behind", { at(1, 1) }, "255 0 0 255")
check("depth, in front of nothing", { at(6, 1) }, "0 0 255 128")

-- Writes are in order with the draws of one command buffer, and with the queue's.
do
	local buffer = device:createBuffer({ size = BYTES, usages = { "VERTEX", "COPY_DST" } })
	local encoder = device:createCommandEncoder()
	for index, half in ipairs({ quad(-1, 0, 0, 10, 0, 0, 255), quad(0, 1, 0, 20, 0, 0, 255) }) do
		encoder:writeBuffer(buffer, BYTES, half)
		encoder:beginRendering({ colorAttachments = { { texture = targetView, op = index == 1
			and { type = "clear", color = { r = 0, g = 0, b = 0, a = 1 } } or { type = "load" } } } })
		encoder:setPipeline(plain)
		encoder:setIndexBuffer(indices, "u16")
		encoder:setVertexBuffer(0, buffer)
		encoder:drawIndexed(6)
		encoder:endRendering()
	end
	local other = device:createCommandEncoder()
	other:writeBuffer(buffer, BYTES, quad(-1, 1, 0, 99, 0, 0, 255))
	buffer:destroy()
	queue:submit(encoder:finish())
	at = readback(device, target, SIZE, SIZE)
	check("writes between draws, first", { at(1, 1) }, "10 0 0 255")
	check("writes between draws, second", { at(6, 1) }, "20 0 0 255")
end

-- Textures: an array of coverage, and what the shader says about its bindings.
local SAMPLE = [[
struct Out { @builtin(position) at: vec4f, @location(0) uv: vec2f }
@vertex fn vs(@builtin(vertex_index) i: u32) -> Out {
  let p = vec2f(f32(i & 1), f32(i >> 1));
  return Out(vec4f(p * 4 - 1, 0, 1), vec2f(p.x * 2, 1 - p.y * 2));
}
]]
local bindings = {
	{ type = "texture", binding = 0, visibility = { "FRAGMENT" } },
	{ type = "sampler", binding = 1, visibility = { "FRAGMENT" } },
	{ type = "storage-buffer", binding = 2, visibility = { "FRAGMENT" } },
	{ type = "uniform-buffer", binding = 3, visibility = { "FRAGMENT" } },
}
local layout = device:createBindGroupLayout(bindings)
local picture = device:createTexture({ extents = { dim = "2d", width = 3, height = 2, count = 2 }, format = "r8unorm",
	usages = { "TEXTURE_BINDING", "COPY_DST", "COPY_SRC" } })
-- Rows 4 bytes apart, of a texture that is 3 wide.
local pixels = ffi.new("uint8_t[16]", 0, 0, 0, 0, 0, 0, 0, 0, 11, 12, 13, 0, 21, 22, 23, 0)
queue:writeTexture(picture, { layer = 0, width = 3, height = 2, bytesPerRow = 4, rowLength = 4 }, ffi.new("uint8_t[8]"))
queue:writeTexture(picture, { layer = 1, width = 3, height = 2, bytesPerRow = 4, rowLength = 4, offset = 8 }, pixels)
at = readback(device, picture, 3, 2, 1, 1)
check("texture layer, first row", { at(0, 0), (at(2, 0)) }, "11 13")
check("texture layer, second row", { at(0, 1), (at(2, 1)) }, "21 23")

local storage = device:createBuffer({ size = 16, usages = { "STORAGE", "COPY_DST" } })
queue:writeBuffer(storage, 16, ffi.new("float[4]", 0, 1, 0, 1))
local uniform = device:createBuffer({ size = 16, usages = { "UNIFORM", "COPY_DST" } })
queue:writeBuffer(uniform, 16, ffi.new("float[4]", 1, 0.2, 0, 0))
local group = device:createBindGroup({ layout = layout, entries = {
	{ type = "texture", binding = 0, texture = picture:createView({ dimension = "2d_array" }) },
	{ type = "sampler", binding = 1, sampler = device:createSampler({ addressModeU = "clamp-to-edge", addressModeV = "clamp-to-edge",
		addressModeW = "clamp-to-edge", magFilter = "nearest", minFilter = "nearest", mipmapFilter = "nearest" }) },
	{ type = "storage-buffer", binding = 2, buffer = storage },
	{ type = "uniform-buffer", binding = 3, buffer = uniform },
} })
local HEAD = [[
@group(0) @binding(0) var picture: texture_2d_array<f32>;
@group(0) @binding(1) var smp: sampler;
@group(0) @binding(3) var<uniform> u: vec4f;
]]
local withStorage = pipeline({ layout = layout, vertex = SAMPLE, buffers = {}, fragment = HEAD .. [[
@group(0) @binding(2) var<storage, read> s: array<f32>;
@fragment fn fs(@location(0) uv: vec2f) -> @location(0) vec4f {
  return vec4f(textureSample(picture, smp, uv, i32(u.x)).r, s[1], u.y, s[3]);
}]] })
local without = pipeline({ layout = layout, vertex = SAMPLE, buffers = {}, fragment = HEAD .. [[
@fragment fn fs(@location(0) uv: vec2f) -> @location(0) vec4f {
  return vec4f(textureSample(picture, smp, uv, i32(u.x)).r, 0, u.y, 1);
}]] })
at = render(function(encoder)
	encoder:setPipeline(withStorage)
	encoder:setBindGroup(0, group)
	encoder:draw(3)
end)
check("bindings, top left", { at(0, 0) }, "11 255 51 255")
check("bindings, bottom right", { at(7, 7) }, "23 255 51 255")
at = render(function(encoder)
	encoder:setPipeline(withStorage)
	encoder:setBindGroup(0, group)
	encoder:draw(3)
	encoder:setPipeline(without)
	encoder:draw(3)
end)
check("a bind group stays for a pipeline which declares less", { at(0, 0) }, "11 0 51 255")

-- Another pipeline takes another bind group. In between, the two that are set do not fit each other.
do
	local otherLayout = device:createBindGroupLayout({ { type = "uniform-buffer", binding = 0, visibility = { "FRAGMENT" } } })
	local other = pipeline({ layout = otherLayout, vertex = SAMPLE, buffers = {}, fragment = [[
@group(0) @binding(0) var<uniform> u: vec4f;
@fragment fn fs(@location(0) uv: vec2f) -> @location(0) vec4f { return vec4f(0, u.x, 0, 1); }]] })
	local otherGroup = device:createBindGroup({ layout = otherLayout, entries = { { type = "uniform-buffer", binding = 0, buffer = uniform } } })
	for _, first in ipairs({ "setPipeline", "setBindGroup" }) do
		at = render(function(encoder)
			encoder:setPipeline(withStorage)
			encoder:setBindGroup(0, group)
			encoder:draw(3)
			if first == "setPipeline" then
				encoder:setPipeline(other)
				encoder:setBindGroup(0, otherGroup)
			else
				encoder:setBindGroup(0, otherGroup)
				encoder:setPipeline(other)
			end
			encoder:draw(3)
		end)
		check("another pipeline and bind group, " .. first .. " first", { at(0, 0) }, "0 255 0 255")
	end
end

-- A write recorded with the commands, of part of a texture.
do
	local encoder = device:createCommandEncoder()
	encoder:writeTexture(picture, { layer = 1, width = 3, height = 1, y = 1, bytesPerRow = 4 }, ffi.new("uint8_t[4]", 31, 32, 33))
	queue:submit(encoder:finish())
	at = readback(device, picture, 3, 2, 1, 1)
	check("texture write in commands", { at(0, 0), (at(0, 1)), (at(2, 1)) }, "11 31 33")
end

-- Instances, and draws from a buffer.
do
	local instanced = pipeline({ vertex = [[
@vertex fn vs(@location(0) at: vec3f, @location(1) color: vec4f, @location(2) shift: f32) -> Out {
  return Out(vec4f(at.x + shift, at.yz, 1), color);
}
struct Out { @builtin(position) at: vec4f, @location(0) @interpolate(flat) color: vec4f }]],
		buffers = { vertexLayout, hood.VertexLayout.new():withAttribute({ type = "f32", size = 1, offset = 0 }):withInstanceRate() } })
	local shifts = device:createBuffer({ size = 12, usages = { "VERTEX", "COPY_DST" } })
	queue:writeBuffer(shifts, 12, ffi.new("float[3]", 5, 0, 1))
	local commands = device:createBuffer({ size = 40, usages = { "INDIRECT", "COPY_DST" } })
	queue:writeBuffer(commands, 40, ffi.new("uint32_t[10]", 6, 1, 0, 0, 1, 6, 1, 0, 0, 2))
	at = render(function(encoder)
		bind(encoder, instanced)
		encoder:setVertexBuffer(1, shifts)
		encoder:drawIndexed(6, 1, 0, 0, 2)
	end)
	check("first instance", { at(1, 1), at(6, 1) }, "0 255 0 0 255")
	at = render(function(encoder)
		bind(encoder, instanced)
		encoder:setVertexBuffer(1, shifts)
		encoder:drawIndexedIndirect(commands, 0, 2, 20)
	end)
	check("indirect draws", { at(1, 1), at(6, 1) }, "255 255 0 0 255")
end

-- Compute, with the pipeline set before the pass and a buffer that is mapped.
do
	local computeLayout = device:createBindGroupLayout({ { type = "buffer", binding = 0, visibility = { "COMPUTE" } } })
	local compute = device:createComputePipeline({ layout = computeLayout, module = { type = "wgsl", source = [[
@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@compute @workgroup_size(4) fn main(@builtin(global_invocation_id) id: vec3u) { data[id.x] += id.x * 10; }]] } })
	local buffer = device:createBuffer({ size = 32, usages = { "STORAGE", "MAP_READ" } })
	queue:writeBuffer(buffer, 32, ffi.new("uint32_t[8]", 1, 1, 1, 1, 1, 1, 1, 1))
	local encoder = device:createCommandEncoder()
	encoder:setComputePipeline(compute)
	encoder:setBindGroup(0, device:createBindGroup({ layout = computeLayout,
		entries = { { type = "buffer", binding = 0, buffer = buffer } } }))
	encoder:beginComputePass({})
	encoder:dispatchWorkgroups(2, 1, 1)
	encoder:endComputePass()
	queue:submit(encoder:finish())
	buffer:mapAsync()
	local values = ffi.cast("const uint32_t *", buffer:getMappedRange())
	check("compute", { values[0], values[3], values[7] }, "1 31 71")
	buffer:unmap()
end

-- Sizes and offsets that WebGPU cannot do.
do
	local buffer = device:createBuffer({ size = 10, usages = { "COPY_DST", "COPY_SRC", "MAP_READ" } })
	queue:writeBuffer(buffer, 10, ffi.new("uint8_t[10]", 1, 2, 3, 4, 5, 6, 7, 8, 9, 10))
	buffer:mapAsync()
	local values = ffi.cast("const uint8_t *", buffer:getMappedRange())
	check("a write to the end of a buffer", { values[8], values[9], values[10], values[11] }, "9 10 0 0")
	buffer:unmap()
	local function message(f, ...) return (select(2, pcall(f, ...)):gsub("^.-:%d+: ", "")) end
	local bytes = ffi.new("uint8_t[12]")
	check("a write inside of 4 bytes", message(queue.writeBuffer, queue, buffer, 6, bytes),
		"hood: WebGPU writes multiples of 4 bytes, except at the end of a buffer, not 6")
	check("a write at an odd offset", message(queue.writeBuffer, queue, buffer, 4, bytes, 2),
		"hood: WebGPU writes to buffers at multiples of 4 bytes, not at 2")
	check("a write that does not fit", message(queue.writeBuffer, queue, buffer, 12, bytes),
		"hood: buffer write of 12 bytes at offset 0 exceeds the 10 byte buffer [COPY_DST, COPY_SRC, MAP_READ]")
	check("a shader in another language", message(device.createComputePipeline, device,
		{ layout = empty, module = { type = "spirv", source = "" } }), "Only WGSL shaders are supported in the WebGPU backend.")
end

-- Many frames, so that whatever is reused is used again.
do
	local before = collectgarbage("count")
	local big = ffi.new("uint8_t[?]", 200000)
	local buffer = device:createBuffer({ size = 200000, usages = { "STORAGE", "COPY_DST" } })
	for frame = 1, 200 do
		local encoder = device:createCommandEncoder()
		encoder:writeBuffer(buffer, frame % 90 == 0 and 200000 or 400, big, nil, 200000)
		queue:submit(encoder:finish())
	end
	collectgarbage()
	check("encoders are used again", #queue.encoders <= 3, true)
	check("releasing staging", queue:releaseStaging(), true)
	check("no memory is kept", collectgarbage("count") - before < 300, true)
end

-- The window.
local loop = winit.EventLoop.new()
local window = winit.Window.fromEventLoop(loop)
window:setTitle("hood tests")
local surface = instance:createSurface(window)
local swapchain = assert(surface:configure(device, { presentMode = "fifo" }))
check("a canvas format", swapchain.format == "bgra8unorm" or swapchain.format == "rgba8unorm", true)
local screen = {}
local function pipelineFor(format)
	screen[format] = screen[format] or device:createPipeline({
		layout = empty,
		vertex = { module = { type = "wgsl", source = COLOR }, buffers = { vertexLayout } },
		fragment = { module = { type = "wgsl", source = PLAIN }, targets = { { format = format } } },
	})
	return screen[format]
end

local frames = 0
loop:run(function(event, handler)
	if event.name == "aboutToWait" then
		handler:requestRedraw(window)
	elseif event.name == "redraw" then
		frames = frames + 1
		if frames == 5 then
			-- A program that wants its colours encoded.
			swapchain = assert(surface:configure(device, { presentMode = "fifo", format = "bgra8unorm-srgb" }, swapchain))
		end
		local texture = swapchain:getCurrentTexture()
		if not texture then
			swapchain = assert(surface:configure(device, { presentMode = "fifo" }, swapchain))
			texture = assert(swapchain:getCurrentTexture())
		end
		local encoder = swapchain:createCommandEncoder()
		encoder:beginRendering({ colorAttachments = { { op = { type = "clear", color = { r = 0, g = 0.2, b = 0, a = 1 } }, texture = texture:createView() } } })
		encoder:setPipeline(pipelineFor(swapchain.format))
		encoder:setViewport(0, 0, swapchain.width, swapchain.height)
		encoder:setIndexBuffer(indices, "u16")
		encoder:setVertexBuffer(0, vertices)
		encoder:drawIndexed(6)
		encoder:endRendering()
		queue:submit(encoder:finish())
		queue:present(swapchain)
		if frames == 10 then handler:exit() end
	end
end)
check("frames were drawn", frames, 10)
print("done, " .. failed .. " failed")
