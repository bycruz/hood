local ffi = require("ffi")

local GLCommandBuffer = require("hood-gl.command_buffer")
local layout = require("hood-core.layout")

--- What the data is when it is recorded. The commands run at the submit, and the app may have written over it.
---@param data ffi.cdata*
---@param size number
---@return ffi.cdata*
local function snapshot(data, size)
	local copy = ffi.new("uint8_t[?]", size)
	ffi.copy(copy, data, size)
	return copy
end

---@alias hood-gl.Command
---| { type: "beginRendering", descriptor: hood.RenderPassDescriptor }
---| { type: "endRendering" }
---| { type: "setViewport", x: number, y: number, width: number, height: number }
---| { type: "setVertexBuffer", slot: number, buffer: hood-gl.Buffer, offset: number }
---| { type: "setIndexBuffer", buffer: hood-gl.Buffer, offset: number, format: hood.IndexFormat }
---| { type: "setBindGroup", index: number, bindGroup: hood.BindGroup }
---| { type: "setPipeline", pipeline: hood-gl.Pipeline }
---| { type: "draw", vertexCount: number, instanceCount: number, firstVertex: number, firstInstance: number }
---| { type: "drawIndexed", indexCount: number, instanceCount: number, firstIndex: number, baseVertex: number, firstInstance: number }
---| { type: "drawIndexedIndirect", buffer: hood-gl.Buffer, offset: number, drawCount: number, stride: number }
---| { type: "writeBuffer", buffer: hood-gl.Buffer, size: number, data: ffi.cdata*, offset: number }
---| { type: "copyBuffer", source: hood-gl.Buffer, destination: hood-gl.Buffer, size: number, sourceOffset: number, destinationOffset: number }
---| { type: "writeTexture", texture: hood-gl.Texture, descriptor: hood.TextureWriteDescriptor, data: ffi.cdata* }
---| { type: "copyTextureToBuffer", source: hood.ImageCopyTexture, destination: hood.ImageCopyBuffer, copySize: hood.Extent3D }
---| { type: "beginComputePass", descriptor: hood.ComputePassDescriptor }
---| { type: "endComputePass" }
---| { type: "dispatchWorkgroups", x: number, y: number, z: number }
---| { type: "setComputePipeline", pipeline: hood-gl.ComputePipeline }
---@class hood-gl.Encoder
---@field commands hood-gl.Command[]
local GLCommandEncoder = {}
GLCommandEncoder.__index = GLCommandEncoder

function GLCommandEncoder.new()
	return setmetatable({ commands = {} }, GLCommandEncoder)
end

