local ffi = require("ffi")
local wgpu = require("webgpu")

local convert = require("hood-webgpu.convert")
local coreLayout = require("hood-core.layout")

local C = ffi.C

---@class hood-webgpu.Queue: hood.Queue
---@field device hood-webgpu.Device
---@field handle ffi.cdata*
---@field encoders hood-webgpu.CommandEncoder[] # Submitted ones, to record with again
---@field doomed { free: fun(a: any, b: any), a: any, b: any }[] # What the next submission may still use
local Queue = {}
Queue.__index = Queue

---@param device hood-webgpu.Device
---@return hood-webgpu.Queue
function Queue.new(device)
	return setmetatable({ device = device, handle = C.wgpuDeviceGetQueue(device.handle), encoders = {}, doomed = {} },
		Queue)
end

local commandBuffers = ffi.new("WGPUCommandBuffer[1]")
local tail = ffi.new("uint8_t[4]")
local layout = wgpu.new("WGPUTexelCopyBufferLayout")
local target = wgpu.new("WGPUTexelCopyTextureInfo")
local extent = wgpu.new("WGPUExtent3D")

---@param commands ffi.cdata*
function Queue:submitHandle(commands)
	commandBuffers[0] = commands
	C.wgpuQueueSubmit(self.handle, 1, commandBuffers)
	C.wgpuCommandBufferRelease(commands)
end

--- Finish and submit commands recorded without a `CommandEncoder`.
---@param encoder ffi.cdata*
function Queue:submitEncoder(encoder)
	self:submitHandle(C.wgpuCommandEncoderFinish(encoder, nil))
	C.wgpuCommandEncoderRelease(encoder)
end

---@param buffer hood-webgpu.CommandEncoder
function Queue:submit(buffer)
	local commands = buffer.commands
	if not commands then error("hood: a command buffer can only be submitted once, after finish()") end
	buffer.commands = nil
	self:submitHandle(commands)
	buffer:reset()
	self.encoders[#self.encoders + 1] = buffer
	self:flush()
end

--- Free something once the commands that are being recorded are submitted. The browser keeps what is
--- used by submitted ones, but refuses to submit any that use something destroyed.
---@param free fun(a: any, b: any)
---@param a any
---@param b any
function Queue:defer(free, a, b)
	self.doomed[#self.doomed + 1] = { free = free, a = a, b = b }
end

function Queue:flush()
	local doomed = self.doomed
	for index = 1, #doomed do
		local entry = doomed[index]
		doomed[index] = nil
		entry.free(entry.a, entry.b)
	end
end

--- Shows the frame, which the browser does by itself when the program lets go of it.
---@param swapchain hood-webgpu.Swapchain
function Queue:present(swapchain)
	swapchain:release()
end

--- WebGPU writes 4 bytes at a time. A write may end elsewhere only at the end of the buffer, where
--- the bytes after it are not the program's.
---@param buffer hood-webgpu.Buffer
---@param size number
---@param offset number
function Queue.assertAligned(buffer, size, offset)
	if offset % 4 ~= 0 then
		error("hood: WebGPU writes to buffers at multiples of 4 bytes, not at " .. offset, 3)
	end
	if size % 4 ~= 0 and offset + size < buffer.descriptor.size then
		error("hood: WebGPU writes multiples of 4 bytes, except at the end of a buffer, not " .. size, 3)
	end
end

--- Write data whose last bytes may be less than 4. Nothing is written past them but zeros.
---@param handle ffi.cdata*
---@param offset number
---@param data ffi.cdata*
---@param size number
function Queue:write(handle, offset, data, size)
	local rest = size % 4
	local whole = size - rest
	if whole > 0 then C.wgpuQueueWriteBuffer(self.handle, handle, offset, data, whole) end
	if rest > 0 then
		ffi.fill(tail, 4)
		ffi.copy(tail, ffi.cast("const uint8_t *", data) + whole, rest)
		C.wgpuQueueWriteBuffer(self.handle, handle, offset + whole, tail, 4)
	end
end

---@param buffer hood-webgpu.Buffer
---@param size number
---@param data ffi.cdata*
---@param offset number?
---@param dataSize number?
function Queue:writeBuffer(buffer, size, data, offset, dataSize)
	offset = offset or 0
	if size == 0 then return end
	buffer:assertWriteFits(size, offset, data, dataSize)
	Queue.assertAligned(buffer, size, offset)
	self:write(buffer.handle, offset, data, size)
end

---@param texture hood-webgpu.Texture
---@param descriptor hood.TextureWriteDescriptor
---@param data ffi.cdata*
function Queue:writeTexture(texture, descriptor, data)
	local rowBytes = descriptor.width * convert.name(coreLayout.texelSize, texture.format, "texture format to write to")
	local stride, rowsPerImage = texture:writeLayout(descriptor)
	local rows = rowsPerImage * ((descriptor.depth or 1) - 1) + descriptor.height

	layout.offset = 0
	layout.bytesPerRow = stride
	layout.rowsPerImage = rowsPerImage
	texture:writeTarget(target, extent, descriptor)
	C.wgpuQueueWriteTexture(self.handle, target, ffi.cast("const uint8_t *", data) + (descriptor.offset or 0),
		stride * (rows - 1) + rowBytes, layout, extent)
end

--- Everything may be freed and written to without waiting: the browser keeps what submitted commands
--- use, and `Buffer:mapAsync` waits for the ones before it. So this does not make a program lose a frame.
function Queue:waitIdle()
	self:flush()
end

---@return boolean settled
function Queue:releaseStaging()
	self:flush()
	for _, encoder in ipairs(self.encoders) do encoder:releaseStaging() end
	return true
end

return Queue
