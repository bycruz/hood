local coreShader = require("hood-core.shader")

local GLBuffer = require("hood-gl.buffer")
local GLCommandEncoder = require("hood-gl.command_encoder")
local GLContext = require("hood-gl.context")
local GLQueue = require("hood-gl.queue")
local GLPipeline = require("hood-gl.pipeline")
local GLSampler = require("hood-gl.sampler")
local GLTexture = require("hood-gl.texture")
local GLComputePipeline = require("hood-gl.compute_pipeline")

---@class hood-gl.Device
---@field public queue hood-gl.Queue
---@field ctx hood-gl.Context
local GLDevice = {}
GLDevice.__index = GLDevice

function GLDevice.new()
	local ctx = GLContext.fromHeadless()
	local queue = GLQueue.new(ctx)

	return setmetatable({ queue = queue, ctx = ctx }, GLDevice)
end

---@param descriptor hood.BufferDescriptor
---@param self hood-gl.Device
function GLDevice:createBuffer(descriptor)
	self.ctx:makeCurrent()
	return GLBuffer.new(descriptor)
end

function GLDevice:createCommandEncoder()
	return GLCommandEncoder.new()
end

---@param descriptor hood.PipelineDescriptor
function GLDevice:createPipeline(descriptor)
	self.ctx:makeCurrent()
	return GLPipeline.new(self, descriptor)
end

---@param descriptor hood.BindGroupDescriptor
---@return hood.BindGroup
---@param self hood-gl.Device
function GLDevice:createBindGroup(descriptor)
	-- A group is the entries a draw binds and nothing else: what it names is bound when it is
	-- set, so there is no driver object to free. `destroy` exists for callers that free theirs.
	return {
		entries = descriptor.entries,
		textures = descriptor.layout and descriptor.layout.textures,

		destroy = function(self)
			---@cast self hood.BindGroup
			self.entries = {}
		end,
	}
end

---@param given hood.BindingLayout[] | hood.ShaderSource
---@return hood.BindGroupLayout
---@param self hood-gl.Device
function GLDevice:createBindGroupLayout(given)
	local entries, textures = coreShader.bindings(given)
	return {
		entries = entries,
		textures = textures,

		destroy = function(self)
			---@cast self hood.BindGroup
			self.entries = {}
		end,
	}
end

---@param descriptor hood.SamplerDescriptor
function GLDevice:createSampler(descriptor)
	self.ctx:makeCurrent()
	return GLSampler.new(descriptor)
end

---@param descriptor hood.TextureDescriptor
---@param self hood-gl.Device
function GLDevice:createTexture(descriptor)
	self.ctx:makeCurrent()
	return GLTexture.new(self, descriptor)
end

--- The driver's own compiler, let go: an OpenGL one compiles as late as a draw and has no such moment.
function GLDevice:releaseCompiler() end

---@param descriptor hood.ComputePipelineDescriptor
function GLDevice:createComputePipeline(descriptor)
	self.ctx:makeCurrent()
	return GLComputePipeline.new(self, descriptor)
end

return GLDevice
