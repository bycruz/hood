--- What every backend draws. A scene answers with bytes, which have to be the same on all of them.
---
--- Edges are on the borders between pixels, not across them: which pixels a slanted edge covers, and the last
--- bit of a blend, are the driver's to decide.

local ffi = require("ffi")
local hood = require("hood")
local S = require("lusl")

local Stage = require("hood-tests.stage")

local SIZE = Stage.SIZE

---@class hood-tests.Scene
---@field name string
---@field draw fun(stage: hood-tests.Stage): string
---@field pixels table<number, number[]>? # What is known of it, by row * 16 + column, so that all of them cannot be wrong alike

---@type hood-tests.Scene[]
local scenes = {}

---@param name string
---@param draw fun(stage: hood-tests.Stage): string
---@param pixels table<number, number[]>?
local function scene(name, draw, pixels)
	scenes[#scenes + 1] = { name = name, draw = draw, pixels = pixels }
end

---@param x number
---@param y number
local function at(x, y) return y * SIZE + x end

-- Two triangles over a rectangle, its corners by the number of the vertex.
local CORNERS = { S.vec2(0, 0), S.vec2(1, 0), S.vec2(0, 1), S.vec2(0, 1), S.vec2(1, 0), S.vec2(1, 1) }

--- From -1 to 1, over everything.
---@param index integer
---@return lusl.vec2
local function everywhere(index)
	local corner = CORNERS[index + 1] or S.vec2(0)
	return corner * 2 - 1
end

local COLOURED = S.shader({
	name = "coloured",
	inputs = { at = S.location(0, S.vec3), colour = S.location(1, S.vec4) },
	varyings = { shade = S.vec4 },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io)
		io.position = S.vec4(io.at, 1)
		io.shade = io.colour
	end,
	fragment = function(io) io.result = io.shade end,
})
local COLOURED_LAYOUT = hood.VertexLayout.new()
	:withAttribute({ type = "f32", size = 3, offset = 0 })
	:withAttribute({ type = "f32", size = 4, offset = 12 })

--- Vertices of rectangles, each { left, bottom, right, top, z, r, g, b, a }, as triangles which turn left.
---@param ... number[]
---@return ffi.cdata*
local function rectangles(...)
	local list = { ... }
	local data, index = ffi.new("float[?]", #list * 42), 0
	for _, it in ipairs(list) do
		local left, bottom, right, top = it[1], it[2], it[3], it[4]
		for _, corner in ipairs({ { left, bottom }, { right, bottom }, { left, top }, { left, top }, { right, bottom }, { right, top } }) do
			data[index], data[index + 1], data[index + 2] = corner[1], corner[2], it[5]
			for channel = 0, 3 do data[index + 3 + channel] = it[6 + channel] end
			index = index + 7
		end
	end
	return data
end

scene("a clear colour", function(stage)
	return stage:picture(function() end, { op = { type = "clear", color = { r = 0.2, g = 0.4, b = 0.6, a = 0.8 } } })
end, { [at(3, 9)] = { 51, 102, 153, 204 } })

scene("up is up, and the first row is the top", function(stage)
	local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, 0, 0, 1, 0, 1, 0, 0, 1 }, { 0, -1, 1, 0, 0, 0, 1, 0, 1 }))
	local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT } })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, vertices)
		encoder:draw(12, 1)
	end)
end, { [at(1, 1)] = { 255, 0, 0, 255 }, [at(14, 14)] = { 0, 255, 0, 255 }, [at(14, 1)] = { 0, 0, 0, 0 } })

scene("colours between vertices", function(stage)
	local vertices = stage:floats(-1, -1, 0, 1, 0, 0, 1, 1, -1, 0, 0, 1, 0, 1, -1, 1, 0, 0, 0, 1, 1,
		-1, 1, 0, 0, 0, 1, 1, 1, -1, 0, 0, 1, 0, 1, 1, 1, 0, 1, 1, 0, 0)
	local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT } })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, vertices)
		encoder:draw(6, 1)
	end)
end)

local WHERE = S.shader({
	name = "where",
	varyings = { depth = S.float },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io)
		local corner = everywhere(io.vertexIndex)
		io.position = S.vec4(corner, corner.x * 0.5 + 0.5, 1)
		io.depth = corner.x
	end,
	fragment = function(io)
		io.result = S.vec4(io.fragCoord.xy / 16, io.fragCoord.z, io.frontFacing and 1 or 0)
	end,
})

scene("where a pixel is, its depth and its side", function(stage)
	local pipeline = stage:pipeline(WHERE)
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:draw(6, 1)
	end)
end, { [at(0, 0)] = { 8, 8, 8, 255 }, [at(15, 0)] = { 247, 8, 247, 255 }, [at(0, 15)] = { 8, 247, 8, 255 } })

for _, format in ipairs({ "depth16unorm", "depth24plus", "depth32float" }) do
	scene("the nearer one is seen, with " .. format, function(stage)
		local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0.5, 1, 0.25, 1, 0, 0, 1 },
			{ -0.5, -1, 1, 1, 0.5, 0, 1, 0, 1 }, { -1, -1, 1, 0, 0.125, 0, 0, 1, 1 }, { -1, 0.5, 1, 1, 1, 1, 1, 1, 1 }))
		local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT },
			depth = { format = format, depthWriteEnabled = true, depthCompare = "less" } })
		local depth = stage:texture({ format = format, usages = { "RENDER_ATTACHMENT" } })
		return stage:picture(function(encoder)
			encoder:setPipeline(pipeline)
			encoder:setVertexBuffer(0, vertices)
			encoder:draw(24, 1)
		end, { depth = depth:createView({}) })
	end, { [at(6, 6)] = { 255, 0, 0, 255 }, [at(14, 6)] = { 0, 255, 0, 255 }, [at(6, 12)] = { 0, 0, 255, 255 } })
