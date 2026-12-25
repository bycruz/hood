--- Runs what a command encoder recorded.
---
--- Every operation has a function that reads its operands from the stream and returns where the next one starts.
--- What OpenGL already has is not set again: that is known for one submit, since anything may be done to a
--- context between two of them.

local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants
local ffi = require("ffi")

local extra = require("hood-gl.extra")
local glConversions = require("hood-gl.convert")

local GLBuffer = require("hood-gl.buffer")
local GLVAO = require("hood-gl.vao")

local replay = {}

---@type table<string, number>
local ops = {}
replay.ops = ops

---@alias hood-gl.Operation fun(state: hood-gl.State, stream: any[], at: number): number

---@type hood-gl.Operation[]
local run = {}

---@param name string
---@param operation hood-gl.Operation
local function define(name, operation)
	run[#run + 1] = operation
	ops[name] = #run
end

-- Clip control's tokens, absent from glapi's enum tables: the corner window coordinates count
-- from, and the range z is measured in, which is 0 to 1 in Vulkan and WebGPU.
local LOWER_LEFT, UPPER_LEFT = 0x8CA1, 0x8CA2
local ZERO_TO_ONE = 0x935F
local COLOR, DEPTH, FRAMEBUFFER_SRGB = 0x1800, 0x1801, 0x8DB9
local FRAMEBUFFER, TRIANGLES = gl.FRAMEBUFFER, gl.TRIANGLES
local BLEND, DEPTH_TEST, CULL_FACE = gl.BLEND, gl.DEPTH_TEST, gl.CULL_FACE
local U16, U32 = gl.DataType.UnsignedShort, gl.DataType.UnsignedInt
local SRC_ALPHA, ONE_MINUS_SRC_ALPHA, ONE = gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, 1
local MAX_TARGETS = 8

local clearFloats, clearIntegers = ffi.new("float[4]"), ffi.new("uint32_t[4]")

---@class hood-gl.Framebuffer
---@field id number
---@field count number # Of colour attachments
---@field views number # Of all of them
---@field textures hood-gl.Texture[] # Colour, then depth
---@field levels number[]
---@field layers number[]

--- What there is of a context, and what it was last told.
---@class hood-gl.State
---@field framebuffers hood-gl.Framebuffer[]
---@field vaos table<string, hood-gl.VAO> # By what they read, see `hood-gl.Pipeline.vertexKey`
---@field programs table<hood-gl.Pipeline|hood-gl.ComputePipeline, number> # OpenGL's pipelines, which contexts do not share
---@field swept number # How many buffers were destroyed when the vertex arrays let go of theirs
---@field submit number # The one it was used in last
---@field inRenderPass boolean
---@field pipeline hood-gl.Pipeline?
---@field vao hood-gl.VAO?
---@field buffers table<number, hood-gl.Buffer|false> # What a draw reads, by slot
---@field offsets table<number, number>
---@field indices hood-gl.Buffer?
---@field indexSize number
---@field indexOffset number
---@field isBound boolean # Whether the vertex array has them, which then follows every change
---@field hasDispatched boolean
---@field framebuffer number?
---@field isBackbuffer boolean?
---@field depthTest boolean?
---@field depthFunc number?
---@field depthWrite boolean?
---@field cullMode number? # 0 for none
---@field frontFace number?
---@field blends table<number, boolean?>
---@field masks table<number, number?>

---@type table<hood-gl.Context, hood-gl.State>
local states = setmetatable({}, { __mode = "k" })

local submits = 0

-- Of the submit that is running.
local queueContext, renderContext ---@type hood-gl.Context, hood-gl.Context?
local current ---@type hood-gl.Context
local uploads ---@type ffi.cdata*?

---@param ctx hood-gl.Context
---@return hood-gl.State
local function stateOf(ctx)
	local state = states[ctx]
	if not state then
		state = {
			framebuffers = {}, vaos = {}, programs = setmetatable({}, { __mode = "k" }), swept = 0, submit = 0,
			inRenderPass = false, buffers = {}, offsets = {}, indexSize = 4, indexOffset = 0, isBound = false,
			hasDispatched = false, blends = {}, masks = {},
		}
		states[ctx] = state
	end
	if state.submit == submits then return state end

	state.submit = submits
	state.inRenderPass, state.isBound, state.hasDispatched = false, false, false
	state.pipeline, state.vao, state.indices = nil, nil, nil
	state.framebuffer, state.isBackbuffer = nil, nil
	state.depthTest, state.depthFunc, state.depthWrite, state.cullMode, state.frontFace = nil, nil, nil, nil, nil
	for index = 1, MAX_TARGETS do state.blends[index], state.masks[index] = nil, nil end
	for slot = 0, #state.buffers do state.buffers[slot] = nil end

	if state.swept ~= GLBuffer.destroyedCount then
		state.swept = GLBuffer.destroyedCount
		for _, vao in pairs(state.vaos) do vao:releaseDestroyed() end
	end
	return state
end

---@param state hood-gl.State
---@param target number # From 1
---@param mask number
local function setMask(state, target, mask)
	if state.masks[target] == mask then return end
	state.masks[target] = mask
	extra.glColorMaski(target - 1, bit.band(mask, 1) ~= 0, bit.band(mask, 2) ~= 0, bit.band(mask, 4) ~= 0,
		bit.band(mask, 8) ~= 0)
end

---@param state hood-gl.State
---@param isWritten boolean
local function setDepthWrite(state, isWritten)
	if state.depthWrite == isWritten then return end
	state.depthWrite = isWritten
	gl.depthMask(isWritten)
end

--[[
	Framebuffers
]]

---@param fbo number
---@param attachment number
---@param view hood-gl.TextureView
local function attach(fbo, attachment, view)
	local extents = view.descriptor and view.descriptor.extents
	if extents and (extents.count ~= nil or extents.dim == "3d") then
		gl.namedFramebufferTextureLayer(fbo, attachment, view.id, view.baseMipLevel, view.baseArrayLayer)
	else
		gl.namedFramebufferTexture(fbo, attachment, view.id, view.baseMipLevel)
	end
end

--- Lets go of the framebuffers of textures which are gone.
---@param framebuffers hood-gl.Framebuffer[]
local function dropStale(framebuffers)
	for index = #framebuffers, 1, -1 do
		local framebuffer = framebuffers[index]
		for _, texture in ipairs(framebuffer.textures) do
			if texture.destroyed then
				gl.deleteFramebuffers(1, ffi.new("unsigned int[1]", framebuffer.id))
				table.remove(framebuffers, index)
				break
			end
		end
	end
end

---@param framebuffer hood-gl.Framebuffer
---@param index number
---@param view hood-gl.TextureView
---@return boolean
local function draws(framebuffer, index, view)
	return framebuffer.textures[index] == view.texture and framebuffer.levels[index] == view.baseMipLevel
		and framebuffer.layers[index] == view.baseArrayLayer
end

--- Whether a framebuffer is the one of a pass: `at` is where its first attachment is in the stream.
---@param framebuffer hood-gl.Framebuffer
---@param stream any[]
---@param at number
---@param count number
---@param views number
---@return boolean
local function fits(framebuffer, stream, at, count, views)
	if framebuffer.count ~= count or framebuffer.views ~= views then return false end
	for index = 1, count do
		if not draws(framebuffer, index, stream[at + (index - 1) * 6]) then return false end
	end
	return views == count or draws(framebuffer, views, stream[at + count * 6])
end

---@param state hood-gl.State
---@param stream any[]
---@param at number
---@param count number
---@param views number
---@return hood-gl.Framebuffer
local function createFramebuffer(state, stream, at, count, views)
	dropStale(state.framebuffers)

	local id = gl.createFramebuffer()
	local framebuffer = { id = id, count = count, views = views, textures = {}, levels = {}, layers = {} }
	local drawn = ffi.new("unsigned int[?]", math.max(1, count))
	for index = 1, views do
		local isColor = index <= count
		local view = stream[at + (index - 1) * 6] --[[@as hood-gl.TextureView]]
		attach(id, isColor and gl.COLOR_ATTACHMENT0 + (index - 1) or gl.DEPTH_ATTACHMENT, view)
		framebuffer.textures[index] = view.texture
		framebuffer.levels[index], framebuffer.layers[index] = view.baseMipLevel, view.baseArrayLayer
		if isColor then drawn[index - 1] = gl.COLOR_ATTACHMENT0 + (index - 1) end
	end
	-- Without this only the first is drawn to.
	if count > 1 then extra.glNamedFramebufferDrawBuffers(id, count, drawn) end
	-- And without this one of only depth is not complete.
	if count == 0 then
		gl.namedFramebufferDrawBuffer(id, gl.NONE)
		gl.namedFramebufferReadBuffer(id, gl.NONE)
	end

	state.framebuffers[#state.framebuffers + 1] = framebuffer
	return framebuffer
end

---@param state hood-gl.State
---@param stream any[]
---@param at number
---@param count number
---@param views number
---@return number
local function framebufferFor(state, stream, at, count, views)
	-- Most textures are always drawn to together with the same ones.
	local first = (stream[at] --[[@as hood-gl.TextureView]]).texture
	local last = first.framebuffers and first.framebuffers[state]
	if last and fits(last, stream, at, count, views) then return last.id end

	local framebuffers, found = state.framebuffers, nil
	for index = 1, #framebuffers do
		if fits(framebuffers[index], stream, at, count, views) then
			found = framebuffers[index]
			break
		end
	end
	found = found or createFramebuffer(state, stream, at, count, views)

	if not first.framebuffers then first.framebuffers = setmetatable({}, { __mode = "k" }) end
	first.framebuffers[state] = found
	return found.id
end

--[[
	Operations
]]

--- Makes another context the one that is drawn with.
---@param ctx hood-gl.Context
---@return hood-gl.State
local function switchTo(ctx)
	if ctx ~= current then
		-- What shaders wrote is only sure to be seen by another context once they are done.
		local before = stateOf(current)
		if before.hasDispatched then
			before.hasDispatched = false
			gl.finish()
		end
		current = ctx
		ctx:makeCurrent()
	end
	return stateOf(ctx)
end

define("beginRendering", function(state, stream, at)
	if state.inRenderPass then
		error("hood: beginRendering was called while a render pass is already open")
	end

	local count, hasDepth = stream[at + 1], stream[at + 2]
	at = at + 3
	local views = count + (hasDepth and 1 or 0)
	if views == 0 then error("hood: a pass needs something to draw to") end

	-- A swapchain texture has no id and carries its own context. Offscreen rendering uses the window context
	-- when there is one: the contexts share GL objects, but creating FBOs in the headless one crashes NVIDIA
	-- on the next window→headless switch, since they use different X displays.
	local first = stream[at] --[[@as hood-gl.TextureView]]
	local isBackbuffer = first.id == nil
	state = switchTo(isBackbuffer and first.context or renderContext or queueContext)
	state.inRenderPass = true

	local framebuffer = isBackbuffer and 0 or framebufferFor(state, stream, at, count, views)
	if state.framebuffer ~= framebuffer then
		state.framebuffer = framebuffer
		gl.bindFramebuffer(FRAMEBUFFER, framebuffer)
	end

	if state.isBackbuffer ~= isBackbuffer then
		state.isBackbuffer = isBackbuffer
		-- OpenGL counts framebuffer rows up from the bottom and Vulkan counts them down from
		-- the top. With the origin at the upper left, geometry is turned over inside the
		-- viewport and a texture comes out in the row order Vulkan leaves it in, so both
		-- backends agree.
		--
		-- The window is left alone: what it displays is its bottom row either way.
		gl.clipControl(isBackbuffer and LOWER_LEFT or UPPER_LEFT, ZERO_TO_ONE)

		-- Only a texture with an sRGB format encodes what is written. A window takes it as it is.
		if isBackbuffer then gl.disable(FRAMEBUFFER_SRGB) else gl.enable(FRAMEBUFFER_SRGB) end
	end

	for index = 1, count do
		local view = stream[at] --[[@as hood-gl.TextureView]]
		if stream[at + 1] then
			-- The channels the last pipeline did not write to are cleared, too.
			setMask(state, index, 0xF)
			local isInteger = view.descriptor ~= nil and view.descriptor.format == "rgba8uint"
			local into = isInteger and clearIntegers or clearFloats
			into[0], into[1], into[2], into[3] = stream[at + 2], stream[at + 3], stream[at + 4], stream[at + 5]
			if isInteger then
				extra.glClearBufferuiv(COLOR, index - 1, into)
			else
				extra.glClearBufferfv(COLOR, index - 1, into)
			end
		end
		stream[at] = false
		at = at + 6
	end

	if hasDepth then
		if stream[at + 1] then
			setDepthWrite(state, true)
			clearFloats[0] = stream[at + 2]
			extra.glClearBufferfv(DEPTH, 0, clearFloats)
		end
		stream[at] = false
		at = at + 3
	end
	return at
end)

define("endRendering", function(state, _, at)
	if not state.inRenderPass then
		error("hood: endRendering was called with no open render pass")
	end
	state.inRenderPass = false
	return at + 1
end)

define("setViewport", function(_, stream, at)
	gl.viewport(stream[at + 1], stream[at + 2], stream[at + 3], stream[at + 4])
	return at + 5
end)

---@param state hood-gl.State
---@param pipeline hood-gl.Pipeline
---@return number
local function createProgram(state, pipeline)
	local program = pipeline:genForCurrentContext()
	state.programs[pipeline] = program
	return program
end

---@param pipeline hood-gl.Pipeline
---@param state hood-gl.State
---@return hood-gl.VAO
local function createVertexArray(state, pipeline)
	local vao = GLVAO.new(pipeline.vertexBuffers)
	state.vaos[pipeline.vertexKey] = vao
	return vao
end

---@param state hood-gl.State
---@param pipeline hood-gl.Pipeline
---@param target number # From 1
local function setTarget(state, pipeline, target)
	local blends = pipeline.blends[target]
	if state.blends[target] ~= blends then
		state.blends[target] = blends
		if blends then
			extra.glEnablei(BLEND, target - 1)
			extra.glBlendFuncSeparatei(target - 1, SRC_ALPHA, ONE_MINUS_SRC_ALPHA, ONE, ONE_MINUS_SRC_ALPHA)
		else
			extra.glDisablei(BLEND, target - 1)
		end
	end
	setMask(state, target, pipeline.masks[target])
end

define("setPipeline", function(state, stream, at)
	local pipeline = stream[at + 1] --[[@as hood-gl.Pipeline]]
	stream[at + 1] = false
	if state.pipeline ~= pipeline then
		state.pipeline = pipeline
		gl.bindProgramPipeline(state.programs[pipeline] or createProgram(state, pipeline))

		local vao = state.vaos[pipeline.vertexKey] or createVertexArray(state, pipeline)
		if state.vao ~= vao then
			state.vao, state.isBound = vao, false
			vao:bind()
		end
	end

	-- Also for the same pipeline: a pass that cleared has changed the masks.
	local depthTest = pipeline.depthTest
	if state.depthTest ~= depthTest then
		state.depthTest = depthTest
		if depthTest then gl.enable(DEPTH_TEST) else gl.disable(DEPTH_TEST) end
	end
	if depthTest then
		if state.depthFunc ~= pipeline.depthFunc then
			state.depthFunc = pipeline.depthFunc
			gl.depthFunc(pipeline.depthFunc)
		end
		setDepthWrite(state, pipeline.depthWrite)
	end

	local cullMode = pipeline.cullMode
	if state.cullMode ~= cullMode then
		if cullMode == 0 then
			gl.disable(CULL_FACE)
		else
			if (state.cullMode or 0) == 0 then gl.enable(CULL_FACE) end
			gl.cullFace(cullMode)
		end
		state.cullMode = cullMode
	end
	-- Also without culling, as a shader may ask which side it is.
	if state.frontFace ~= pipeline.frontFace then
		state.frontFace = pipeline.frontFace
		gl.frontFace(pipeline.frontFace)
	end

	-- Most have one, and a loop which runs once is what the compiler gives up on.
	if pipeline.targetCount > 0 then setTarget(state, pipeline, 1) end
	for target = 2, pipeline.targetCount do setTarget(state, pipeline, target) end
	return at + 2
end)

define("setVertexBuffer", function(state, stream, at)
	local slot, buffer, offset = stream[at + 1], stream[at + 2], stream[at + 3]
	state.buffers[slot], state.offsets[slot] = buffer, offset
	if state.isBound and slot < state.vao.count then state.vao:setVertexBuffer(slot, buffer, offset) end
	stream[at + 2] = false
	return at + 4
end)

define("setIndexBuffer", function(state, stream, at)
	state.indices, state.indexSize, state.indexOffset = stream[at + 1], stream[at + 2], stream[at + 3]
	if state.isBound then state.vao:setIndexBuffer(state.indices) end
	stream[at + 1] = false
	return at + 4
end)

--- The buffers a draw reads may be set before the pipeline and stay for the next one. How they are read is the
--- pipeline's to say, so they are bound for a draw.
---@param state hood-gl.State
local function bindVertices(state)
	local vao, pipeline = state.vao, state.pipeline
	if not vao or not pipeline or not state.inRenderPass then error("hood: a draw needs a render pass and a pipeline") end
	state.isBound = true

	for slot = 0, vao.count - 1 do
		local buffer = state.buffers[slot]
		if not buffer then error("hood: the pipeline reads vertex buffer " .. slot .. ", and none is set") end
		vao:setVertexBuffer(slot, buffer, state.offsets[slot])
	end
	if state.indices then vao:setIndexBuffer(state.indices) end
end

---@type hood-gl.Operation
local function draw(state, stream, at)
	if not state.isBound then bindVertices(state) end
	extra.glDrawArraysInstancedBaseInstance(TRIANGLES, stream[at + 3], stream[at + 1], stream[at + 2], stream[at + 4])
	return at + 5
end
define("draw", draw)

define("drawIndexed", function(state, stream, at)
	if not state.isBound then bindVertices(state) end
	-- The first index is scaled: indices address bytes into the element buffer.
	local size = state.indexSize
	extra.glDrawElementsInstancedBaseVertexBaseInstance(TRIANGLES, stream[at + 1], size == 2 and U16 or U32,
		ffi.cast("const void *", state.indexOffset + stream[at + 3] * size), stream[at + 2], stream[at + 4], stream[at + 5])
	return at + 6
end)

define("drawIndexedIndirect", function(state, stream, at)
	-- glDrawElementsIndirect issues exactly one draw and ignores the count, so the multi
	-- form is what issues them all. Each command carries its own firstIndex and vertex.
	if not state.isBound then bindVertices(state) end
	if state.indexOffset ~= 0 then
		error("hood: OpenGL draws from a buffer only with indices that start at 0 of theirs")
	end
	gl.bindBuffer(gl.DRAW_INDIRECT_BUFFER, stream[at + 1].id)
	gl.multiDrawElementsIndirect(TRIANGLES, state.indexSize == 2 and U16 or U32, ffi.cast("const void *", stream[at + 2]),
		stream[at + 3], stream[at + 4])
	gl.bindBuffer(gl.DRAW_INDIRECT_BUFFER, 0)
	stream[at + 1] = false
	return at + 5
end)

-- Of the group that is being bound.
local entry = 1

define("setBindGroup", function(_, stream, at)
	local following = (stream[at + 1] --[[@as hood-gl.BindGroup]]):bind(entry)
	if following then
		entry = following
		return at -- Comes back for that one
	end
	entry = 1
	stream[at + 1] = false
	return at + 2
end)

define("writeBuffer", function(_, stream, at)
	local buffer = stream[at + 1] --[[@as hood-gl.Buffer]]
	gl.namedBufferSubData(buffer.id, stream[at + 2], stream[at + 3], uploads + stream[at + 4])
	stream[at + 1] = false
	return at + 5
end)

define("copyBuffer", function(_, stream, at)
	extra.glCopyNamedBufferSubData(stream[at + 1].id, stream[at + 2].id, stream[at + 4], stream[at + 5], stream[at + 3])
	stream[at + 1], stream[at + 2] = false, false
	return at + 6
end)

---@type hood.TextureWriteDescriptor
local written = { width = 0, height = 0 }

define("writeTexture", function(_, stream, at)
	local texture = stream[at + 1] --[[@as hood-gl.Texture]]
	written.width, written.height, written.depth = stream[at + 2], stream[at + 3], stream[at + 4]
	written.bytesPerRow, written.rowsPerImage = stream[at + 5], stream[at + 6]
	written.mip, written.layer, written.y = stream[at + 7], stream[at + 8], stream[at + 9]
	texture:writeData(written, uploads + stream[at + 10])
	stream[at + 1] = false
	return at + 11
end)

define("copyTextureToBuffer", function(_, stream, at)
	local texture, buffer = stream[at + 1] --[[@as hood-gl.Texture]], stream[at + 2] --[[@as hood-gl.Buffer]]
	local format = assert(glConversions.textureFormat[texture.descriptor.format],
		"Unsupported texture format for copyTextureToBuffer")
	local dataType = assert(glConversions.textureType[texture.descriptor.format],
		"Unsupported texture format for copyTextureToBuffer")

	gl.pixelStorei(gl.PACK_ALIGNMENT, 1)
	gl.pixelStorei(gl.PACK_ROW_LENGTH, stream[at + 11])
	gl.pixelStorei(gl.PACK_IMAGE_HEIGHT, stream[at + 12])

	gl.bindBuffer(gl.PIXEL_PACK_BUFFER, buffer.id)
	gl.getTextureSubImage(texture.id, stream[at + 3], stream[at + 4], stream[at + 5], stream[at + 6], stream[at + 7],
		stream[at + 8], stream[at + 9], format, dataType, buffer.descriptor.size, ffi.cast("void *", stream[at + 10]))
	gl.bindBuffer(gl.PIXEL_PACK_BUFFER, 0)

	gl.pixelStorei(gl.PACK_ALIGNMENT, 4)
	gl.pixelStorei(gl.PACK_ROW_LENGTH, 0)
	gl.pixelStorei(gl.PACK_IMAGE_HEIGHT, 0)
	stream[at + 1], stream[at + 2] = false, false
	return at + 13
end)

define("setComputePipeline", function(state, stream, at)
	local pipeline = stream[at + 1] --[[@as hood-gl.ComputePipeline]]
	gl.bindProgramPipeline(state.programs[pipeline] or createProgram(state, pipeline))
	-- The one for drawing is bound to the same place.
	state.pipeline = nil
	stream[at + 1] = false
	return at + 2
end)

define("dispatchWorkgroups", function(state, stream, at)
	gl.dispatchCompute(stream[at + 1], stream[at + 2], stream[at + 3])
	gl.memoryBarrier(gl.ALL_BARRIER_BITS)
	state.hasDispatched = true
	return at + 4
end)

---@param stream any[]
---@param length number
---@param upload ffi.cdata*? # What the writes read from
---@param queueCtx hood-gl.Context # Which is current
---@param renderCtx hood-gl.Context?
function replay.run(stream, length, upload, queueCtx, renderCtx)
	submits, entry = submits + 1, 1
	queueContext, renderContext, current, uploads = queueCtx, renderCtx, queueCtx, upload

	local state, at = stateOf(queueCtx), 1
	while at <= length do
		local operation = stream[at]
		at = run[operation](state, stream, at)
		-- The only one that may go to another context.
		if operation == 1 then state = stateOf(current) end
	end

	if renderCtx and renderCtx ~= current and state.hasDispatched then gl.finish() end
	state.pipeline, state.indices, uploads = nil, nil, nil
end

return replay
