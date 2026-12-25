local ffi = require("ffi")
local wgpu = require("webgpu")

local convert = require("hood-webgpu.convert")
local layout = require("hood-core.layout")

local C = ffi.C

-- WebGPU allows 8 colour attachments. These are filled in for every pass: the browser has read them
-- when the call returns, so one of each is enough and a frame allocates none.
local MAX_COLORS = 8
local colors = ffi.new("WGPURenderPassColorAttachment[?]", MAX_COLORS)
for index = 0, MAX_COLORS - 1 do
	colors[index].depthSlice = wgpu.WGPU_DEPTH_SLICE_UNDEFINED
	colors[index].storeOp = C.WGPUStoreOp_Store
end
-- The parts of them which change, so that a pass does not make a reference to each.
local clearValues = {} ---@type table<number, ffi.cdata*>
for index = 0, MAX_COLORS - 1 do clearValues[index] = colors[index].clearValue end
local CLEAR, LOAD, STORE, DISCARD = C.WGPULoadOp_Clear, C.WGPULoadOp_Load, C.WGPUStoreOp_Store, C.WGPUStoreOp_Discard
local WHOLE_SIZE = wgpu.WGPU_WHOLE_SIZE
local depthAttachment = wgpu.new("WGPURenderPassDepthStencilAttachment")
local passDescriptor = wgpu.new("WGPURenderPassDescriptor", { colorAttachments = colors })
local bufferCopy = wgpu.new("WGPUTexelCopyBufferInfo")
local textureCopy = wgpu.new("WGPUTexelCopyTextureInfo")
local extent = wgpu.new("WGPUExtent3D")

--- Bytes a row has to be a multiple of, in a copy between a buffer and a texture.
local ROW_ALIGNMENT = 256

-- Staging starts here and grows to fit, and is let go of after so many recordings without an upload.
local STAGING_MIN_SIZE = 64 * 1024
local STAGING_KEPT = 60

---@class hood-webgpu.Staging
---@field handle ffi.cdata*
---@field size number
---@field used number

--- Records commands, and is the command buffer once `finish` was called. The queue hands it out again
--- after it was submitted.
---@class hood-webgpu.CommandEncoder: hood.CommandEncoder, hood.CommandBuffer
---@field device hood-webgpu.Device
---@field handle ffi.cdata*? # While it records
---@field commands ffi.cdata*? # From `finish` until it is submitted
---@field pass ffi.cdata*? # The render pass that is open
---@field computePass ffi.cdata*?
---@field width number # Of what the pass draws to
---@field height number
---@field layout hood-webgpu.ResolvedLayout? # Of the pipeline
---@field computePipeline hood-webgpu.ComputePipeline?
---@field bindGroup hood-webgpu.BindGroup? # The one of group 0, which is all hood has
---@field isBound boolean # Whether the bind group is set for the pipeline
---@field staging hood-webgpu.Staging[]
---@field idle number # Recordings in a row without an upload
local CommandEncoder = {}
CommandEncoder.__index = CommandEncoder

---@param device hood-webgpu.Device
---@return hood-webgpu.CommandEncoder
function CommandEncoder.new(device)
	local encoder = table.remove(device.queue.encoders)
	if not encoder then
		encoder = setmetatable({ device = device, width = 0, height = 0, staging = {}, idle = 0 }, CommandEncoder)
	end

	encoder.handle = C.wgpuDeviceCreateCommandEncoder(device.handle, nil)
	encoder.layout, encoder.computePipeline, encoder.bindGroup, encoder.isBound = nil, nil, nil, true
	return encoder
end