end

scene("depth goes from 0 to 1, and nothing outside of it is drawn", function(stage)
	local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0, 1, -0.25, 1, 0, 0, 1 }, { 0, -1, 1, 0, 0.25, 0, 1, 0, 1 },
		{ 0, 0, 1, 1, 1.25, 0, 0, 1, 1 }))
	local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT } })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, vertices)
		encoder:draw(18, 1)
	end)
end, { [at(2, 2)] = { 0, 0, 0, 0 }, [at(12, 12)] = { 0, 255, 0, 255 }, [at(12, 2)] = { 0, 0, 0, 0 } })

for _, cull in ipairs({ "none", "front", "back" }) do
	for _, front in ipairs({ "counter-clockwise", "clockwise" }) do
		scene("culling " .. cull .. ", with " .. front .. " in front", function(stage)
			-- The right one is mirrored, so it turns the other way.
			local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0, 1, 0, 1, 0, 0, 1 }, { 1, -1, 0, 1, 0, 0, 1, 0, 1 }))
			local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, primitive = { cullMode = cull, frontFace = front } })
			return stage:picture(function(encoder)
				encoder:setPipeline(pipeline)
				encoder:setVertexBuffer(0, vertices)
				encoder:draw(12, 1)
			end)
		end)
	end
end

scene("culling without saying what is in front", function(stage)
	local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0, 1, 0, 1, 0, 0, 1 }, { 1, -1, 0, 1, 0, 0, 1, 0, 1 }))
	local first = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, primitive = { cullMode = "none", frontFace = "clockwise" } })
	local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, primitive = { cullMode = "back" } })
	return stage:picture(function(encoder)
		encoder:setPipeline(first)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, vertices)
		encoder:draw(12, 1)
	end)
end, { [at(2, 2)] = { 255, 0, 0, 255 }, [at(12, 2)] = { 0, 0, 0, 0 } })

scene("blending, also of what is see-through already", function(stage)
	local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 1, 0, 0, 1, 0, 0, 0.5 }, { -1, -1, 0, 1, 0, 0, 0, 1, 0.25 }))
	local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, target = { blend = "alpha-blending" } })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, vertices)
		encoder:draw(12, 1)
	end, { op = { type = "clear", color = { r = 0, g = 1, b = 0, a = 0.5 } } })
end)

scene("only some of the channels", function(stage)
	local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0, 1, 0, 1, 1, 1, 1 }, { 0, -1, 1, 1, 0, 1, 1, 1, 1 }))
	local red = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, target = { writeMask = hood.ColorWrites.Red } })
	local all = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT } })
	local result = stage:picture(function(encoder)
		encoder:setVertexBuffer(0, vertices)
		encoder:setPipeline(red)
		encoder:draw(6, 1)
		encoder:setPipeline(all)
		encoder:draw(6, 1, 6)
		encoder:setPipeline(red)
	end, { op = { type = "clear", color = { r = 0, g = 0, b = 0.2, a = 1 } } })
	-- What a pass begins with is not masked, whatever the last pipeline of the one before was.
	return result .. stage:picture(function() end, { op = { type = "clear", color = { r = 0.4, g = 0.6, b = 0.8, a = 1 } } })
end, { [at(2, 2)] = { 255, 0, 51, 255 }, [at(12, 2)] = { 255, 255, 255, 255 }, [at(2, 18)] = { 102, 153, 204, 255 } })

local SHIFTED = S.shader({
	name = "shifted",
	inputs = { at = S.location(0, S.vec2), shift = S.location(1, S.vec2), colour = S.location(2, S.vec4) },
	varyings = { shade = S.flat(S.vec4) },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io)
		io.position = S.vec4(io.at + io.shift, 0, 1)
		io.shade = io.colour
	end,
	fragment = function(io) io.result = io.shade end,
})
local SHIFTED_LAYOUTS = {
	hood.VertexLayout.new():withAttribute({ type = "f32", size = 2, offset = 0 }),
	hood.VertexLayout.new():withAttribute({ type = "f32", size = 2, offset = 0 })
		:withAttribute({ type = "u8", size = 4, offset = 8, normalized = true }):withInstanceRate(),
}
ffi.cdef("typedef struct { float x, y; uint8_t r, g, b, a; } hood_tests_Shift;")

---@param stage hood-tests.Stage
---@return hood.Buffer corners # Of a square of 4 pixels, after one which is not used
---@return hood.Buffer shifts
local function squares(stage)
	return stage:floats(9, 9, -1, -1, -0.5, -1, -1, -0.5, -0.5, -0.5), stage:buffer({ "VERTEX" }, ffi.new("hood_tests_Shift[4]", {
		{ 0, 0, 255, 0, 0, 255 }, { 0.5, 0.5, 0, 255, 0, 255 }, { 1, 1, 0, 0, 255, 255 }, { 1.5, 1.5, 255, 255, 0, 128 } }))
