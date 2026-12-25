local ffi = require("ffi")

local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

local VKBuffer = require("hood-vk.buffer")
local vkConversions = require("hood-vk.convert")
local drivers = require("hood-vk.drivers")
local VKQueue = require("hood-vk.queue")
local VKPipeline = require("hood-vk.pipeline")
local VKCommandEncoder = require("hood-vk.command_encoder")
local VKSampler = require("hood-vk.sampler")
local VKTexture = require("hood-vk.texture")
local VKComputePipeline = require("hood-vk.compute_pipeline")
local VKBindGroup = require("hood-vk.bind_group")
local VKBindGroupLayout = require("hood-vk.bind_group_layout")

---@class hood-vk.Device: hood.Device
---@field public queue hood-vk.Queue
---@field handle vk.Device
---@field pd vk.ffi.PhysicalDevice
---@field descriptorPool vk.ffi.DescriptorPool # The pool descriptor sets are handed out of
---@field descriptorPools vk.ffi.DescriptorPool[] # And the ones before it, once it filled up
---@field descriptorSetPools table<vk.ffi.DescriptorSet, vk.ffi.DescriptorPool> # Which pool a set came from
---@field _renderPassCache table<string, vk.ffi.RenderPass> # Render passes by attachment signature
---@field _memoryPools table<number, hood-vk.MemoryBlock[]> # See `hood-vk.memory`
---@field _memoryProperties vk.ffi.PhysicalDeviceMemoryProperties?
---@field _framebufferCache table<string, { handle: vk.ffi.Framebuffer, serials: number[] }> # Framebuffers by render pass and images, and the textures of each
---@field _depth24plus number # The Vulkan format which "depth24plus" is on this device
---@field _compiled boolean? # Whether a pipeline was made since the driver's compiler was last let go
---@field _commandPool vk.ffi.CommandPool? # Made when the first command buffer is, one per device
local VKDevice = {}
VKDevice.__index = VKDevice