--- Get ready to record again. Everything copied from staging is on its way to the GPU, in order with
--- what is written to staging next.
function CommandEncoder:reset()
	local staging = self.staging
	local last = staging[#staging]
	local uploaded = last ~= nil and last.used > 0

	self.idle = uploaded and 0 or self.idle + 1
	-- Only the last one is kept: it is the biggest.
	for index = #staging - 1, 1, -1 do
		self:freeStaging(table.remove(staging, index))
	end
	if last then
		last.used = 0
		if self.idle > STAGING_KEPT then self:releaseStaging() end
	end
end

---@param staging hood-webgpu.Staging
function CommandEncoder:freeStaging(staging)
	C.wgpuBufferDestroy(staging.handle)
	C.wgpuBufferRelease(staging.handle)
end

function CommandEncoder:releaseStaging()
	for index = #self.staging, 1, -1 do
		self:freeStaging(self.staging[index])
		self.staging[index] = nil
	end
end

--- Room for an upload, which is written at once but only copied where the commands say so.
---@param size number
---@return hood-webgpu.Staging
---@return number offset
function CommandEncoder:reserve(size)
	size = math.ceil(size / 4) * 4
	local list = self.staging
	local staging = list[#list]

	if not staging or staging.used + size > staging.size then
		local capacity = math.max(STAGING_MIN_SIZE, size, staging and staging.size * 2 or 0)
		staging = {
			handle = C.wgpuDeviceCreateBuffer(self.device.handle, wgpu.new("WGPUBufferDescriptor", {
				size = capacity,
				usage = bit.bor(wgpu.WGPUBufferUsage_CopySrc, wgpu.WGPUBufferUsage_CopyDst),
			})),
			size = capacity,
			used = 0,
		}
		list[#list + 1] = staging
	end

	local offset = staging.used
	staging.used = offset + size
	return staging, offset
end

---@param what string
function CommandEncoder:assertNoPass(what)
	if self.pass or self.computePass then
		error("hood: " .. what .. " was called while a pass is open", 3)
	end
end

---@param descriptor hood.RenderPassDescriptor
function CommandEncoder:beginRendering(descriptor)
	self:assertNoPass("beginRendering")

	local attachments = descriptor.colorAttachments
	local count = #attachments
	if count > MAX_COLORS then error("hood: a pass has at most 8 colour attachments") end

	local size
	for index = 1, count do
		local attachment = attachments[index]
		local view = attachment.texture --[[@as hood-webgpu.TextureView]]
		local into, op = colors[index - 1], attachment.op
		into.view = view.handle
		if op.type == "clear" then
			local color, value = op.color, clearValues[index - 1]
			into.loadOp = CLEAR
			value.r, value.g, value.b, value.a = color.r, color.g, color.b, color.a
		else
			into.loadOp = LOAD
		end
		size = view
	end
	passDescriptor.colorAttachmentCount = count

	local depth = descriptor.depthStencilAttachment
	if depth then
		local view = depth.texture --[[@as hood-webgpu.TextureView]]
		local op = depth.op
		depthAttachment.view = view.handle
		depthAttachment.depthLoadOp = op.type == "clear" and CLEAR or LOAD
		depthAttachment.depthClearValue = op.type == "clear" and op.depth or 0
		depthAttachment.depthStoreOp = view.texture.isTransient and DISCARD or STORE
		passDescriptor.depthStencilAttachment = depthAttachment
		size = size or view
	else
		passDescriptor.depthStencilAttachment = nil
	end
	if not size then error("hood: a pass needs something to draw to") end

	self.width, self.height = size.width, size.height
	self.layout, self.bindGroup, self.isBound = nil, nil, true
	self.pass = C.wgpuCommandEncoderBeginRenderPass(self.handle, passDescriptor)
end

---@return ffi.cdata*
function CommandEncoder:openPass()
	return self.pass or error("hood: there is no open render pass", 3)
end

function CommandEncoder:endRendering()
	local pass = self:openPass()
	C.wgpuRenderPassEncoderEnd(pass)
	C.wgpuRenderPassEncoderRelease(pass)
	self.pass = nil
end

---@param pipeline hood-webgpu.Pipeline
function CommandEncoder:setPipeline(pipeline)
	local pass = self:openPass()
	C.wgpuRenderPassEncoderSetPipeline(pass, pipeline.handle)

	-- A bind group stays bound, like on Vulkan. But the next pipeline may need another WebGPU group
	-- for it, if its shaders declare the bindings differently.
	if self.layout ~= pipeline.layout then
		self.layout = pipeline.layout
		self.isBound = false
	end
end

---@param index number
---@param bindGroup hood-webgpu.BindGroup
function CommandEncoder:setBindGroup(index, bindGroup)
	if index ~= 0 then error("hood: a pipeline only has bind group 0") end
	self.bindGroup = bindGroup
	self.isBound = false
end

--- Binds what `setBindGroup` was given. Only a draw or a dispatch can tell: until then the pipeline or
--- the bind group may be replaced, and the two that are set do not have to fit each other.
function CommandEncoder:bind()
	if self.isBound then return end
	local bindGroup, layout = self.bindGroup, self.layout
	if not bindGroup or not layout then return end
	self.isBound = true

	local group = bindGroup.groups[layout] or bindGroup:create(layout)
	if self.pass then
		C.wgpuRenderPassEncoderSetBindGroup(self.pass, 0, group, 0, nil)
	elseif self.computePass then
		C.wgpuComputePassEncoderSetBindGroup(self.computePass, 0, group, 0, nil)
	end
end

---@param x number
---@param y number
---@param width number
---@param height number
function CommandEncoder:setViewport(x, y, width, height)
	local pass = self:openPass()
	C.wgpuRenderPassEncoderSetViewport(pass, x, y, width, height, 0, 1)

	-- Nothing is drawn outside of it, either. This one has to be inside of what is drawn to.
	local left, top = math.min(math.max(0, x), self.width), math.min(math.max(0, y), self.height)
	local right = math.max(left, math.min(x + width, self.width))
	local bottom = math.max(top, math.min(y + height, self.height))
	C.wgpuRenderPassEncoderSetScissorRect(pass, left, top, right - left, bottom - top)
end

---@param slot number
---@param buffer hood-webgpu.Buffer
---@param offset number?
function CommandEncoder:setVertexBuffer(slot, buffer, offset)
	C.wgpuRenderPassEncoderSetVertexBuffer(self:openPass(), slot, buffer.handle, offset or 0, WHOLE_SIZE)
end

---@param buffer hood-webgpu.Buffer
---@param format hood.IndexFormat
---@param offset number?
function CommandEncoder:setIndexBuffer(buffer, format, offset)
	C.wgpuRenderPassEncoderSetIndexBuffer(self:openPass(), buffer.handle, convert.indexFormat[format], offset or 0,
		WHOLE_SIZE)
end

---@param vertexCount number
---@param instanceCount number?
---@param firstVertex number?
---@param firstInstance number?
function CommandEncoder:draw(vertexCount, instanceCount, firstVertex, firstInstance)
	self:bind()
	C.wgpuRenderPassEncoderDraw(self:openPass(), vertexCount, instanceCount or 1, firstVertex or 0, firstInstance or 0)
end

---@param indexCount number
---@param instanceCount number?
---@param firstIndex number?
---@param baseVertex number?
---@param firstInstance number?
function CommandEncoder:drawIndexed(indexCount, instanceCount, firstIndex, baseVertex, firstInstance)
	self:bind()
	C.wgpuRenderPassEncoderDrawIndexed(self:openPass(), indexCount, instanceCount or 1, firstIndex or 0,
		baseVertex or 0, firstInstance or 0)
end

---@param buffer hood-webgpu.Buffer
---@param offset number?
---@param drawCount number
---@param stride number
function CommandEncoder:drawIndexedIndirect(buffer, offset, drawCount, stride)
	local pass = self:openPass()
	self:bind()
	for index = 0, drawCount - 1 do
		C.wgpuRenderPassEncoderDrawIndexedIndirect(pass, buffer.handle, (offset or 0) + index * stride)
	end
end

--- Upload data where the commands recorded so far are followed by the ones that use it.
---@param buffer hood-webgpu.Buffer
---@param size number
---@param data ffi.cdata*
---@param offset number?
---@param dataSize number?
function CommandEncoder:writeBuffer(buffer, size, data, offset, dataSize)
	self:assertNoPass("writeBuffer")
	offset = offset or 0
	if size == 0 then return end

	local queue = self.device.queue
	buffer:assertWriteFits(size, offset, data, dataSize)
	queue.assertAligned(buffer, size, offset)

	local staging, from = self:reserve(size)
	queue:write(staging.handle, from, data, size)
	C.wgpuCommandEncoderCopyBufferToBuffer(self.handle, staging.handle, from, buffer.handle, offset,
		math.ceil(size / 4) * 4)
end

---@param source hood-webgpu.Buffer
---@param destination hood-webgpu.Buffer
---@param size number
---@param sourceOffset number?
---@param destinationOffset number?
function CommandEncoder:copyBuffer(source, destination, size, sourceOffset, destinationOffset)
	self:assertNoPass("copyBuffer")
	if size == 0 then return end
	source:assertWriteFits(size, sourceOffset)
	destination:assertWriteFits(size, destinationOffset)
	self.device.queue.assertAligned(destination, size, destinationOffset or 0)
	C.wgpuCommandEncoderCopyBufferToBuffer(self.handle, source.handle, sourceOffset or 0, destination.handle,
		destinationOffset or 0, math.ceil(size / 4) * 4)
end

---@param texture hood-webgpu.Texture
---@param descriptor hood.TextureWriteDescriptor
---@param data ffi.cdata*
function CommandEncoder:writeTexture(texture, descriptor, data)
	self:assertNoPass("writeTexture")

	local width, height, depth = descriptor.width, descriptor.height, descriptor.depth or 1
	local rowBytes = width * convert.name(layout.texelSize, texture.format, "texture format to write to")
	local stride, rowsPerImage = texture:writeLayout(descriptor)

	-- The rows of a buffer have to be further apart than most pictures have them.
	local aligned = math.ceil(rowBytes / ROW_ALIGNMENT) * ROW_ALIGNMENT
	local size = aligned * height * depth
	local from = ffi.cast("const uint8_t *", data) + (descriptor.offset or 0)
	local pixels = from
	if stride ~= aligned or rowBytes ~= aligned or depth > 1 and rowsPerImage ~= height then
		pixels = ffi.new("uint8_t[?]", size)
		for slice = 0, depth - 1 do
			for row = 0, height - 1 do
				ffi.copy(pixels + (slice * height + row) * aligned, from + (slice * rowsPerImage + row) * stride, rowBytes)
			end
		end
	end

	-- The offset has to be a multiple of the size of a texel, and that is at most 4.
	local staging, offset = self:reserve(size)
	C.wgpuQueueWriteBuffer(self.device.queue.handle, staging.handle, offset, pixels, size)

	bufferCopy.buffer = staging.handle
	bufferCopy.layout.offset = offset
	bufferCopy.layout.bytesPerRow = aligned
	bufferCopy.layout.rowsPerImage = height
	texture:writeTarget(textureCopy, extent, descriptor)
	C.wgpuCommandEncoderCopyBufferToTexture(self.handle, bufferCopy, textureCopy, extent)
end

---@param source hood.ImageCopyTexture
---@param destination hood.ImageCopyBuffer
---@param copySize hood.Extent3D
function CommandEncoder:copyTextureToBuffer(source, destination, copySize)
	self:assertNoPass("copyTextureToBuffer")

	local texture = source.texture --[[@as hood-webgpu.Texture]]
	local buffer = destination.buffer --[[@as hood-webgpu.Buffer]]
	local origin = source.origin
	local stride = destination.bytesPerRow
		or copySize.width * convert.name(layout.texelSize, texture.format, "texture format to read")
	if copySize.height > 1 and stride % ROW_ALIGNMENT ~= 0 then
		error("hood: WebGPU copies rows which are a multiple of 256 bytes apart, and bytesPerRow is " .. stride)
	end

	textureCopy.texture = texture.handle
	textureCopy.mipLevel = source.mipLevel or 0
	textureCopy.aspect = C.WGPUTextureAspect_All
	textureCopy.origin.x = origin and origin.x or 0
	textureCopy.origin.y = origin and origin.y or 0
	textureCopy.origin.z = origin and origin.z or 0
	bufferCopy.buffer = buffer.handle
	bufferCopy.layout.offset = destination.offset or 0
	bufferCopy.layout.bytesPerRow = math.ceil(stride / ROW_ALIGNMENT) * ROW_ALIGNMENT
	bufferCopy.layout.rowsPerImage = destination.rowsPerImage or copySize.height
	extent.width, extent.height = copySize.width, copySize.height
	extent.depthOrArrayLayers = copySize.depthOrArrayLayers or 1
	C.wgpuCommandEncoderCopyTextureToBuffer(self.handle, textureCopy, bufferCopy, extent)
end

--- The pipeline and the bind group of a compute pass may be set before it begins or in it.
---@param descriptor hood.ComputePassDescriptor
function CommandEncoder:beginComputePass(descriptor)
	local _ = descriptor
	self:assertNoPass("beginComputePass")
	self.computePass = C.wgpuCommandEncoderBeginComputePass(self.handle, nil)
	if self.computePipeline then self:setComputePipeline(self.computePipeline) end
end

---@param pipeline hood-webgpu.ComputePipeline
function CommandEncoder:setComputePipeline(pipeline)
	self.computePipeline = pipeline
	self.layout = pipeline.layout
	self.isBound = false
	if not self.computePass then return end
	C.wgpuComputePassEncoderSetPipeline(self.computePass, pipeline.handle)
end

---@param x number
---@param y number
---@param z number
function CommandEncoder:dispatchWorkgroups(x, y, z)
	if not self.computePass then error("hood: there is no open compute pass") end
	self:bind()
	C.wgpuComputePassEncoderDispatchWorkgroups(self.computePass, x, y, z)
end

function CommandEncoder:endComputePass()
	if not self.computePass then error("hood: there is no open compute pass") end
	C.wgpuComputePassEncoderEnd(self.computePass)
	C.wgpuComputePassEncoderRelease(self.computePass)
	self.computePass, self.computePipeline, self.layout, self.bindGroup = nil, nil, nil, nil
	self.isBound = true
end

---@return hood.CommandBuffer
function CommandEncoder:finish()
	self:assertNoPass("finish")
	self.commands = C.wgpuCommandEncoderFinish(self.handle, nil)
	C.wgpuCommandEncoderRelease(self.handle)
	self.handle = nil
	return self
end

return CommandEncoder