end

for _, format in ipairs({ "u16", "u32" }) do
	scene("indices of " .. format .. " with an offset, from a base vertex", function(stage)
		local corners, shifts = squares(stage)
		local indices = stage:buffer({ "INDEX" }, ffi.new((format == "u16" and "uint16_t" or "uint32_t") .. "[10]", 9, 9, 9, 9, 0, 1, 2, 2, 1, 3))
		local pipeline = stage:pipeline(SHIFTED, { buffers = SHIFTED_LAYOUTS })
		return stage:picture(function(encoder)
			encoder:setPipeline(pipeline)
			encoder:setVertexBuffer(0, corners)
			encoder:setVertexBuffer(1, shifts)
			-- Two are skipped by the offset and two by the first index.
			encoder:setIndexBuffer(indices, format, format == "u16" and 4 or 8)
			encoder:drawIndexed(6, 4, 2, 1)
		end)
	end, { [at(1, 14)] = { 255, 0, 0, 255 }, [at(5, 10)] = { 0, 255, 0, 255 }, [at(13, 2)] = { 255, 255, 0, 128 } })
end

scene("instances which start later", function(stage)
	local corners, shifts = squares(stage)
	local indices = stage:buffer({ "INDEX" }, ffi.new("uint16_t[6]", 0, 1, 2, 2, 1, 3))
	local pipeline = stage:pipeline(SHIFTED, { buffers = SHIFTED_LAYOUTS })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, corners, 8)
		encoder:setVertexBuffer(1, shifts)
		encoder:setIndexBuffer(indices, "u16")
		encoder:drawIndexed(6, 1, 0, 0, 1)
		encoder:draw(3, 1, 0, 3)
	end)
end, { [at(1, 14)] = { 0, 0, 0, 0 }, [at(5, 10)] = { 0, 255, 0, 255 }, [at(12, 3)] = { 255, 255, 0, 128 } })

scene("draws from a buffer", function(stage)
	local corners, shifts = squares(stage)
	local indices = stage:buffer({ "INDEX" }, ffi.new("uint32_t[6]", 0, 1, 2, 2, 1, 3))
	local commands = stage:buffer({ "INDIRECT" }, ffi.new("uint32_t[18]", 9, 9, 9, 6, 1, 0, 1, 0, 0, 6, 2, 0, 1, 2, 0, 0, 0, 0))
	local pipeline = stage:pipeline(SHIFTED, { buffers = SHIFTED_LAYOUTS })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, corners)
		encoder:setVertexBuffer(1, shifts)
		encoder:setIndexBuffer(indices, "u32")
		encoder:drawIndexedIndirect(commands, 12, 2, 24)
	end)
end, { [at(1, 14)] = { 255, 0, 0, 255 }, [at(5, 10)] = { 0, 0, 0, 0 }, [at(9, 6)] = { 0, 0, 255, 255 }, [at(13, 2)] = { 255, 255, 0, 128 } })

scene("buffers set before the pipeline, which stay for the next one", function(stage)
	local corners, shifts = squares(stage)
	local first = stage:pipeline(SHIFTED, { buffers = SHIFTED_LAYOUTS })
	local second = stage:pipeline(SHIFTED, { buffers = SHIFTED_LAYOUTS, target = { writeMask = hood.ColorWrites.Green } })
	return stage:picture(function(encoder)
		encoder:setVertexBuffer(0, corners, 8)
		encoder:setVertexBuffer(1, shifts, 12)
		encoder:setPipeline(first)
		encoder:draw(3, 1)
		encoder:setPipeline(second)
		encoder:draw(3, 3, 1)
	end)
end)

local PACKED = S.shader({
	name = "packed",
	inputs = { small = S.location(0, S.vec2), half = S.location(1, S.vec2), signed = S.location(2, S.vec4) },
	varyings = { shade = S.flat(S.vec4) },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io)
		io.position = S.vec4(io.small, 0, 1)
		io.shade = S.vec4(io.half, io.signed.xw * 0.5 + 0.5)
	end,
	fragment = function(io) io.result = io.shade end,
})
ffi.cdef("typedef struct { int16_t x, y; uint16_t hx, hy; int8_t a, b, c, d; } hood_tests_Packed;")

scene("small numbers in vertices", function(stage)
	local ONE, LOW = 32767, -32767
	-- 0.25 and 0.75 as half floats.
	local function vertex(x, y) return { x, y, 0x3400, 0x3A00, 127, 0, 0, -127 } end
	local vertices = stage:buffer({ "VERTEX" }, ffi.new("hood_tests_Packed[6]", { vertex(LOW, LOW), vertex(ONE, LOW), vertex(LOW, ONE),
		vertex(LOW, ONE), vertex(ONE, LOW), vertex(ONE, ONE) }))
	local pipeline = stage:pipeline(PACKED, { buffers = { hood.VertexLayout.new()
		:withAttribute({ type = "i16", size = 2, offset = 0, normalized = true })
		:withAttribute({ type = "f16", size = 2, offset = 4 })
		:withAttribute({ type = "i8", size = 4, offset = 8, normalized = true }) } })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setVertexBuffer(0, vertices)
		encoder:draw(6, 1)
	end)
end, { [at(7, 7)] = { 64, 191, 255, 0 } })

