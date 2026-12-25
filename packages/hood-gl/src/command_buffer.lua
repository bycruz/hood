local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants
local glConversions = require("hood-gl.convert")
local ffi = require("ffi")

local core = require("hood-core")
local layout = require("hood-core.layout")
local extra = require("hood-gl.extra")

local GLVAO = require("hood-gl.vao")

-- Clip control's tokens, absent from glapi's enum tables: the corner window coordinates count
-- from, and the range z is measured in, which is 0 to 1 in Vulkan and WebGPU.
local LOWER_LEFT, UPPER_LEFT = 0x8CA1, 0x8CA2
local ZERO_TO_ONE = 0x935F

local COLOR, FRAMEBUFFER_SRGB = 0x1800, 0x8DB9
local ONE = 1

local clearFloats, clearIntegers = ffi.new("float[4]"), ffi.new("uint32_t[4]")

---@class hood-gl.CommandBuffer
---@field commands hood-gl.Command[]
local GLCommandBuffer = {}
GLCommandBuffer.__index = GLCommandBuffer

---@param commands hood-gl.Command[]
function GLCommandBuffer.new(commands)
	return setmetatable({ commands = commands }, GLCommandBuffer)
end

---@param op hood.LoadOp
---@param target number # Which colour attachment
---@param isInteger boolean
local function executeOp(op, target, isInteger)
	if op.type ~= "clear" then return end

	-- The channels the last pipeline did not write to are cleared, too.
	extra.glColorMaski(target, true, true, true, true)
	local color, into = op.color, isInteger and clearIntegers or clearFloats
	into[0], into[1], into[2], into[3] = color.r, color.g, color.b, color.a
	if isInteger then
		extra.glClearBufferuiv(COLOR, target, into)
	else
		extra.glClearBufferfv(COLOR, target, into)
	end
end

---@param op hood.DepthOp
local function executeDepthOp(op)
	if op.type == "clear" then
		gl.depthMask(true)
		gl.clearDepthf(op.depth)
		gl.clear(gl.DEPTH_BUFFER_BIT)
	end
end

---@type table<hood-gl.Context, hood-gl.VAO>
local vaos = setmetatable({}, {
	__mode = "k",
})

--- TODO: Probably need to support multiple contexts too?
---@type table<hood-gl.Pipeline, hood-gl.RawPipeline>
local pipelines = setmetatable({}, {
	__mode = "k",
})

---@type table<hood-gl.ComputePipeline, hood-gl.RawComputePipeline>
local computePipelines = setmetatable({}, {
	__mode = "k",
})

-- FBOs cannot be shared across GL contexts, so the cache is keyed by context first (weakly, so
-- entries go when the context does) and by attachment signature second.
---@type table<hood-gl.Context, table<string, { id: number, textures: hood-gl.Texture[] }>>
local fboCache = setmetatable({}, { __mode = "k" })

