local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants
local ffi = require("ffi")

--- The GL type each attribute type is read as. The integer and half float types
--- let a vertex be packed; `normalized` on the attribute is what asks the
--- hardware to scale them into floats for the shader.
local glAttributeType = {
	f32 = gl.FLOAT,
	i32 = gl.INT,
	u32 = gl.UNSIGNED_INT,
	f16 = gl.HALF_FLOAT,
	i16 = gl.SHORT,
	u16 = gl.UNSIGNED_SHORT,
	i8 = gl.BYTE,
	u8 = gl.UNSIGNED_BYTE,
}

--- How vertices are read, for every pipeline that reads them the same way. Only the buffers change after it was
--- made.
---@class hood-gl.VAO
---@field id number
---@field count number # Of vertex buffers
---@field strides number[] # By slot, from 0
---@field buffers table<number, hood-gl.Buffer?> # What each slot reads from
---@field offsets table<number, number>
---@field indices hood-gl.Buffer?
local GLVAO = {}
GLVAO.__index = GLVAO

---@param layouts hood-gl.VertexBuffers
function GLVAO.new(layouts)
	local handle = ffi.new("GLuint[1]")
	gl.createVertexArrays(1, handle)
	local id = handle[0]

	for _, attribute in ipairs(layouts.attributes) do
		local glType = glAttributeType[attribute.type]
		if not glType then error("Unsupported attribute type: " .. tostring(attribute.type)) end
		gl.enableVertexArrayAttrib(id, attribute.location)
		gl.vertexArrayAttribFormat(id, attribute.location, attribute.size, glType, attribute.normalized and 1 or 0,
			attribute.offset)
		gl.vertexArrayAttribBinding(id, attribute.location, attribute.slot)
	end
	-- Divisor 0 advances a buffer once per vertex, 1 once per instance.
	for slot = 0, layouts.count - 1 do gl.vertexArrayBindingDivisor(id, slot, layouts.divisors[slot]) end

	return setmetatable({ id = id, count = layouts.count, strides = layouts.strides, buffers = {}, offsets = {} }, GLVAO)
end

---@param self hood-gl.VAO
function GLVAO:bind()
	gl.bindVertexArray(self.id)
end

---@param slot number
---@param buffer hood-gl.Buffer
---@param offset number # In bytes
---@param self hood-gl.VAO
function GLVAO:setVertexBuffer(slot, buffer, offset)
	if self.buffers[slot] == buffer and self.offsets[slot] == offset then return end
	self.buffers[slot], self.offsets[slot] = buffer, offset
	gl.vertexArrayVertexBuffer(self.id, slot, buffer.id, offset, self.strides[slot])
end

---@param buffer hood-gl.Buffer
---@param self hood-gl.VAO
function GLVAO:setIndexBuffer(buffer)
	if self.indices == buffer then return end
	self.indices = buffer
	gl.vertexArrayElementBuffer(self.id, buffer.id)
end

--- Lets go of the buffers that were destroyed. The driver keeps their memory for as long as a vertex array has
--- them.
---@param self hood-gl.VAO
function GLVAO:releaseDestroyed()
	for slot = 0, self.count - 1 do
		local buffer = self.buffers[slot]
		if buffer and buffer.destroyed then
			self.buffers[slot] = nil
			gl.vertexArrayVertexBuffer(self.id, slot, 0, 0, self.strides[slot])
		end
	end
	if self.indices and self.indices.destroyed then
		self.indices = nil
		gl.vertexArrayElementBuffer(self.id, 0)
	end
end

return GLVAO