scene("a viewport", function(stage)
	local pipeline = stage:pipeline(WHERE)
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setViewport(2, 1, 5, 9)
		encoder:draw(6, 1)
	end)
end, { [at(2, 1)] = { 40, 24, 26, 255 }, [at(1, 1)] = { 0, 0, 0, 0 }, [at(2, 10)] = { 0, 0, 0, 0 }, [at(6, 9)] = { 104, 151, 230, 255 } })

local PICTURE = S.shader({
	name = "picture",
	bindings = { smooth = S.sampler(0, 0), scale = S.uniform(0, 1, S.vec4), image = S.texture2D(0, 5) },
	varyings = { uv = S.vec2 },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io)
		local corner = everywhere(io.vertexIndex)
		io.position = S.vec4(corner, 0, 1)
		io.uv = S.vec2(corner.x * 0.5 + 0.5, 0.5 - corner.y * 0.5) * io.scale.xy + io.scale.zw
	end,
	fragment = function(io) io.result = S.sample(io.image, io.smooth, io.uv) end,
})

--- Draws a texture over everything, its corner at `x`, `y` and `scale` of them across.
---@param stage hood-tests.Stage
---@param view hood.TextureView
---@param sampler hood.Sampler
---@param scale number?
---@param x number?
---@param y number?
---@return string
local function show(stage, view, sampler, scale, x, y)
	local uniform = stage:buffer({ "UNIFORM" }, ffi.new("float[4]", scale or 1, scale or 1, x or 0, y or 0))
	local layout, group = stage:bind(PICTURE, { image = view, smooth = sampler, scale = uniform })
	local pipeline = stage:pipeline(PICTURE, { layout = layout })
	return stage:picture(function(encoder)
		encoder:setPipeline(pipeline)
		encoder:setBindGroup(0, group)
		encoder:draw(6, 1)
	end)
end

--- Two rows of two: red and green, blue and white.
---@param stage hood-tests.Stage
---@return hood.TextureView
local function checkers(stage)
	local texture = stage:texture({ size = 2, usages = { "TEXTURE_BINDING", "COPY_DST" } })
	stage.queue:writeTexture(texture, { width = 2, height = 2, bytesPerRow = 8 },
		ffi.new("uint8_t[16]", 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 0))
	return texture:createView({})
end

for _, address in ipairs({ "clamp-to-edge", "repeat", "mirrored-repeat" }) do
	for _, filter in ipairs({ "nearest", "linear" }) do
		scene("a texture, " .. address .. " and " .. filter, function(stage)
			return show(stage, checkers(stage), stage:sampler(filter, address), 4, -1.5, -1.5)
		end)
	end
end

scene("a texture as it is", function(stage)
	return show(stage, checkers(stage), stage:sampler())
end, { [at(2, 2)] = { 255, 0, 0, 255 }, [at(12, 2)] = { 0, 255, 0, 255 }, [at(2, 12)] = { 0, 0, 255, 255 } })

scene("textures of one channel, of any width and with room between rows", function(stage)
	local texture = stage:texture({ format = "r8unorm", width = 5, height = 3, usages = { "TEXTURE_BINDING", "COPY_DST", "COPY_SRC" } })
	local tight = ffi.new("uint8_t[15]", 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130, 140, 150)
	stage.queue:writeTexture(texture, { width = 5, height = 3 }, tight)
	local parts = { stage:read(texture, { width = 5, height = 3, texel = 1 }) }
	local wide = ffi.new("uint8_t[24]", 1, 2, 3, 4, 5, 0, 0, 0, 6, 7, 8, 9, 10, 0, 0, 0, 11, 12, 13, 14, 15, 0, 0, 0)
	stage.queue:writeTexture(texture, { width = 5, height = 3, bytesPerRow = 8 }, wide)
	parts[2] = stage:read(texture, { width = 5, height = 3, texel = 1 })
	-- A row of it, further into the data.
	stage.queue:writeTexture(texture, { width = 5, height = 1, y = 1, bytesPerRow = 8, rowLength = 8, offset = 16 }, wide)
	parts[3] = stage:read(texture, { width = 5, height = 3, texel = 1 })
	parts[4] = show(stage, texture:createView({}), stage:sampler())
	return table.concat(parts)
end)

scene("smaller versions of a texture", function(stage)
	local texture = stage:texture({ size = 4, mips = 3, usages = { "TEXTURE_BINDING", "COPY_DST", "COPY_SRC" } })
	for level = 0, 2 do
		local size = 4 / 2 ^ level
		local data = ffi.new("uint8_t[?]", size * size * 4, 0)
		for pixel = 0, size * size - 1 do data[pixel * 4 + level], data[pixel * 4 + 3] = 255, 255 end
		stage.queue:writeTexture(texture, { width = size, height = size, mip = level, bytesPerRow = size * 4 }, data)
	end
	local view = texture:createView({})
	local parts = {}
	-- 4 texels over 16 pixels is the biggest, 32 is half of that and 64 the smallest; 45 is between two of them.
	for index, scale in ipairs({ 1, 8, 16, 11.3 }) do
		parts[index] = show(stage, view, stage:sampler("nearest", "repeat", "nearest"), scale)
	end
	parts[5] = show(stage, view, stage:sampler("linear", "repeat", "linear"), 8)
	parts[6] = show(stage, texture:createView({ baseMipLevel = 1, levelCount = 1 }), stage:sampler("nearest", "repeat", "nearest"), 1)
	parts[7] = stage:read(texture, { width = 2, height = 2, mip = 1 })
	return table.concat(parts)
end, { [at(4, 4)] = { 255, 0, 0, 255 }, [at(4, 20)] = { 0, 255, 0, 255 }, [at(4, 36)] = { 0, 0, 255, 255 } })