---@param descriptor hood.RenderPassDescriptor
local function makeAttachmentKey(descriptor)
	local parts = {}
	for i, att in ipairs(descriptor.colorAttachments) do
		local view = att.texture --[[@as hood-gl.TextureView]]
		parts[#parts + 1] = string.format("c%d:%d:%d:%d", i, view.id, view.baseMipLevel, view.baseArrayLayer)
	end
	if descriptor.depthStencilAttachment then
		local view = descriptor.depthStencilAttachment.texture --[[@as hood-gl.TextureView]]
		parts[#parts + 1] = string.format("d:%d:%d:%d", view.id, view.baseMipLevel, view.baseArrayLayer)
	end
	return table.concat(parts, "|")
end

--- Lets go of the framebuffers of textures which are gone: the driver hands their names out again, and what
--- would be drawn to is the texture that had it before.
---@param cache table<string, { id: number, textures: hood-gl.Texture[] }>
local function dropStale(cache)
	for key, framebuffer in pairs(cache) do
		for _, texture in ipairs(framebuffer.textures) do
			if texture.destroyed then
				gl.deleteFramebuffers(1, ffi.new("unsigned int[1]", framebuffer.id))
				cache[key] = nil
				break
			end
		end
	end
end

--- Whether every texture of a framebuffer is the one it was made with.
---@param framebuffer { id: number, textures: hood-gl.Texture[] }
---@return boolean
local function isAlive(framebuffer)
	for _, texture in ipairs(framebuffer.textures) do
		if texture.destroyed then return false end
	end
	return true
end

---@param fbo number
---@param glAttachment number
---@param view hood-gl.TextureView
local function attachTextureToFBO(fbo, glAttachment, view)
	local extents = view.descriptor and view.descriptor.extents
	local isLayered = extents and (extents.count ~= nil or extents.dim == "3d")
	if isLayered then
		gl.namedFramebufferTextureLayer(fbo, glAttachment, view.id, view.baseMipLevel, view.baseArrayLayer)
	else
		gl.namedFramebufferTexture(fbo, glAttachment, view.id, view.baseMipLevel)
	end
end

---@param ctx hood-gl.Context
---@param descriptor hood.RenderPassDescriptor
---@return number fbo GL framebuffer object handle
local function getOrCreateFBO(ctx, descriptor)
	if not fboCache[ctx] then
		fboCache[ctx] = {}
	end
	local cache = fboCache[ctx]
	local key = makeAttachmentKey(descriptor)
	local cached = cache[key]
	if cached and isAlive(cached) then return cached.id end
	dropStale(cache)

	local fbo = gl.createFramebuffer()
	local textures, drawn = {}, ffi.new("unsigned int[?]", math.max(1, #descriptor.colorAttachments))

	for i, att in ipairs(descriptor.colorAttachments) do
		local view = att.texture --[[@as hood-gl.TextureView]]
		attachTextureToFBO(fbo, gl.COLOR_ATTACHMENT0 + (i - 1), view)
		textures[#textures + 1] = view.texture
		drawn[i - 1] = gl.COLOR_ATTACHMENT0 + (i - 1)
	end
	-- Without this only the first is drawn to.
	if #descriptor.colorAttachments > 1 then extra.glNamedFramebufferDrawBuffers(fbo, #descriptor.colorAttachments, drawn) end

	if descriptor.depthStencilAttachment then
		local view = descriptor.depthStencilAttachment.texture --[[@as hood-gl.TextureView]]
		attachTextureToFBO(fbo, gl.DEPTH_ATTACHMENT, view)
		textures[#textures + 1] = view.texture
	end

	-- Depth-only FBOs need color reads/writes explicitly disabled.
	if #descriptor.colorAttachments == 0 then
		gl.namedFramebufferDrawBuffer(fbo, gl.NONE)
		gl.namedFramebufferReadBuffer(fbo, gl.NONE)
	end

	cache[key] = { id = fbo, textures = textures }
	return fbo
end

--- Whether each colour target blends, and the channels it takes.
---@param targets hood.ColorTargetState[]
local function setTargets(targets)
	for index, target in ipairs(targets) do
		local at = index - 1
		if target.blend == "alpha-blending" then
			extra.glEnablei(gl.BLEND, at)
			extra.glBlendFuncSeparatei(at, gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, ONE, gl.ONE_MINUS_SRC_ALPHA)
		else
			extra.glDisablei(gl.BLEND, at)
		end
		local mask = target.writeMask or 0xF
		extra.glColorMaski(at, bit.band(mask, 1) ~= 0, bit.band(mask, 2) ~= 0, bit.band(mask, 4) ~= 0, bit.band(mask, 8) ~= 0)
	end
end

--- The buffers a draw reads, which an app may set before the pipeline and which stay for the next one. Where
--- they are read from is the pipeline's to say, so they are bound for a draw.
---@class hood-gl.VertexState
---@field buffers table<number, hood-gl.Buffer> # By slot
---@field offsets table<number, number>
---@field isBound boolean
---@field attributes hood.VertexLayout.ResolvedAttribute[]?

---@param vertices hood-gl.VertexState
---@param vao hood-gl.VAO?
---@param pipeline hood-gl.Pipeline?
local function bindVertices(vertices, vao, pipeline)
	if vertices.isBound then return end
	if not vao or not pipeline then error("hood: a draw needs a render pass and a pipeline") end
	vertices.isBound = true

	vao:reset()
	for index, buffer in ipairs(pipeline.vertex.buffers or {}) do
		local held = vertices.buffers[index - 1]
		if not held then error("hood: the pipeline reads vertex buffer " .. index - 1 .. ", and none is set") end
		vao:setVertexBuffer(held, buffer, index - 1, vertices.offsets[index - 1], vertices.attributes)
	end
end

---@param queueCtx hood-gl.Context  # The headless context (resource ops, compute)
---@param renderCtx hood-gl.Context? # The window context for rendering; nil in headless-only setups
---@param self hood-gl.CommandBuffer
function GLCommandBuffer:execute(queueCtx, renderCtx)
	---@type hood-gl.ComputePipeline?
	local computePipeline

	---@type hood-gl.Pipeline?
	local pipeline

	---@type hood-gl.VAO?
	local vao

	---@type hood-gl.VertexState
	local vertices = { buffers = {}, offsets = {}, isBound = false }

	local indexType = gl.UNSIGNED_INT
	local indexSize = 4
	local indexOffset = 0

	-- So a mismatched end is reported rather than unbinding someone else's framebuffer.
	local inRenderPass = false

	for _, command in ipairs(self.commands) do
		if command.type == "beginRendering" then
			if inRenderPass then
				error("hood: beginRendering was called while a render pass is already open")
			end
			inRenderPass = true

			local attachments = command.descriptor.colorAttachments
			local depthStencilAttachment = command.descriptor.depthStencilAttachment

			-- Which context to make current, and whether this draws to the screen. A swapchain
			-- texture has no id and carries its own context; offscreen ones use the queue's.
			local ctx
			local isBackbuffer = false			-- Offscreen rendering must use renderCtx (the window context) rather than
			-- Offscreen rendering uses the window context when there is one: the contexts share
			-- GL objects, but creating FBOs in the headless one crashes NVIDIA on the next
			-- window→headless switch, since they use different X displays.
			local offscreenCtx = renderCtx or queueCtx
			local firstColorView = #attachments > 0 and (attachments[1].texture --[[@as hood-gl.TextureView]]) or nil
			if firstColorView then
				isBackbuffer = firstColorView.id == nil
				ctx = isBackbuffer and firstColorView.context or offscreenCtx
			elseif depthStencilAttachment then
				local depthView = depthStencilAttachment.texture --[[@as hood-gl.TextureView]]
				isBackbuffer = depthView.id == nil
				ctx = isBackbuffer and depthView.context or offscreenCtx
			else
				ctx = offscreenCtx
			end

			ctx:makeCurrent()

			if not vaos[ctx] then
				vaos[ctx] = GLVAO.new()
			end
			vao = vaos[ctx]
			vao:bind()

			if isBackbuffer then
				gl.bindFramebuffer(gl.FRAMEBUFFER, 0)
			else
				local fbo = getOrCreateFBO(ctx, command.descriptor)
				gl.bindFramebuffer(gl.FRAMEBUFFER, fbo)
			end

			-- OpenGL counts framebuffer rows up from the bottom and Vulkan counts them down from
			-- the top. With the origin at the upper left, geometry is turned over inside the
			-- viewport and a texture comes out in the row order Vulkan leaves it in, so both
			-- backends agree.
			--
			-- The window is left alone: what it displays is its bottom row either way.
			gl.clipControl(isBackbuffer and LOWER_LEFT or UPPER_LEFT, ZERO_TO_ONE)

			-- Only a texture with an sRGB format encodes what is written. A window takes it as it is.
			if isBackbuffer then gl.disable(FRAMEBUFFER_SRGB) else gl.enable(FRAMEBUFFER_SRGB) end
			vertices.isBound = false

			for index, attachment in ipairs(attachments) do
				local described = (attachment.texture --[[@as hood-gl.TextureView]]).descriptor
				executeOp(attachment.op, index - 1, described ~= nil and described.format == "rgba8uint")
			end

			if depthStencilAttachment then
				executeDepthOp(depthStencilAttachment.op)
			end
		elseif command.type == "setPipeline" then
			-- todo: pipelines need to be fixed as they are created in the headless context atm
			pipeline = command.pipeline

			-- Resolved once here, since where an attribute reads from is a property of the
			-- pipeline rather than of the binding.
			vertices.attributes = core.VertexLayout.resolveLocations(pipeline.vertex.buffers or {})
			vertices.isBound = false

			local rawPipeline = pipelines[pipeline]
			if not rawPipeline then
				rawPipeline = pipeline:genForCurrentContext()
				pipelines[pipeline] = rawPipeline
			end
			rawPipeline:bind()

			if pipeline.depthStencil then
				gl.enable(gl.DEPTH_TEST)

				local compareFunc = pipeline.depthStencil.depthCompare
				local glCompareFunc = glConversions.compareFunction[compareFunc]
				gl.depthFunc(glCompareFunc)
				gl.depthMask(pipeline.depthStencil.depthWriteEnabled)
			else
				gl.disable(gl.DEPTH_TEST)
			end

			if pipeline.primitive then
				local cullMode = pipeline.primitive.cullMode
				if cullMode and cullMode ~= "none" then
					gl.enable(gl.CULL_FACE)
					gl.cullFace(glConversions.cullMode[pipeline.primitive.cullMode])
				else
					gl.disable(gl.CULL_FACE)
				end

			else
				gl.disable(gl.CULL_FACE)
			end
			-- Also without culling, as a shader may ask which side it is.
			gl.frontFace(glConversions.frontFace[pipeline.primitive and pipeline.primitive.frontFace or "counter-clockwise"])

			setTargets(pipeline.fragment.targets or {})
		elseif command.type == "setViewport" then
			gl.viewport(command.x, command.y, command.width, command.height)
		elseif command.type == "endRendering" then
			if not inRenderPass then
				error("hood: endRendering was called with no open render pass")
			end
			inRenderPass = false

			gl.bindFramebuffer(gl.FRAMEBUFFER, 0)
		elseif command.type == "setVertexBuffer" then
			vertices.buffers[command.slot], vertices.offsets[command.slot] = command.buffer, command.offset
			vertices.isBound = false
		elseif command.type == "setIndexBuffer" then
			vao:setIndexBuffer(command.buffer)
			indexType = glConversions.indexFormat[command.format]
			indexSize = command.format == "u16" and 2 or 4
			indexOffset = command.offset
		elseif command.type == "writeBuffer" then
			command.buffer:setSlice(command.size, command.data, command.offset)
		elseif command.type == "copyBuffer" then
			extra.glCopyNamedBufferSubData(command.source.id, command.destination.id, command.sourceOffset,
				command.destinationOffset, command.size)
		elseif command.type == "writeTexture" then
			command.texture:writeData(command.descriptor, command.data)
		elseif command.type == "copyTextureToBuffer" then
			local texture = command.source.texture --[[@as hood-gl.Texture]]
			local buffer = command.destination.buffer --[[@as hood-gl.Buffer]]
			local mipLevel = command.source.mipLevel or 0
			local origin = command.source.origin or {}
			local copySize = command.copySize
			local destination = command.destination

			local format = assert(glConversions.textureFormat[texture.descriptor.format],
				"Unsupported texture format for copyTextureToBuffer")
			local dataType = assert(glConversions.textureType[texture.descriptor.format],
				"Unsupported texture format for copyTextureToBuffer")

			gl.pixelStorei(gl.PACK_ALIGNMENT, 1)
			local _, rowTexels = layout.rows(texture.descriptor.format, copySize.width, destination.bytesPerRow)
			gl.pixelStorei(gl.PACK_ROW_LENGTH, rowTexels)
			gl.pixelStorei(gl.PACK_IMAGE_HEIGHT, destination.rowsPerImage or 0)

			gl.bindBuffer(gl.PIXEL_PACK_BUFFER, buffer.id)
			gl.getTextureSubImage(texture.id, mipLevel, origin.x or 0, origin.y or 0, origin.z or 0,
				copySize.width, copySize.height, copySize.depthOrArrayLayers or 1,
				format, dataType, buffer.descriptor.size, ffi.cast("void*", destination.offset or 0))
			gl.bindBuffer(gl.PIXEL_PACK_BUFFER, 0)

			gl.pixelStorei(gl.PACK_ALIGNMENT, 4)
			gl.pixelStorei(gl.PACK_ROW_LENGTH, 0)
			gl.pixelStorei(gl.PACK_IMAGE_HEIGHT, 0)
		elseif command.type == "setBindGroup" then
			for _, entry in ipairs(command.bindGroup.entries) do
				if entry.type == "buffer" or entry.type == "uniform-buffer" or entry.type == "storage-buffer" then
					local buffer = entry.buffer --[[@as hood-gl.Buffer]]
					if entry.type == "uniform-buffer" or entry.type == "buffer" and buffer.isUniform then
						gl.bindBufferBase(gl.UNIFORM_BUFFER, entry.binding, buffer.id)
					elseif entry.type == "storage-buffer" or buffer.isStorage then
						gl.bindBufferBase(gl.SHADER_STORAGE_BUFFER, entry.binding, buffer.id)
					else
						error("Only uniform or storage buffers are supported in bind groups for now")
					end
				elseif entry.type == "texture" then
					local texture = entry.texture --[[@as hood-gl.TextureView]]
					gl.bindTextureUnit(entry.binding, texture:sampled())
				elseif entry.type == "sampler" then
					local sampler = entry.sampler --[[@as hood-gl.Sampler]]
					-- A texture and its sampler are one here. A shader of lusl says which are read together.
					local units = command.bindGroup.textures and command.bindGroup.textures[entry.binding]
					if units then
						for _, unit in ipairs(units) do gl.bindSampler(unit, sampler.id) end
					else
						gl.bindSampler(entry.binding, sampler.id)
					end
				elseif entry.type == "storageTexture" then
					local texture = entry.texture --[[@as hood-gl.TextureView]]

					gl.bindImageTexture(entry.binding, texture.id, 0, entry.layer and 0 or 1,
						entry.layer or 0, glConversions.storageAccess[entry.access], texture.format)
				end
			end
		elseif command.type == "drawIndexed" then
			bindVertices(vertices, vao, pipeline)
			-- firstIndex is scaled: indices address bytes into the element buffer.
			local indices = ffi.cast("const void*", indexOffset + command.firstIndex * indexSize)
			extra.glDrawElementsInstancedBaseVertexBaseInstance(gl.TRIANGLES, command.indexCount, indexType,
				indices, command.instanceCount or 1, command.baseVertex, command.firstInstance)
		elseif command.type == "drawIndexedIndirect" then
			-- glDrawElementsIndirect issues exactly one draw and ignores the count, so the multi
			-- form is what issues them all. Each command carries its own firstIndex and vertex.
			bindVertices(vertices, vao, pipeline)
			if indexOffset ~= 0 then
				error("hood: OpenGL draws from a buffer only with indices that start at 0 of theirs")
			end
			gl.bindBuffer(gl.DRAW_INDIRECT_BUFFER, command.buffer.id)
			gl.multiDrawElementsIndirect(gl.TRIANGLES, indexType, ffi.cast("const void*", command.offset),
				command.drawCount, command.stride)
			gl.bindBuffer(gl.DRAW_INDIRECT_BUFFER, 0)
		elseif command.type == "draw" then
			bindVertices(vertices, vao, pipeline)
			extra.glDrawArraysInstancedBaseInstance(gl.TRIANGLES, command.firstVertex, command.vertexCount,
				command.instanceCount or 1, command.firstInstance)
		elseif command.type == "beginComputePass" then
			gl.bindVertexArray(0)
		elseif command.type == "endComputePass" then
			-- nothing
		elseif command.type == "setComputePipeline" then
			computePipeline = command.pipeline

			local rawComputePipeline = computePipelines[computePipeline]
			if not rawComputePipeline then
				rawComputePipeline = computePipeline:genForCurrentContext()
				computePipelines[computePipeline] = rawComputePipeline
			end
			rawComputePipeline:bind()
		elseif command.type == "dispatchWorkgroups" then
			gl.dispatchCompute(command.x, command.y, command.z)
			gl.memoryBarrier(gl.ALL_BARRIER_BITS)
			gl.finish()
		else
			print("Unknown command type: " .. tostring(command.type))
		end
	end
end

return GLCommandBuffer
