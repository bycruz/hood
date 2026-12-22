local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants
local GLCommandEncoder = require("hood-gl.command_encoder")

---@class hood-gl.Queue
---@field ctx hood-gl.Context # The headless GL context (resource ops, compute)
---@field renderCtx hood-gl.Context?  # The window context; set by surface:configure
local GLQueue = {}
GLQueue.__index = GLQueue

---@param ctx hood-gl.Context
function GLQueue.new(ctx)
	return setmetatable({ ctx = ctx }, GLQueue)
end

---@param buffer hood-gl.CommandBuffer
---@param self hood-gl.Queue
function GLQueue:submit(buffer)
	self.ctx:makeCurrent()
	buffer:execute(self.ctx, self.renderCtx)
end

---@param swapchain hood-gl.Swapchain
function GLQueue:present(swapchain)
	self.ctx:makeCurrent()
	swapchain:present()
end

function GLQueue:waitIdle()
	self.ctx:makeCurrent()
	gl.finish()
end

--- Gives back the memory uploads were staged through: the driver's own here, which keeps none of it
--- where an app can say when.
---@return boolean settled
function GLQueue:releaseStaging()
	return true
end

--- Helper method to write data to a buffer
---@param buffer hood-gl.Buffer
---@param size number
---@param data ffi.cdata*
---@param offset number?
---@param self hood-gl.Queue
function GLQueue:writeBuffer(buffer, size, data, offset)
	local cmd = GLCommandEncoder.new()
	cmd:writeBuffer(buffer, size, data, offset)
	self:submit(cmd:finish())
end

--- Helper method to write data to a texture
---@param texture hood-gl.Texture
---@param descriptor hood.TextureWriteDescriptor
---@param data ffi.cdata*
function GLQueue:writeTexture(texture, descriptor, data)
	local cmd = GLCommandEncoder.new()
	cmd:writeTexture(texture, descriptor, data)
	self:submit(cmd:finish())
end

return GLQueue