local LAYERS = S.shader({
	name = "layers",
	bindings = { images = S.texture2DArray(0, 0), smooth = S.sampler(0, 1) },
	varyings = { uv = S.vec2 },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io)
		local corner = everywhere(io.vertexIndex)
		io.position = S.vec4(corner, 0, 1)
		io.uv = corner * 0.5 + 0.5
	end,
	fragment = function(io) io.result = S.sample(io.images, io.smooth, io.uv, S.floor(io.uv.x * 3)) end,
})

scene("layers, written and drawn to", function(stage)
	local texture = stage:texture({ size = SIZE, count = 3, usages = { "TEXTURE_BINDING", "COPY_DST", "COPY_SRC", "RENDER_ATTACHMENT" } })
	local data = ffi.new("uint8_t[?]", SIZE * SIZE * 4, 90)
	for layer = 0, 2 do
		stage.queue:writeTexture(texture, { width = SIZE, height = SIZE, layer = layer, bytesPerRow = SIZE * 4 }, data)
	end
	local encoder = stage.device:createCommandEncoder()
	for index, layer in ipairs({ 1, 2 }) do
		stage:pass(encoder, { texture:createView({ dimension = "2d", baseArrayLayer = layer, layerCount = 1 }) }, function() end,
			{ ops = { { type = "clear", color = { r = index - 1, g = 2 - index, b = 0, a = 1 } } } })
	end
	stage.queue:submit(encoder:finish())

	local layout, group = stage:bind(LAYERS, { images = texture:createView({ dimension = "2d-array" }), smooth = stage:sampler() })
	local pipeline = stage:pipeline(LAYERS, { layout = layout })
	return stage:picture(function(recorder)
		recorder:setPipeline(pipeline)
		recorder:setBindGroup(0, group)
		recorder:draw(6, 1)
	end) .. stage:read(texture, { layer = 1 }) .. show(stage, texture:createView({ dimension = "2d", baseArrayLayer = 2, layerCount = 1 }), stage:sampler())
end, { [at(1, 1)] = { 90, 90, 90, 90 }, [at(14, 1)] = { 255, 0, 0, 255 }, [at(3, 34)] = { 255, 0, 0, 255 } })

local TWO = S.shader({
	name = "two",
	outputs = { first = S.location(0, S.vec4), second = S.location(1, S.vec4) },
	vertex = function(io) io.position = S.vec4(everywhere(io.vertexIndex) * 0.5, 0, 1) end,
	fragment = function(io)
		io.first = S.vec4(1, 0, 0, 0.5)
		io.second = S.vec4(0, 1, 0, 0.5)
	end,
})

scene("a level which is drawn to", function(stage)
	local texture = stage:texture({ mips = 2, usages = { "RENDER_ATTACHMENT", "COPY_SRC" } })
	local pipeline = stage:pipeline(WHERE)
	local encoder = stage.device:createCommandEncoder()
	for level = 0, 1 do
		stage:pass(encoder, { texture:createView({ baseMipLevel = level, levelCount = 1 }) }, function(recorder)
			recorder:setPipeline(pipeline)
			recorder:setViewport(0, 0, SIZE / 2 ^ level, SIZE / 2 ^ level)
			recorder:draw(6, 1)
		end)
	end
	stage.queue:submit(encoder:finish())
	return stage:read(texture) .. stage:read(texture, { mip = 1, width = 8, height = 8 })
end)

scene("two targets, each with its own start, blending and channels", function(stage)
	local first, second = stage:texture(), stage:texture()
	local pipeline = stage:pipeline(TWO, { targets = {
		{ format = "rgba8unorm", blend = "alpha-blending" },
		{ format = "rgba8unorm", writeMask = bit.bor(hood.ColorWrites.Green, hood.ColorWrites.Blue) },
	} })
	local encoder = stage.device:createCommandEncoder()
	stage:pass(encoder, { first:createView({}), second:createView({}) }, function(recorder)
		recorder:setPipeline(pipeline)
		recorder:setViewport(0, 0, SIZE, SIZE)
		recorder:draw(6, 1)
	end, { ops = { { type = "clear", color = { r = 0, g = 0, b = 1, a = 1 } }, { type = "clear", color = { r = 1, g = 0, b = 1, a = 1 } } } })
	stage.queue:submit(encoder:finish())
	return stage:read(first) .. stage:read(second)
end, { [at(0, 0)] = { 0, 0, 255, 255 }, [at(0, 16)] = { 255, 0, 255, 255 }, [at(8, 24)] = { 255, 255, 0, 255 } })