---@param self hood-gl.Encoder
function GLCommandEncoder:beginRendering(descriptor)
	self.commands[#self.commands + 1] = { type = "beginRendering", descriptor = descriptor }
end

function GLCommandEncoder:endRendering()
	self.commands[#self.commands + 1] = { type = "endRendering" }
end

---@param x number
---@param y number
---@param width number
---@param height number
---@param self hood-gl.Encoder
function GLCommandEncoder:setViewport(x, y, width, height)
	self.commands[#self.commands + 1] = { type = "setViewport", x = x, y = y, width = width, height = height }
end

---@param slot number
---@param buffer hood-gl.Buffer
---@param offset number?
function GLCommandEncoder:setVertexBuffer(slot, buffer, offset)
	self.commands[#self.commands + 1] = { type = "setVertexBuffer", slot = slot, buffer = buffer, offset = offset or 0 }
end

---@param buffer hood-gl.Buffer
---@param format hood.IndexFormat
---@param offset number?
---@param self hood-gl.Encoder
function GLCommandEncoder:setIndexBuffer(buffer, format, offset)
	self.commands[#self.commands + 1] = { type = "setIndexBuffer", buffer = buffer, format = format, offset = offset or 0 }
end

---@param index number
---@param bindGroup hood.BindGroup
function GLCommandEncoder:setBindGroup(index, bindGroup)
	self.commands[#self.commands + 1] = { type = "setBindGroup", index = index, bindGroup = bindGroup }
end

---@param pipeline hood-gl.Pipeline
function GLCommandEncoder:setPipeline(pipeline)
	self.commands[#self.commands + 1] = { type = "setPipeline", pipeline = pipeline }
end

---@param vertexCount number
---@param instanceCount number
---@param firstVertex number?
---@param firstInstance number?
---@param self hood-gl.Encoder
function GLCommandEncoder:draw(vertexCount, instanceCount, firstVertex, firstInstance)
	self.commands[#self.commands + 1] = {
		type = "draw",
		vertexCount = vertexCount,
		instanceCount = instanceCount,
		firstVertex = firstVertex or 0,
		firstInstance = firstInstance or 0,
	}
end

---@param indexCount number
---@param instanceCount number
---@param firstIndex number?
---@param baseVertex number?
---@param firstInstance number?
---@param self hood-gl.Encoder
function GLCommandEncoder:drawIndexed(indexCount, instanceCount, firstIndex, baseVertex, firstInstance)
	self.commands[#self.commands + 1] = {
		type = "drawIndexed",
		indexCount = indexCount,
		instanceCount = instanceCount,
		firstIndex = firstIndex or 0,
		baseVertex = baseVertex or 0,
		firstInstance = firstInstance or 0,
	}
end

--- Issue `drawCount` indexed draws from `buffer`, one command every `stride` bytes: the same
--- five-uint32 layout Vulkan reads.
---@param buffer hood-gl.Buffer
---@param offset number
---@param drawCount number
---@param stride number
---@param self hood-gl.Encoder
function GLCommandEncoder:drawIndexedIndirect(buffer, offset, drawCount, stride)
	self.commands[#self.commands + 1] = {
		type = "drawIndexedIndirect",
		buffer = buffer,
		offset = offset or 0,
		drawCount = drawCount,
		stride = stride,
	}
end

---@param buffer hood-gl.Buffer
---@param size number
---@param data ffi.cdata*
---@param offset number?
---@param self hood-gl.Encoder
function GLCommandEncoder:writeBuffer(buffer, size, data, offset)
	offset = offset or 0
	buffer:assertWriteFits(size, offset, data)

	self.commands[#self.commands + 1] = {
		type = "writeBuffer",
		buffer = buffer,
		size = size,
		data = snapshot(data, size),
		offset = offset,
	}
end

---@param texture hood-gl.Texture
---@param descriptor hood.TextureWriteDescriptor
---@param data ffi.cdata*
---@param self hood-gl.Encoder
function GLCommandEncoder:writeTexture(texture, descriptor, data)
	-- The descriptor too: an app writes many textures with one table.
	local copy = {}
	for name, value in pairs(descriptor) do copy[name] = value end
	local stride, _, texel = layout.rows(texture.descriptor.format, copy.width, copy.bytesPerRow, copy.rowLength)
	local rows = (copy.rowsPerImage or copy.height) * ((copy.depth or 1) - 1) + copy.height
	local from = ffi.cast("const uint8_t *", data) + (copy.offset or 0)
	copy.offset = 0

	self.commands[#self.commands + 1] = {
		type = "writeTexture",
		texture = texture,
		descriptor = copy,
		data = snapshot(from, stride * (rows - 1) + copy.width * texel),
	}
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
	self.commands[#self.commands + 1] = {
		type = "copyBuffer",
		source = source,
		destination = destination,
		size = size,
		sourceOffset = sourceOffset or 0,
		destinationOffset = destinationOffset or 0,
	}
end

---@param source hood.ImageCopyTexture
---@param destination hood.ImageCopyBuffer
---@param copySize hood.Extent3D
---@param self hood-gl.Encoder
function GLCommandEncoder:copyTextureToBuffer(source, destination, copySize)
	self.commands[#self.commands + 1] = {
		type = "copyTextureToBuffer",
		source = source,
		destination = destination,
		copySize = copySize,
	}
end

--[[
	Compute Functions
]]

---@param descriptor hood.ComputePassDescriptor
---@param self hood-gl.Encoder
function GLCommandEncoder:beginComputePass(descriptor)
	self.commands[#self.commands + 1] = { type = "beginComputePass", descriptor = descriptor }
end

function GLCommandEncoder:endComputePass()
	self.commands[#self.commands + 1] = { type = "endComputePass" }
end

---@param x number
---@param y number
---@param z number
function GLCommandEncoder:dispatchWorkgroups(x, y, z)
	self.commands[#self.commands + 1] = { type = "dispatchWorkgroups", x = x, y = y, z = z }
end

---@param pipeline hood-gl.ComputePipeline
---@param self hood-gl.Encoder
function GLCommandEncoder:setComputePipeline(pipeline)
	self.commands[#self.commands + 1] = { type = "setComputePipeline", pipeline = pipeline }
end

function GLCommandEncoder:finish()
	return GLCommandBuffer.new(self.commands)
end

return GLCommandEncoder
