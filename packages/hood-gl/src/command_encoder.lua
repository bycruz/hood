local ffi = require("ffi")

local GLReplay = require("hood-gl.replay")
local layout = require("hood-core.layout")

local ops = GLReplay.ops

-- What the data of an encoder's writes is kept in until the submit. It starts here, doubles, and is let go
-- of after so many recordings without a write.
local UPLOAD_MIN_SIZE = 4 * 1024
local UPLOAD_KEPT = 60

--- Records commands into one flat list, which is what the queue runs at the submit: an operation, then what it
--- takes. A frame of the same commands writes over the list of an earlier one and allocates nothing.
---
--- It is the command buffer too, once `finish` was called. The submit gives it back to be recorded into again.
---@class hood-gl.Encoder
---@field stream any[] # Operations, each followed by its operands
---@field length number # How much of it is this recording's
---@field isFinished boolean
---@field upload ffi.cdata*? # What was written, a copy: the app may write over its own before the submit
---@field uploadSize number
---@field uploadUsed number
---@field idle number # Recordings in a row without a write
local GLCommandEncoder = {}
GLCommandEncoder.__index = GLCommandEncoder

---@type hood-gl.Encoder[] # The ones which were submitted
local free = {}

function GLCommandEncoder.new()
	local count = #free
	local encoder = free[count]
	if encoder then
		free[count] = nil
		return encoder
	end
	return setmetatable({ stream = {}, length = 0, isFinished = false, uploadSize = 0, uploadUsed = 0, idle = 0 },
		GLCommandEncoder)
end

--- What the free ones keep for the next frame, let go.
function GLCommandEncoder.releaseFree()
	for index = #free, 1, -1 do free[index] = nil end
end

--- The passes are read when they are recorded, so that an app may use one table for all of its passes.
---@param descriptor hood.RenderPassDescriptor
---@param self hood-gl.Encoder
function GLCommandEncoder:beginRendering(descriptor)
	local stream, at = self.stream, self.length
	local colors, depth = descriptor.colorAttachments, descriptor.depthStencilAttachment
	local count = colors and #colors or 0
	stream[at + 1] = ops.beginRendering
	stream[at + 2] = count
	stream[at + 3] = depth ~= nil
	at = at + 3
	for index = 1, count do
		local attachment = colors[index]
		local op = attachment.op
		local isClear, color = op.type == "clear", op.color
		stream[at + 1] = attachment.texture
		stream[at + 2] = isClear
		stream[at + 3] = isClear and color.r or 0
		stream[at + 4] = isClear and color.g or 0
		stream[at + 5] = isClear and color.b or 0
		stream[at + 6] = isClear and color.a or 0
		at = at + 6
	end
	if depth then
		local op = depth.op
		stream[at + 1] = depth.texture
		stream[at + 2] = op.type == "clear"
		stream[at + 3] = op.depth or 0
		at = at + 3
	end
	self.length = at
end

---@param self hood-gl.Encoder
function GLCommandEncoder:endRendering()
	local at = self.length + 1
	self.stream[at] = ops.endRendering
	self.length = at
end

---@param x number
---@param y number
---@param width number
---@param height number
---@param self hood-gl.Encoder
function GLCommandEncoder:setViewport(x, y, width, height)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.setViewport
	stream[at + 2] = x
	stream[at + 3] = y
	stream[at + 4] = width
	stream[at + 5] = height
	self.length = at + 5
end

---@param slot number
---@param buffer hood-gl.Buffer
---@param offset number?
---@param self hood-gl.Encoder
function GLCommandEncoder:setVertexBuffer(slot, buffer, offset)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.setVertexBuffer
	stream[at + 2] = slot
	stream[at + 3] = buffer
	stream[at + 4] = offset or 0
	self.length = at + 4
end

---@param buffer hood-gl.Buffer
---@param format hood.IndexFormat
---@param offset number?
---@param self hood-gl.Encoder
function GLCommandEncoder:setIndexBuffer(buffer, format, offset)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.setIndexBuffer
	stream[at + 2] = buffer
	stream[at + 3] = format == "u16" and 2 or 4
	stream[at + 4] = offset or 0
	self.length = at + 4
end

