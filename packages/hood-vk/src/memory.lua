local ffi = require("ffi")
local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

local M = {}

--- Every memory type index satisfying `requiredFlags`, those also satisfying `preferredFlags`
--- first.
---
--- Host-visible memory that is also device-local is a small window rather than the whole card,
--- and can be full of what every other program is holding. The types after the preferred ones
--- are the same memory without it, so an allocation falls back to system memory.
---@param device hood-vk.Device
---@param typeBits number? from VkMemoryRequirements.memoryTypeBits
---@param requiredFlags number
---@param preferredFlags number?
---@return number[] indices
function M.findTypes(device, typeBits, requiredFlags, preferredFlags)
	preferredFlags = preferredFlags or 0
	typeBits = typeBits and tonumber(typeBits) or 0

	-- They do not change, and every buffer asks.
	local memProps = device._memoryProperties or vk.getPhysicalDeviceMemoryProperties(device.pd)
	device._memoryProperties = memProps
	local count = tonumber(memProps.memoryTypeCount)
	local preferred, rest = {}, {}

	for i = 0, count - 1 do
		if typeBits == 0 or bit.band(typeBits, bit.lshift(1, i)) ~= 0 then
			local flags = tonumber(memProps.memoryTypes[i].propertyFlags)

			if bit.band(flags, requiredFlags) == requiredFlags then
				if bit.band(flags, preferredFlags) == preferredFlags then
					preferred[#preferred + 1] = i
				else
					rest[#rest + 1] = i
				end
			end
		end
	end

	for _, index in ipairs(rest) do
		preferred[#preferred + 1] = index
	end

	return preferred
end

-- Small resources share blocks of this size. An allocation of its own costs the driver kilobytes and a trip to
-- the kernel for each, and a driver may refuse to have more than 4096.
local BLOCK_SIZE = 256 * 1024
local SHARED_MAX = 32 * 1024

--- A piece of device memory: all of an allocation, or a part of a block.
---@class hood-vk.Memory
---@field memory vk.ffi.DeviceMemory
---@field offset number
---@field size number
---@field block hood-vk.MemoryBlock?

---@class hood-vk.MemoryBlock
---@field memory vk.ffi.DeviceMemory
---@field mapped ffi.cdata*? # Memory the CPU reaches is mapped once, for everything in it
---@field pool hood-vk.MemoryBlock[]
---@field used number # How many pieces are handed out
---@field starts number[] # What is free, in order
---@field ends number[]

--- Takes a piece out of a block, if it has room.
---@param block hood-vk.MemoryBlock
---@param size number
---@param alignment number
---@return hood-vk.Memory?
local function take(block, size, alignment)
	local starts, ends = block.starts, block.ends
	for index = 1, #starts do
		local from, to = starts[index], ends[index]
		local offset = math.ceil(from / alignment) * alignment
		if offset + size <= to then
			block.used = block.used + 1
			if offset + size < to then
				starts[index] = offset + size
				if offset > from then
					table.insert(starts, index, from)
					table.insert(ends, index, offset)
				end
			elseif offset > from then
				ends[index] = offset
			else
				table.remove(starts, index)
				table.remove(ends, index)
			end
			return { memory = block.memory, offset = offset, size = size, block = block }
		end
	end
end

--- Gives a piece back, joined with what is free around it.
---@param block hood-vk.MemoryBlock
---@param from number
---@param to number
local function giveBack(block, from, to)
	local starts, ends = block.starts, block.ends
	local index = 1
	while starts[index] and starts[index] < from do index = index + 1 end

	local joinsBefore, joinsAfter = index > 1 and ends[index - 1] == from, starts[index] == to
	if joinsBefore and joinsAfter then
		ends[index - 1] = ends[index]
		table.remove(starts, index)
		table.remove(ends, index)
	elseif joinsBefore then
		ends[index - 1] = to
	elseif joinsAfter then
		starts[index] = from
	else
		table.insert(starts, index, from)
		table.insert(ends, index, to)
	end
	block.used = block.used - 1
end

--- The blocks of a memory type. Images have others than buffers, since the two may not be close to each other.
---@param device hood-vk.Device
---@param index number
---@param isImage boolean
---@return hood-vk.MemoryBlock[]
local function poolFor(device, index, isImage)
	local key = index * 2 + (isImage and 1 or 0)
	local pool = device._memoryPools[key]
	if not pool then
		pool = {}
		device._memoryPools[key] = pool
	end
	return pool
end

---@param device hood-vk.Device
---@param size number|ffi.cdata*
---@param index number
---@return vk.ffi.DeviceMemory?
---@return any failure
local function allocate(device, size, index)
	local ok, memory = pcall(device.handle.allocateMemory, device.handle, { allocationSize = size, memoryTypeIndex = index })
	if ok then return memory end
	return nil, memory
end

--- Allocate device memory from the first type that has room: a type being available is not the
--- same as it having space, so a failed allocation is retried against the next usable type.
---@param device hood-vk.Device
---@param requirements vk.ffi.MemoryRequirements
---@param requiredFlags number
---@param preferredFlags number?
---@param what "buffer"|"image"
---@return hood-vk.Memory
function M.allocate(device, requirements, requiredFlags, preferredFlags, what)
	local indices = M.findTypes(device, tonumber(requirements.memoryTypeBits), requiredFlags, preferredFlags)

	if #indices == 0 then
		error("hood: no memory type for a " .. what)
	end

	local size, alignment = tonumber(requirements.size) --[[@as number]], tonumber(requirements.alignment) --[[@as number]]
	-- Memory that is only there if a pass needs it is not to be shared with what always does.
	local isLazy = bit.band(preferredFlags or 0, vk.MemoryPropertyFlagBits.LAZILY_ALLOCATED) ~= 0
	local isShared = size <= SHARED_MAX and alignment <= BLOCK_SIZE and not isLazy
	local isMapped = bit.band(requiredFlags, vk.MemoryPropertyFlagBits.HOST_VISIBLE) ~= 0
	local failure

	for _, index in ipairs(indices) do
		if isShared then
			local pool = poolFor(device, index, what == "image")
			for at = 1, #pool do
				-- One that was made for buffers the CPU does not reach may be of the same type.
				if not isMapped or pool[at].mapped then
					local piece = take(pool[at], size, alignment)
					if piece then return piece end
				end
			end

			local memory, reason = allocate(device, BLOCK_SIZE, index)
			failure = failure or reason
			if memory then
				local block = { memory = memory, pool = pool, used = 0, starts = { 0 }, ends = { BLOCK_SIZE } }
				if isMapped then
					block.mapped = ffi.cast("uint8_t*", device.handle:mapMemory(memory, 0, BLOCK_SIZE))
				end
				pool[#pool + 1] = block
				return take(block, size, alignment) --[[@as hood-vk.Memory]]
			end
		end

		-- The rest, and what a heap has no room for a block for.
		local memory, reason = allocate(device, size, index)
		if memory then return { memory = memory, offset = 0, size = size } end
		failure = failure or reason
	end

	error(string.format("hood: could not allocate memory for a %s of %s bytes: %s", what,
		tostring(size), tostring(failure)))
end

---@param device hood-vk.Device
---@param piece hood-vk.Memory
function M.free(device, piece)
	local block = piece.block
	if not block then
		device.handle:freeMemory(piece.memory)
		return
	end

	giveBack(block, piece.offset, piece.offset + piece.size)
	-- One empty block stays, for a program that makes and destroys the same thing every frame.
	local pool = block.pool
	if block.used > 0 or #pool == 1 then return end
	for index = 1, #pool do
		if pool[index] == block then
			table.remove(pool, index)
			break
		end
	end
	device.handle:freeMemory(block.memory)
end

--- Host-visible, coherent memory: coherent means no vkFlushMappedMemoryRanges is ever needed.
M.HOST_VISIBLE_FLAGS = bit.bor(
	vk.MemoryPropertyFlagBits.HOST_VISIBLE,
	vk.MemoryPropertyFlagBits.HOST_COHERENT
)

return M
