local ffi = require("ffi")
local wgpu = require("webgpu")

local convert = require("hood-webgpu.convert")
local layout = require("hood-core.layout")
local wait = require("hood-webgpu.wait")

local C = ffi.C

---@class hood-webgpu.Buffer: hood.Buffer
---@field handle ffi.cdata*
---@field device hood-webgpu.Device
---@field size number # Bytes it has, which is the size asked for rounded up to 4
---@field readback ffi.cdata*? # What the program maps, where the buffer itself cannot be
---@field destroyed boolean?
local Buffer = {}
Buffer.__index = Buffer

local COPY_DST, COPY_SRC = wgpu.WGPUBufferUsage_CopyDst, wgpu.WGPUBufferUsage_CopySrc
local MAP_READ = wgpu.WGPUBufferUsage_MapRead

---@param device hood-webgpu.Device
---@param size number
---@param usage number
---@return ffi.cdata*
local function create(device, size, usage)
	return C.wgpuDeviceCreateBuffer(device.handle, wgpu.new("WGPUBufferDescriptor", { size = size, usage = usage }))
end

---@param device hood-webgpu.Device
---@param descriptor hood.BufferDescriptor
---@return hood-webgpu.Buffer
function Buffer.new(device, descriptor)
	local usage = convert.flags(convert.bufferUsage, descriptor.usages, "buffer usage")
	local size = math.ceil(descriptor.size / 4) * 4
	local readable = false
	for _, name in ipairs(descriptor.usages) do
		readable = readable or name == "MAP_READ"
	end

	-- A buffer that can be mapped can only be copied to here. One that is anything else, too, is
	-- copied to a second one when it is mapped.
	local handle, readback
	if not readable then
		handle = create(device, size, usage)
	elseif bit.band(usage, bit.bnot(COPY_DST)) == 0 then
		handle = create(device, size, bit.bor(MAP_READ, COPY_DST))
		readback = handle
	else
		handle = create(device, size, bit.bor(usage, COPY_SRC, COPY_DST))
		readback = create(device, size, bit.bor(MAP_READ, COPY_DST))
	end

	-- `mapped` is a hint, and the browser's buffers cannot stay mapped while they are used. Writes go
	-- through the queue, as they do on OpenGL.
	return setmetatable({ device = device, handle = handle, readback = readback, size = size,
		descriptor = descriptor, isMapped = false }, Buffer)
end

function Buffer:mappedPointer()
	error("hood: buffers cannot stay mapped in a browser; check `isMapped`, or write through the queue")
end

---@param size number
---@param offset number?
---@param data ffi.cdata*?
---@param dataSize number?
function Buffer:assertWriteFits(size, offset, data, dataSize)
	layout.assertWriteFits(self, size, offset, data, dataSize)
end

--- Wait until everything submitted so far is done and the buffer can be read. The browser runs, and
--- draws, in between.
function Buffer:mapAsync()
	local readback = self.readback
	if not readback then
		error("hood: only a buffer with the usage MAP_READ can be mapped")
	end

	if readback ~= self.handle then
		local encoder = C.wgpuDeviceCreateCommandEncoder(self.device.handle, nil)
		C.wgpuCommandEncoderCopyBufferToBuffer(encoder, self.handle, 0, readback, 0, self.size)
		self.device.queue:submitEncoder(encoder)
	end

	local _, message = wait("WGPUBufferMapCallback", "WGPUBufferMapCallbackInfo", function(info)
		C.wgpuBufferMapAsync(readback, wgpu.WGPUMapMode_Read, 0, self.size, info)
	end)
	if message then error("hood: the buffer cannot be mapped: " .. message) end
end

---@param offset number? # A multiple of 8
---@param size number?
---@return ffi.cdata*
function Buffer:getMappedRange(offset, size)
	offset = offset or 0
	-- The browser has no range which ends inside of 4 bytes, but there is no harm in a longer one.
	size = math.ceil((size or self.size - offset) / 4) * 4
	local pointer = C.wgpuBufferGetConstMappedRange(self.readback, offset, size)
	if pointer == nil then
		error("hood: the buffer is not mapped, or the range is not in it")
	end
	return pointer
end

function Buffer:unmap()
	C.wgpuBufferUnmap(self.readback)
end

---@param handle ffi.cdata*
---@param readback ffi.cdata*?
local function free(handle, readback)
	C.wgpuBufferDestroy(handle)
	C.wgpuBufferRelease(handle)
	if readback and readback ~= handle then
		C.wgpuBufferDestroy(readback)
		C.wgpuBufferRelease(readback)
	end
end

function Buffer:destroy()
	if self.destroyed then return end
	self.destroyed = true
	self.device.queue:defer(free, self.handle, self.readback)
end

return Buffer