scene("a pass which goes on with what is there", function(stage)
	local target = stage:texture()
	local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0, 1, 0, 1, 0, 0, 1 }, { -0.5, -0.5, 0.5, 0.5, 0, 0, 1, 0, 1 }))
	local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT } })
	local encoder = stage.device:createCommandEncoder()
	for index = 0, 1 do
		stage:pass(encoder, { target:createView({}) }, function(recorder)
			recorder:setPipeline(pipeline)
			recorder:setViewport(0, 0, SIZE, SIZE)
			recorder:setVertexBuffer(0, vertices)
			recorder:draw(6, 1, index * 6)
		end, { ops = { index == 0 and { type = "clear", color = { r = 0, g = 0, b = 1, a = 1 } } or { type = "load" } } })
	end
	stage.queue:submit(encoder:finish())
	return stage:read(target)
end, { [at(1, 1)] = { 255, 0, 0, 255 }, [at(8, 8)] = { 0, 255, 0, 255 }, [at(15, 1)] = { 0, 0, 255, 255 } })

for _, format in ipairs({ "bgra8unorm", "rgba8unorm-srgb", "bgra8unorm-srgb" }) do
	scene("a target of " .. format, function(stage)
		local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0, 1, 0, 1, 0.5, 0.25, 0.5 }))
		local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, target = { format = format, blend = "alpha-blending" } })
		return stage:picture(function(encoder)
			encoder:setPipeline(pipeline)
			encoder:setVertexBuffer(0, vertices)
			encoder:draw(6, 1)
		end, { format = format, op = { type = "clear", color = { r = 0, g = 0.5, b = 1, a = 1 } } })
	end)
end

scene("a texture made after another one is gone", function(stage)
	local parts = {}
	for index = 1, 4 do
		local target = stage:texture()
		local encoder = stage.device:createCommandEncoder()
		stage:pass(encoder, { target:createView({}) }, function() end, { ops = { { type = "clear", color = { r = index / 5, g = 0, b = 0, a = 1 } } } })
		stage.queue:submit(encoder:finish())
		parts[index] = stage:read(target)
		target:destroy()
	end
	return table.concat(parts)
end, { [at(0, 0)] = { 51, 0, 0, 255 }, [at(0, 16)] = { 102, 0, 0, 255 }, [at(0, 48)] = { 204, 0, 0, 255 } })

scene("writes are in order with the draws, and are what the data was then", function(stage)
	local target = stage:texture()
	local pipeline = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT } })
	local buffer = stage.device:createBuffer({ size = 168, usages = { "VERTEX", "COPY_DST" } })
	local data = ffi.new("float[42]")
	local encoder = stage.device:createCommandEncoder()
	for index, rectangle in ipairs({ { -1, -1, 0, 1, 0, 1, 0, 0, 1 }, { 0, -1, 1, 1, 0, 0, 1, 0, 1 } }) do
		ffi.copy(data, rectangles(rectangle), 168)
		encoder:writeBuffer(buffer, 168, data)
		stage:pass(encoder, { target:createView({}) }, function(recorder)
			recorder:setPipeline(pipeline)
			recorder:setViewport(0, 0, SIZE, SIZE)
			recorder:setVertexBuffer(0, buffer)
			recorder:draw(6, 1)
		end, index > 1 and { ops = { { type = "load" } } } or nil)
	end
	ffi.fill(data, 168)
	stage.queue:submit(encoder:finish())
	return stage:read(target)
end, { [at(2, 2)] = { 255, 0, 0, 255 }, [at(12, 2)] = { 0, 255, 0, 255 } })

local COUNT = 16
local Item = S.struct("Item", { place = S.vec2, tint = S.vec3, number = S.uint })
local Items = S.array(Item)
local Numbers = S.struct("Numbers", { scale = S.float, turn = S.mat3, add = S.int, last = S.vec3 })

local FILL = S.shader({
	name = "fill",
	workgroupSize = { 4, 1, 1 },
	bindings = { items = S.readWrite(0, 0, Items), numbers = S.uniform(0, 1, Numbers) },
	compute = function(io)
		local index = io.globalId.x
		local item, numbers = io.items[index], io.numbers
		local column = index % 4
		item.place = S.vec2(column, S.floor(index / 4)) * 0.5 - 1
		item.tint = numbers.turn * S.vec3(S.float(column) / 4, S.float(index) / 16, numbers.scale) + numbers.last
		item.number = S.uint(S.int(item.number) * 3 + io.groupId.x * 100 + io.localId.x + numbers.add)
	end,
})

local ITEMS = S.shader({
	name = "items",
	bindings = { items = S.storage(0, 0, Items) },
	varyings = { shade = S.flat(S.vec4) },
	outputs = { result = S.location(0, S.vec4) },
	vertex = function(io)
		local item = io.items[io.instanceIndex]
		local corner = CORNERS[io.vertexIndex + 1] or S.vec2(0)
		io.position = S.vec4(item.place + corner * 0.5, 0, 1)
		io.shade = S.vec4(item.tint, S.float(item.number % 256) / 255)
	end,
	fragment = function(io) io.result = io.shade end,
})