--- The extensions a device is created with. The portability subset is not optional where it is
--- listed: a portability implementation (MoltenVK on Apple platforms) requires the app to enable
--- it on the device it creates, headless or not.
---@param headless boolean
---@param supported string[] # the device extensions the physical device lists
---@return vk.DeviceExtensionName[]
local function deviceExtensions(headless, supported)
	local extensions = { "VK_KHR_maintenance1" }
	if not headless then
		extensions[#extensions + 1] = "VK_KHR_swapchain"
	end
	for _, name in ipairs(supported) do
		if name == "VK_KHR_portability_subset" then
			extensions[#extensions + 1] = "VK_KHR_portability_subset"
			break
		end
	end
	return extensions
end
VKDevice.deviceExtensions = deviceExtensions

ffi.cdef [[
	typedef struct { uint32_t linearTiling, optimalTiling, buffer; } hood_vk_FormatProperties;
	typedef void (*hood_vk_GetFormatProperties)(VkPhysicalDevice, int32_t format, hood_vk_FormatProperties *);
]]

--- "depth24plus" is 24 bits of depth or more. A GPU does not have to have the format of 24 bits, and those of
--- Apple and many of AMD do not. One of the two is always there.
---@param adapter hood-vk.Adapter
---@return number
local function depth24plus(adapter)
	local address = vk.getInstanceProcAddr(adapter.instance.handle.handle, "vkGetPhysicalDeviceFormatProperties")
	local getProperties = ffi.cast("hood_vk_GetFormatProperties", address)
	local properties = ffi.new("hood_vk_FormatProperties[1]")
	getProperties(adapter.pd, vk.Format.X8_D24_UNORM_PACK32, properties)

	local isThere = bit.band(properties[0].optimalTiling, vk.FormatFeatureFlagBits.DEPTH_STENCIL_ATTACHMENT) ~= 0
	return isThere and vk.Format.X8_D24_UNORM_PACK32 or vk.Format.D32_SFLOAT
end

--- The Vulkan format a format of hood is on this device.
---@param format hood.TextureFormat
---@return number?
function VKDevice:toVkFormat(format)
	if format == "depth24plus" then return self._depth24plus end
	return vkConversions.textureFormat[format]
end

---@param adapter hood-vk.Adapter
---@return hood-vk.Device
function VKDevice.new(adapter)
	local extensions = deviceExtensions(adapter.headless, vk.enumerateDeviceExtensionProperties(adapter.pd))

	-- Relied on rather than merely tolerated: enabling a feature is separate from supporting it,
	-- and without multiDrawIndirect a drawCount above 1 is invalid while without
	-- drawIndirectFirstInstance a nonzero firstInstance is.
	local supported = vk.getPhysicalDeviceFeatures(adapter.pd)
	local enabledFeatures = {}
	if supported.multiDrawIndirect ~= 0 then
		enabledFeatures.multiDrawIndirect = true
	end
	if supported.drawIndirectFirstInstance ~= 0 then
		enabledFeatures.drawIndirectFirstInstance = true
	end
	-- Without it every colour target blends and masks like the first.
	if supported.independentBlend ~= 0 then
		enabledFeatures.independentBlend = true
	end
	if supported.samplerAnisotropy ~= 0 then
		enabledFeatures.samplerAnisotropy = true
	end

	local handle = adapter.instance.handle:createDevice(adapter.pd, {
		enabledExtensionNames = extensions,
		enabledFeatures = enabledFeatures,
		queueCreateInfos = {
			{ queueFamilyIndex = adapter.gfxQueueFamilyIdx, queuePriorities = { 1.0 }, queueCount = 1 },
		},
	})

	local device = setmetatable({ pd = adapter.pd, handle = handle }, VKDevice)
	device._depth24plus = depth24plus(adapter)
	device.queue = VKQueue.new(device, adapter.gfxQueueFamilyIdx, 0)

	device.descriptorPools = {}
	device.descriptorSetPools = {}
	device.descriptorPool = device:createDescriptorPool()

	-- Keyed by what they were made from, so a frame that renders the same way reuses them.
	device._renderPassCache = {}
	device._framebufferCache = {}
	device._memoryPools = {}

	return device
end

-- How many sets the first pool holds, and how many of each descriptor they may name. A driver sets
-- aside room for every one of them when the pool is made -- about half a megabyte for five hundred on
-- NVIDIA -- and most apps draw with a few dozen, so the first is small. A full pool is joined by one
-- twice its size, up to the last, since an app with a bind group per picture outgrows one long before
-- it runs out of anything else.
local FIRST_POOL_SETS = 64
local LAST_POOL_SETS = 512

--- A pool for descriptor sets to be handed out of. A freed set returns to its pool, so an app
--- that makes and drops them reuses the room it has.
---@return vk.ffi.DescriptorPool
---@param self hood-vk.Device
function VKDevice:createDescriptorPool()
	local types = {
		vk.DescriptorType.STORAGE_BUFFER,
		vk.DescriptorType.SAMPLED_IMAGE,
		vk.DescriptorType.STORAGE_IMAGE,
		vk.DescriptorType.SAMPLER,
		vk.DescriptorType.UNIFORM_BUFFER,
	}

	local count = math.min(LAST_POOL_SETS, FIRST_POOL_SETS * 2 ^ #self.descriptorPools)
	local sizes = vk.DescriptorPoolSizeArray(#types)
	for index, kind in ipairs(types) do
		sizes[index - 1].type = kind
		sizes[index - 1].descriptorCount = count
	end

	local pool = self.handle:createDescriptorPool({
		flags = vk.DescriptorPoolCreateFlagBits.FREE_DESCRIPTOR_SET,
		maxSets = count, poolSizeCount = #types, pPoolSizes = sizes,
	})

	self.descriptorPools[#self.descriptorPools + 1] = pool

	return pool
end

--- Allocate a descriptor set from the open pool, from one of the others where sets have been handed
--- back since it filled up, or from a new one when every pool is full: a pool's capacity is fixed when
--- it is made.
---@param layout vk.ffi.DescriptorSetLayout
---@return vk.ffi.DescriptorSet
---@param self hood-vk.Device
function VKDevice:createDescriptorSet(layout)
	local set = self:tryDescriptorSet(self.descriptorPool, layout)
	local pools = self.descriptorPools

	for index = #pools, 1, -1 do
		if set then break end

		if pools[index] ~= self.descriptorPool then
			set = self:tryDescriptorSet(pools[index], layout)
			if set then self.descriptorPool = pools[index] end
		end
	end

	if not set then
		self.descriptorPool = self:createDescriptorPool()
		set = self:tryDescriptorSet(self.descriptorPool, layout)
	end

	if not set then
		error("hood: a descriptor set could not be allocated from a new pool")
	end

	self.descriptorSetPools[set] = self.descriptorPool

	return set
end

---@param pool vk.ffi.DescriptorPool
---@param layout vk.ffi.DescriptorSetLayout
---@return vk.ffi.DescriptorSet? set # Nothing when the pool has no room for one
---@param self hood-vk.Device
function VKDevice:tryDescriptorSet(pool, layout)
	local layouts = vk.DescriptorSetLayoutArray(1)
	layouts[0] = layout

	local ok, sets = pcall(self.handle.allocateDescriptorSets, self.handle,
		{ descriptorPool = pool, descriptorSetCount = 1, pSetLayouts = layouts })

	if not ok then
		-- Out of sets or out of descriptors; the caller makes another pool.
		return nil
	end

	return sets[1]
end

--- Hand a descriptor set back to its pool. The set is not usable afterwards, and what it named
--- is not this call's to free.
---@param set vk.ffi.DescriptorSet
---@param self hood-vk.Device
function VKDevice:freeDescriptorSet(set)
	local pool = self.descriptorSetPools[set]

	if pool == nil then
		return
	end

	self.descriptorSetPools[set] = nil
	self.handle:freeDescriptorSets(pool, { set })
end

---@param descriptor hood.BufferDescriptor
---@param self hood-vk.Device
function VKDevice:createBuffer(descriptor)
	return VKBuffer.new(self, descriptor)
end

---@param descriptor hood.PipelineDescriptor
function VKDevice:createPipeline(descriptor)
	self._compiled = true

	return VKPipeline.new(self, descriptor)
end

--- A command encoder over a buffer the queue has finished with, so an encoder a frame asks for
--- is not a buffer allocated from the driver's pool every frame. The encoder and its tables are
--- reused with it; see `VKCommandEncoder.new`.
---@return hood-vk.CommandEncoder
---@param self hood-vk.Device
function VKDevice:createCommandEncoder()
	return VKCommandEncoder.new(self, self.queue:_takeBuffer())
end

--- The pool command buffers are allocated from, which belongs to the device: a pool is hundreds
--- of kilobytes, so a buffer carrying its own would grow the process by a pool per buffer.
--- Buffers are handed back instead: see `VKCommandBuffer:destroy`.
---@return vk.ffi.CommandPool
---@param self hood-vk.Device
function VKDevice:commandPool()
	if not self._commandPool then
		self._commandPool = self.handle:createCommandPool({
			flags = vk.CommandPoolCreateFlagBits.RESET_COMMAND_BUFFER,
			queueFamilyIndex = self.queue.familyIdx,
		})
	end

	return self._commandPool
end

--- Hand a command buffer back to its pool, to be handed out again by the next allocation. The
--- device does it because the pool is the device's.
---@param pool vk.ffi.CommandPool
---@param buffer vk.ffi.CommandBuffer
---@param self hood-vk.Device
function VKDevice:freeCommandBuffers(pool, buffer)
	self.handle:freeCommandBuffers(pool, buffer)
end

---@param descriptor hood.BindGroupDescriptor
---@return hood-vk.BindGroup
function VKDevice:createBindGroup(descriptor)
	return VKBindGroup.new(self, descriptor)
end

---@param entries hood.BindingLayout[]
---@return hood.BindGroupLayout{ entries = entries }
---@param self hood-vk.Device
function VKDevice:createBindGroupLayout(entries)
	return VKBindGroupLayout.new(self, entries)
end

---@param descriptor hood.TextureDescriptor
function VKDevice:createTexture(descriptor)
	local texture = VKTexture.new(self, descriptor)

	-- A samplable texture goes into the layout its descriptors name straight away, so binding it
	-- before anything was written to it is valid. The rest are left to the passes that use them.
	self.queue:claimTexture(texture)

	return texture
end

--- Lets the driver's shader compiler go, for an app that has made its pipelines: see
--- `drivers.releaseCompilers`. Making another brings back what it needs.
---@param self hood-vk.Device
function VKDevice:releaseCompiler()
	if not self._compiled then return end

	self._compiled = false
	drivers.releaseCompilers()
end

---@param descriptor hood.SamplerDescriptor
---@param self hood-vk.Device
function VKDevice:createSampler(descriptor)
	return VKSampler.new(self, descriptor)
end

---@param descriptor hood.ComputePipelineDescriptor
function VKDevice:createComputePipeline(descriptor)
	self._compiled = true

	return VKComputePipeline.new(self, descriptor)
end

return VKDevice
