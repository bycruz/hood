local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

---@class hood-vk.CommandBuffer: hood.CommandBuffer
---@field device hood-vk.Device
---@field pool vk.ffi.CommandPool
---@field handle vk.ffi.CommandBuffer
---@field _swapchain hood-vk.Swapchain?
---@field _encoder hood-vk.CommandEncoder? # Encoder reused for this buffer across frames
---@field stagingBuffer hood-vk.Buffer? # Upload memory kept across frames that reuse this buffer
---@field stagingResources hood-vk.Buffer[]? # Staging buffers this buffer outgrew
---@field stagingWanted number? # What one staging buffer needs to hold everything the last recording uploaded
---@field unsubmitted boolean? # Set from when it is recorded into until it is submitted: what it copies from has to stay
---@field recyclable boolean # Whether the queue may hand it back to the device once submitted
---@field stagingIdle number # How many recordings in a row have uploaded nothing
local VKCommandBuffer = {}
VKCommandBuffer.__index = VKCommandBuffer

-- How many recordings a staging buffer is kept through with nothing uploaded from it: a second or so
-- of frames. One is as big as the largest upload it held, and each buffer in flight has its own.
local STAGING_KEPT = 60

--- A command buffer, allocated from the pool the device keeps. `destroy` hands it back.
---@param device hood-vk.Device
---@return hood-vk.CommandBuffer
function VKCommandBuffer.new(device)
	local pool = device:commandPool()

	local handle = device.handle:allocateCommandBuffers({
		commandPool = pool,
		level = vk.CommandBufferLevel.PRIMARY,
		commandBufferCount = 1,
	})[1]

	return setmetatable({
		device = device,
		pool = pool,
		handle = handle,
		recyclable = true,
		stagingIdle = 0,
	}, VKCommandBuffer)
end

--- Reset the buffer for re-recording.
---
--- No vkResetCommandPool: the pool was made with RESET_COMMAND_BUFFER and vkBeginCommandBuffer
--- resets implicitly. The staging buffer is kept, since the copies recorded from it have
--- finished by the time this buffer is recorded again.
---@param self hood-vk.CommandBuffer
function VKCommandBuffer:reset()
	local outgrown = self.stagingResources
	if outgrown then
		local wanted = self.stagingBuffer.staging.offset
		for index = 1, #outgrown do wanted = wanted + outgrown[index].staging.offset end
		self:releaseStaging()
		self.stagingWanted = wanted
	end

	local staging = self.stagingBuffer
	if staging then
		-- The cursor is written rather than replaced: a frame's reset is not a table a frame.
		local cursor = staging.staging
		local used = cursor ~= nil and cursor.offset > 0

		if cursor then
			cursor.offset = 0
		else
			staging.staging = { offset = 0 }
		end

		self.stagingIdle = used and 0 or self.stagingIdle + 1
		if self.stagingIdle > STAGING_KEPT then
			self.stagingIdle = 0
			self:releaseStaging()
		end
	end

	self._swapchain = nil
end

--- Let go of the staging buffers a recording outgrew, once the copies recorded from them are done.
---@param self hood-vk.CommandBuffer
function VKCommandBuffer:releaseOutgrown()
	if self.stagingResources then
		for _, buffer in ipairs(self.stagingResources) do
			buffer:destroy()
		end

		self.stagingResources = nil
	end
end

--- Let go of the staging buffer, for an upload already submitted and waited for: what it
--- holds is a buffer the size of whatever was uploaded, and nothing is about to reuse it.
---@param self hood-vk.CommandBuffer
function VKCommandBuffer:releaseStaging()
	self:releaseOutgrown()

	if self.stagingBuffer then
		self.stagingBuffer:destroy()
		self.stagingBuffer = nil
	end
end

function VKCommandBuffer:destroy()
	self:reset()
	self:releaseStaging()

	self.device:freeCommandBuffers(self.pool, self.handle)
end

return VKCommandBuffer