---@param _index number # Every group of OpenGL's is the same one
---@param bindGroup hood-gl.BindGroup
---@param self hood-gl.Encoder
function GLCommandEncoder:setBindGroup(_index, bindGroup)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.setBindGroup
	stream[at + 2] = bindGroup
	self.length = at + 2
end

---@param pipeline hood-gl.Pipeline
---@param self hood-gl.Encoder
function GLCommandEncoder:setPipeline(pipeline)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.setPipeline
	stream[at + 2] = pipeline
	self.length = at + 2
end

---@param vertexCount number
---@param instanceCount number?
---@param firstVertex number?
---@param firstInstance number?
---@param self hood-gl.Encoder
function GLCommandEncoder:draw(vertexCount, instanceCount, firstVertex, firstInstance)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.draw
	stream[at + 2] = vertexCount
	stream[at + 3] = instanceCount or 1
	stream[at + 4] = firstVertex or 0
	stream[at + 5] = firstInstance or 0
	self.length = at + 5
end

---@param indexCount number
---@param instanceCount number?
---@param firstIndex number?
---@param baseVertex number?
---@param firstInstance number?
---@param self hood-gl.Encoder
function GLCommandEncoder:drawIndexed(indexCount, instanceCount, firstIndex, baseVertex, firstInstance)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.drawIndexed
	stream[at + 2] = indexCount
	stream[at + 3] = instanceCount or 1
	stream[at + 4] = firstIndex or 0
	stream[at + 5] = baseVertex or 0
	stream[at + 6] = firstInstance or 0
	self.length = at + 6
end

--- Issue `drawCount` indexed draws from `buffer`, one command every `stride` bytes: the same
--- five-uint32 layout Vulkan reads.
---@param buffer hood-gl.Buffer
---@param offset number?
---@param drawCount number
---@param stride number
---@param self hood-gl.Encoder
function GLCommandEncoder:drawIndexedIndirect(buffer, offset, drawCount, stride)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.drawIndexedIndirect
	stream[at + 2] = buffer
	stream[at + 3] = offset or 0
	stream[at + 4] = drawCount
	stream[at + 5] = stride
	self.length = at + 5
end

--- Keeps what the data is now.
---@private
---@param data ffi.cdata*
---@param size number
---@return number offset # In `upload`
---@param self hood-gl.Encoder
function GLCommandEncoder:_keep(data, size)
	local from = self.uploadUsed
	local used = from + size
	if used > self.uploadSize then
		-- A picture is kept in as much as it needs. Only many writes are worth room for more.
		local capacity = math.max(UPLOAD_MIN_SIZE, used, from > 0 and self.uploadSize * 2 or 0)
		local upload = ffi.new("uint8_t[?]", capacity)
		if from > 0 then ffi.copy(upload, self.upload, from) end
		self.upload, self.uploadSize = upload, capacity
	end
	ffi.copy(self.upload + from, data, size)
	self.uploadUsed = used
	return from
end

---@param buffer hood-gl.Buffer
---@param size number
---@param data ffi.cdata*
---@param offset number?
---@param dataSize number?
---@param self hood-gl.Encoder
function GLCommandEncoder:writeBuffer(buffer, size, data, offset, dataSize)
	offset = offset or 0
	buffer:assertWriteFits(size, offset, data, dataSize)
	if size == 0 then return end

	local from = self:_keep(data, size)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.writeBuffer
	stream[at + 2] = buffer
	stream[at + 3] = offset
	stream[at + 4] = size
	stream[at + 5] = from
	self.length = at + 5
end

---@param texture hood-gl.Texture
---@param descriptor hood.TextureWriteDescriptor
---@param data ffi.cdata*
---@param self hood-gl.Encoder
function GLCommandEncoder:writeTexture(texture, descriptor, data)
	local width, height, depth = descriptor.width, descriptor.height, descriptor.depth or 1
	local stride, _, texel = layout.rows(texture.descriptor.format, width, descriptor.bytesPerRow, descriptor.rowLength)
	local rowsPerImage = descriptor.rowsPerImage or height
	local rows = rowsPerImage * (depth - 1) + height
	local from = self:_keep(ffi.cast("const uint8_t *", data) + (descriptor.offset or 0),
		stride * (rows - 1) + width * texel)

	local stream, at = self.stream, self.length
	stream[at + 1] = ops.writeTexture
	stream[at + 2] = texture
	stream[at + 3] = width
	stream[at + 4] = height
	stream[at + 5] = depth
	stream[at + 6] = stride
	stream[at + 7] = rowsPerImage
	stream[at + 8] = descriptor.mip or 0
	stream[at + 9] = descriptor.layer or 0
	stream[at + 10] = descriptor.y or 0
	stream[at + 11] = from
	self.length = at + 11
