local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras
local vkConvert = require("hood-vk.convert")

--- Free a sampler: what a destruction defers, rather than a closure.
---@param device hood-vk.Device
---@param handle vk.ffi.Sampler
local function freeSampler(device, handle)
	device.handle:destroySampler(handle)
end

---@class hood-vk.Sampler
---@field handle vk.ffi.Sampler
---@field device hood-vk.Device
local VKSampler = {}
VKSampler.__index = VKSampler

---@param device hood-vk.Device
---@param desc hood.SamplerDescriptor
function VKSampler.new(device, desc)
	local handle = device.handle:createSampler({
		magFilter = vkConvert.filterMode[desc.magFilter], minFilter = vkConvert.filterMode[desc.minFilter],
		mipmapMode = desc.mipmapFilter == "linear" and vk.SamplerMipmapMode.LINEAR or vk.SamplerMipmapMode.NEAREST,
		addressModeU = vkConvert.addressMode[desc.addressModeU],
		addressModeV = vkConvert.addressMode[desc.addressModeV],
		addressModeW = vkConvert.addressMode[desc.addressModeW],
		mipLodBias = 0,
		anisotropyEnable = desc.maxAnisotropy and 1 or 0,
		maxAnisotropy = desc.maxAnisotropy or 1.0,
		compareEnable = desc.compareOp and 1 or 0,
		compareOp = desc.compareOp and vkConvert.compareFunction[desc.compareOp] or 0,
		minLod = desc.lodMinClamp or 0,
		maxLod = desc.lodMaxClamp or 1000,
		borderColor = vk.BorderColor.FLOAT_TRANSPARENT_BLACK,
		unnormalizedCoordinates = 0,
	})

	return setmetatable({ handle = handle, device = device }, VKSampler)
end

---@param self hood-vk.Sampler
function VKSampler:destroy()
	if self.destroyed then return end
	self.destroyed = true

	local device, handle = self.device, self.handle

	self.device.queue:defer(freeSampler, device, handle)
end

return VKSampler
