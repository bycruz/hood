local ffi = require("ffi")
local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

local layout = require("hood-core.layout")
local memory = require("hood-vk.memory")

--- Free a buffer and the memory behind it: what a destruction defers, rather than a closure.
---@param device hood-vk.Device
---@param handle vk.ffi.Buffer
---@param deviceMemory hood-vk.Memory
local function freeBuffer(device, handle, deviceMemory)
	device.handle:destroyBuffer(handle)
	memory.free(device, deviceMemory)
end

---@class hood-vk.Buffer: hood.Buffer
---@field handle vk.ffi.Buffer
---@field memory hood-vk.Memory
---@field device hood-vk.Device
---@field descriptor hood.BufferDescriptor
---@field mappedBase ffi.cdata*? # Present exactly when the memory is permanently mapped
---@field staging { offset: number }? # Bump cursor into this buffer when it serves as upload staging
---@field stagingResources hood-vk.Buffer[]?
local VKBuffer = {}
VKBuffer.__index = VKBuffer

---@type table<hood.BufferUsage, number>
local usageFlags = {
	VERTEX = vk.BufferUsageFlagBits.VERTEX_BUFFER,
	INDEX = vk.BufferUsageFlagBits.INDEX_BUFFER,
	UNIFORM = vk.BufferUsageFlagBits.UNIFORM_BUFFER,
	COPY_DST = vk.BufferUsageFlagBits.TRANSFER_DST,
	COPY_SRC = vk.BufferUsageFlagBits.TRANSFER_SRC,
	STORAGE = vk.BufferUsageFlagBits.STORAGE_BUFFER,
	INDIRECT = vk.BufferUsageFlagBits.INDIRECT_BUFFER,
	MAP_READ = vk.BufferUsageFlagBits.TRANSFER_DST,
}

--- Usages that need the CPU to reach this memory: a readback has to be mapped at some point.
---@type table<hood.BufferUsage, boolean>
local hostVisibleUsages = {
	MAP_READ = true,
}

---@param device hood-vk.Device
---@param descriptor hood.BufferDescriptor
---@return hood-vk.Buffer
function VKBuffer.new(device, descriptor)
	local wantsMapped = descriptor.mapped == true
	local vkUsage = 0
	local hostVisible = wantsMapped

	for _, usage in ipairs(descriptor.usages) do
		local flag = usageFlags[usage]

		if not flag then
			error("Invalid buffer usage: " .. tostring(usage))
		end

		vkUsage = tonumber(bit.bor(vkUsage, flag)) or vkUsage
		hostVisible = hostVisible or hostVisibleUsages[usage] == true
	end

	if vkUsage == 0 then
		error("No valid buffer usage specified")
	end

	local handle = device.handle:createBuffer({ size = descriptor.size, usage = vkUsage })
	local requirements = device.handle:getBufferMemoryRequirements(handle)

	local requiredFlags = hostVisible
		and (tonumber(memory.HOST_VISIBLE_FLAGS) or 0)
		or (tonumber(vk.MemoryPropertyFlagBits.DEVICE_LOCAL) or 0)

	-- Worth asking for even when not required: a GPU reading host-visible memory out of device
	-- memory rather than over the bus is what makes uploads fast.
	local preferredFlags = hostVisible and (tonumber(vk.MemoryPropertyFlagBits.DEVICE_LOCAL) or 0) or 0

	local deviceMemory = memory.allocate(device, requirements, requiredFlags, preferredFlags, "buffer")
	device.handle:bindBufferMemory(handle, deviceMemory.memory, deviceMemory.offset)

	local buffer = setmetatable({
		device = device,
		handle = handle,
		memory = deviceMemory,
		descriptor = descriptor,
		isMapped = wantsMapped,
		mappedBase = nil,
	}, VKBuffer)

	-- Coherent memory needs no flush, and remapping per write would cost more than the write.
	if wantsMapped then
		buffer.mappedBase = buffer:_map(0, descriptor.size)
	end

	return buffer
end

--- Where the CPU finds the memory. A block that is shared is mapped already, for as long as there is one.
---@private
---@param offset number
---@param size number
---@return ffi.cdata*
---@param self hood-vk.Buffer
function VKBuffer:_map(offset, size)
	local piece = self.memory
	if piece.block then return piece.block.mapped + piece.offset + offset end
	return ffi.cast("uint8_t*", self.device.handle:mapMemory(piece.memory, offset, size))
end

--- Pointer to `offset` bytes into a mapped buffer, for direct CPU writes.
---@param offset number?
---@return ffi.cdata*
---@param self hood-vk.Buffer
function VKBuffer:mappedPointer(offset)
	if not self.mappedBase then
		error("hood: buffer is not mapped; create it with { mapped = true }")
	end

	-- The base pointer itself for a write at the start: pointer arithmetic makes a new cdata,
	-- and a frame's writes are at the start of the buffer they fill.
	if offset == nil or offset == 0 then
		return self.mappedBase
	end

	return self.mappedBase + offset
end

function VKBuffer:destroy()
	if self.destroyed then return end
	self.destroyed = true

	-- Unmapping is the host's, and is safe while the gpu still reads the memory; the buffer and
	-- the memory behind it wait for the last submission that named it.
	if self.mappedBase then
		self.mappedBase = nil
		if not self.memory.block then self.device.handle:unmapMemory(self.memory.memory) end
	end

	local device, handle, memory = self.device, self.handle, self.memory

	self.device.queue:defer(freeBuffer, device, handle, memory)
end

---@param size number bytes to write
---@param offset number? byte offset into the buffer, defaults to 0
---@param data ffi.cdata*? source data, checked when its size is knowable
---@param dataSize number? the source's byte size, when the caller knows it
---@param self hood-vk.Buffer
function VKBuffer:assertWriteFits(size, offset, data, dataSize)
	layout.assertWriteFits(self, size, offset, data, dataSize)
end

function VKBuffer:mapAsync()
	-- Coherent memory needs no flush; the caller must still wait for the GPU to finish.
end

--- Range of the buffer visible to the CPU. A mapped buffer offsets its existing pointer
--- rather than asking the driver for a second mapping.
---@param offset number?
---@param size number? only meaningful for an unmapped buffer
---@return ffi.cdata*
---@param self hood-vk.Buffer
function VKBuffer:getMappedRange(offset, size)
	if self.mappedBase then
		return self.mappedBase + (offset or 0)
	end

	return self:_map(offset or 0, size or self.descriptor.size)
end

function VKBuffer:unmap()
	if self.mappedBase or self.memory.block then
		return
	end

	self.device.handle:unmapMemory(self.memory.memory)
end

---@param self hood-vk.Buffer
function VKBuffer:__tostring()
	return "VKBuffer(" .. tostring(self.handle) .. ")"
end

return VKBuffer