end

---@param source hood-gl.Buffer
---@param destination hood-gl.Buffer
---@param size number
---@param sourceOffset number?
---@param destinationOffset number?
---@param self hood-gl.Encoder
function GLCommandEncoder:copyBuffer(source, destination, size, sourceOffset, destinationOffset)
	source:assertWriteFits(size, sourceOffset)
	destination:assertWriteFits(size, destinationOffset)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.copyBuffer
	stream[at + 2] = source
	stream[at + 3] = destination
	stream[at + 4] = size
	stream[at + 5] = sourceOffset or 0
	stream[at + 6] = destinationOffset or 0
	self.length = at + 6
end

---@param source hood.ImageCopyTexture
---@param destination hood.ImageCopyBuffer
---@param copySize hood.Extent3D
---@param self hood-gl.Encoder
function GLCommandEncoder:copyTextureToBuffer(source, destination, copySize)
	local texture = source.texture --[[@as hood-gl.Texture]]
	local origin = source.origin
	local _, rowTexels = layout.rows(texture.descriptor.format, copySize.width, destination.bytesPerRow)

	local stream, at = self.stream, self.length
	stream[at + 1] = ops.copyTextureToBuffer
	stream[at + 2] = texture
	stream[at + 3] = destination.buffer
	stream[at + 4] = source.mipLevel or 0
	stream[at + 5] = origin and origin.x or 0
	stream[at + 6] = origin and origin.y or 0
	stream[at + 7] = origin and origin.z or 0
	stream[at + 8] = copySize.width
	stream[at + 9] = copySize.height
	stream[at + 10] = copySize.depthOrArrayLayers or 1
	stream[at + 11] = destination.offset or 0
	stream[at + 12] = rowTexels
	stream[at + 13] = destination.rowsPerImage or 0
	self.length = at + 13
end

--[[
	Compute Functions
]]

---@param _descriptor hood.ComputePassDescriptor
---@param self hood-gl.Encoder
function GLCommandEncoder:beginComputePass(_descriptor) end

---@param self hood-gl.Encoder
function GLCommandEncoder:endComputePass() end

---@param x number
---@param y number
---@param z number
---@param self hood-gl.Encoder
function GLCommandEncoder:dispatchWorkgroups(x, y, z)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.dispatchWorkgroups
	stream[at + 2] = x
	stream[at + 3] = y
	stream[at + 4] = z
	self.length = at + 4
end

---@param pipeline hood-gl.ComputePipeline
---@param self hood-gl.Encoder
function GLCommandEncoder:setComputePipeline(pipeline)
	local stream, at = self.stream, self.length
	stream[at + 1] = ops.setComputePipeline
	stream[at + 2] = pipeline
	self.length = at + 2
end

---@return hood.CommandBuffer
---@param self hood-gl.Encoder
function GLCommandEncoder:finish()
	self.isFinished = true
	return self
end

--- Runs the commands, and gives the encoder back to be recorded into again.
---@param queueCtx hood-gl.Context # The headless context (resource ops, compute)
---@param renderCtx hood-gl.Context? # The window context for rendering; nil in headless-only setups
---@param self hood-gl.Encoder
function GLCommandEncoder:execute(queueCtx, renderCtx)
	if not self.isFinished then error("hood: a command buffer can only be submitted once, after finish()") end
	self.isFinished = false
	GLReplay.run(self.stream, self.length, self.upload, queueCtx, renderCtx)
	self.length = 0

	self.idle = self.uploadUsed > 0 and 0 or self.idle + 1
	self.uploadUsed = 0
	if self.idle > UPLOAD_KEPT then self.upload, self.uploadSize = nil, 0 end
	free[#free + 1] = self
end

return GLCommandEncoder