scene("a compute shader, and a draw of what it wrote", function(stage)
	local items = S.ctype(S.array(Item, COUNT), "std430")()
	for index = 0, COUNT - 1 do items[index].number = index end
	local size = ffi.sizeof(items)
	local buffer = stage.device:createBuffer({ size = size, usages = { "STORAGE", "COPY_DST", "COPY_SRC", "MAP_READ" } })
	stage.queue:writeBuffer(buffer, size, items)
	local numbers = S.ctype(Numbers, "std140")()
	numbers.scale, numbers.add = 0.5, 7
	numbers.last[0], numbers.last[1], numbers.last[2] = 0.1, 0, 0.2
	numbers.turn[0][0], numbers.turn[1][2], numbers.turn[2][1] = 1, 1, 1
	local uniform = stage:buffer({ "UNIFORM" }, numbers)

	local fillLayout, fillGroup = stage:bind(FILL, { items = buffer, numbers = uniform })
	local fill = stage.device:createComputePipeline({ layout = fillLayout, module = FILL })
	local layout, group = stage:bind(ITEMS, { items = buffer })
	local pipeline = stage:pipeline(ITEMS, { layout = layout })

	local target = stage:texture()
	local encoder = stage.device:createCommandEncoder()
	encoder:beginComputePass({})
	encoder:setComputePipeline(fill)
	encoder:setBindGroup(0, fillGroup)
	encoder:dispatchWorkgroups(COUNT / 4, 1, 1)
	encoder:endComputePass()
	stage:pass(encoder, { target:createView({}) }, function(recorder)
		recorder:setPipeline(pipeline)
		recorder:setBindGroup(0, group)
		recorder:setViewport(0, 0, SIZE, SIZE)
		recorder:draw(6, COUNT)
	end)
	stage.queue:submit(encoder:finish())

	-- Only what is a whole number: the last bits of the others are the driver's.
	local values = ffi.cast(ffi.typeof("$ *", S.ctype(Item, "std430")), ffi.cast("const void *", stage:readBuffer(buffer, size)))
	local written = {}
	for index = 0, COUNT - 1 do written[index + 1] = string.format("%d ", values[index].number) end
	return stage:read(target) .. table.concat(written)
end)

local PAINT = S.shader({
	name = "paint",
	workgroupSize = { 4, 4, 1 },
	bindings = { image = S.storageTexture2D(0, 0, "rgba8unorm") },
	compute = function(io)
		local texel = S.ivec2(io.globalId.xy)
		S.write(io.image, texel, S.vec4(S.vec2(texel) / 15, texel.x > texel.y and 1 or 0, 1))
	end,
})

local DOUBLE = S.shader({
	name = "double",
	workgroupSize = { 64, 1, 1 },
	bindings = { from = S.storage(0, 0, S.array(S.uint)), into = S.readWrite(0, 1, S.array(S.uint)) },
	compute = function(io) io.into[io.globalId.x] = S.uint(S.int(io.from[io.globalId.x]) * 2 + 1) end,
})

scene("dispatches which read what the last one wrote", function(stage)
	local COUNT_OF, SIZE_OF = 4096, 4096 * 4
	local numbers = ffi.new("uint32_t[?]", COUNT_OF)
	for index = 0, COUNT_OF - 1 do numbers[index] = index end
	local usages = { "STORAGE", "COPY_DST", "COPY_SRC", "MAP_READ" }
	local first = stage.device:createBuffer({ size = SIZE_OF, usages = usages })
	local second = stage.device:createBuffer({ size = SIZE_OF, usages = usages })
	stage.queue:writeBuffer(first, SIZE_OF, numbers)
	local layout, there = stage:bind(DOUBLE, { from = first, into = second })
	local _, back = stage:bind(DOUBLE, { from = second, into = first })
	local pipeline = stage.device:createComputePipeline({ layout = layout, module = DOUBLE })
	local encoder = stage.device:createCommandEncoder()
	encoder:beginComputePass({})
	encoder:setComputePipeline(pipeline)
	for round = 1, 8 do
		encoder:setBindGroup(0, round % 2 == 1 and there or back)
		encoder:dispatchWorkgroups(COUNT_OF / 64, 1, 1)
	end
	encoder:endComputePass()
	stage.queue:submit(encoder:finish())
	local bytes = stage:readBuffer(first, SIZE_OF)
	local values = ffi.cast("const uint32_t *", bytes)
	for index = 0, COUNT_OF - 1 do
		if values[index] ~= index * 256 + 255 then error("number " .. index .. " is " .. values[index]) end
	end
	return bytes
end)

scene("a texture a compute shader writes", function(stage)
	local texture = stage:texture({ usages = { "STORAGE_BINDING", "TEXTURE_BINDING", "COPY_SRC" } })
	local view = texture:createView({})
	local layout, group = stage:bind(PAINT, { image = view })
	local paint = stage.device:createComputePipeline({ layout = layout, module = PAINT })
	local encoder = stage.device:createCommandEncoder()
	encoder:beginComputePass({})
	encoder:setComputePipeline(paint)
	encoder:setBindGroup(0, group)
	encoder:dispatchWorkgroups(SIZE / 4, SIZE / 4, 1)
	encoder:endComputePass()
	stage.queue:submit(encoder:finish())
	return stage:read(texture) .. show(stage, view, stage:sampler())
end, { [at(15, 0)] = { 255, 0, 255, 255 }, [at(0, 15)] = { 0, 255, 0, 255 }, [at(15, 16)] = { 255, 0, 255, 255 } })

scene("a copy from one buffer to another", function(stage)
	local from = stage:buffer({ "COPY_SRC" }, ffi.new("uint32_t[8]", 1, 2, 3, 4, 5, 6, 7, 8))
	local into = stage.device:createBuffer({ size = 32, usages = { "COPY_DST", "COPY_SRC", "MAP_READ" } })
	stage.queue:writeBuffer(into, 32, ffi.new("uint32_t[8]"))
	local encoder = stage.device:createCommandEncoder()
	encoder:copyBuffer(from, into, 12, 8, 4)
	encoder:copyBuffer(from, into, 4, 0, 28)
	-- The last one of these stays, and is what is copied after it.
	for round = 1, 20 do encoder:writeBuffer(from, 4, ffi.new("uint32_t[1]", round * 100)) end
	encoder:copyBuffer(from, into, 4, 0, 0)
	encoder:copyBuffer(into, from, 4, 0, 4)
	encoder:copyBuffer(from, into, 4, 4, 16)
	stage.queue:submit(encoder:finish())
	return stage:readBuffer(into, 32)
end)

--- Numbers which are the same everywhere.
---@return fun(limit: number): number # From 0, below the limit
local function dice()
	local state = 1
	return function(limit)
		state = (state * 16807) % 2147483647
		return state % limit
	end
end

scene("many small writes, next to each other and over each other", function(stage)
	local SIZE_OF, random = 4096, dice()
	local buffer = stage.device:createBuffer({ size = SIZE_OF, usages = { "COPY_DST", "COPY_SRC", "MAP_READ" } })
	local wanted, data = ffi.new("uint8_t[?]", SIZE_OF), ffi.new("uint8_t[64]")
	stage.queue:writeBuffer(buffer, SIZE_OF, wanted, 0, SIZE_OF)
	local answer = {}
	for frame = 1, 5 do
		local encoder, following = stage.device:createCommandEncoder(), 0
		for write = 1, 1500 do
			local size = 4 * (1 + random(16))
			-- Mostly right after the last one.
			local offset = random(4) > 0 and following + size <= SIZE_OF and following or 4 * random((SIZE_OF - 64) / 4)
			following = offset + size
			for index = 0, size - 1 do data[index] = random(256) end
			ffi.copy(wanted + offset, data, size)
			-- The queue writes first, whatever is recorded before.
			if frame % 2 == 1 then
				stage.queue:writeBuffer(buffer, size, data, offset)
			else
				encoder:writeBuffer(buffer, size, data, offset)
			end
		end
		stage.queue:submit(encoder:finish())
		answer[frame] = stage:readBuffer(buffer, SIZE_OF)
		if answer[frame] ~= ffi.string(wanted, SIZE_OF) then error("frame " .. frame .. " did not write what it should have") end
	end
	return table.concat(answer)
end)

scene("buffers that come and go keep what is theirs", function(stage)
	local random, held, data = dice(), {}, ffi.new("uint8_t[?]", 40000)
	for round = 1, 400 do
		local slot = 1 + random(40)
		if held[slot] then held[slot].buffer:destroy() end
		-- Of all sizes, from ones that share memory to ones that do not.
		local size = 4 * (1 + random(random(3) == 0 and 10000 or 100))
		ffi.fill(data, size, round % 256)
		local buffer = stage.device:createBuffer({ size = size, usages = { "COPY_DST", "COPY_SRC", "MAP_READ" } })
		stage.queue:writeBuffer(buffer, size, data, 0, size)
		held[slot] = { buffer = buffer, size = size, byte = string.char(round % 256) }
		if round % 50 == 0 then stage.queue:submit(stage.device:createCommandEncoder():finish()) end
	end
	local bytes = {}
	for slot = 1, 40 do
		local one = held[slot]
		if one then
			if stage:readBuffer(one.buffer, one.size) ~= one.byte:rep(one.size) then error("buffer " .. slot .. " holds something else") end
			bytes[#bytes + 1] = one.byte:rep(4)
			one.buffer:destroy()
		end
	end
	return table.concat(bytes)
end)

scene("frames after each other, with what the last one left set", function(stage)
	local red = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, target = { writeMask = 1 } })
	local all = stage:pipeline(COLOURED, { buffers = { COLOURED_LAYOUT }, target = { blend = "alpha-blending" } })
	local first, second = stage:texture(), stage:texture()
	local views = { first:createView({}), second:createView({}) }
	local parts = {}
	for frame = 1, 3 do
		-- A buffer of its own, gone after the frame: the next may get the same name from the driver.
		local vertices = stage:buffer({ "VERTEX" }, rectangles({ -1, -1, 0, 1, 0, 1, frame / 3, 1, 1 }, { 0, -1, 1, 1, 0, 1, 1, frame / 3, 0.5 }))
		local encoder = stage.device:createCommandEncoder()
		for index, view in ipairs(views) do
			stage:pass(encoder, { view }, function(recorder)
				recorder:setViewport(0, 0, SIZE, SIZE)
				recorder:setPipeline(red)
				recorder:setVertexBuffer(0, vertices)
				recorder:draw(6, 1)
				if index == 2 then recorder:setPipeline(all) end
				recorder:draw(6, 1, 6)
			-- Clears every channel, though only red was written before.
			end, { ops = { { type = "clear", color = { r = 0, g = 1, b = frame / 5, a = 1 } } } })
		end
		stage.queue:submit(encoder:finish())
		vertices:destroy()
		parts[#parts + 1] = stage:read(first) .. stage:read(second)
	end
	return table.concat(parts)
end, { [at(2, 2)] = { 255, 255, 51, 255 }, [at(12, 2)] = { 255, 255, 51, 255 }, [at(2, 80)] = { 255, 255, 153, 255 } })

return scenes
