local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras

local VKAdapter = require("hood-vk.adapter")
local VKSurface = require("hood-vk.surface")

local isWindows = jit.os == "Windows"
local isAndroid = jit.android == true
local isIOS = jit.ios == true

---@class hood-vk.SurfacePlatform
---@field windows boolean?
---@field android boolean?
---@field ios boolean?

--- The instance extensions a windowed instance needs for the surface its window will be given,
--- and whether the portability enumeration flag goes with them. A headless instance makes no
--- surface and asks for none of it.
---
--- iOS Vulkan is MoltenVK, a portability implementation: it presents through
--- VK_EXT_metal_surface from a CAMetalLayer, and the Vulkan loader only lists the Metal port
--- when the instance opts into portability enumeration. macOS is not on this path yet, and
--- keeps its Xlib surface selection unchanged.
---@param platform hood-vk.SurfacePlatform
---@param headless boolean
---@return vk.InstanceExtensionName[] extensions
---@return boolean portability # VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR is needed
local function instanceSurfaceExtensions(platform, headless)
	if headless then
		return {}, false
	end
	if platform.ios then
		---@type vk.InstanceExtensionName[]
		local extensions = { "VK_KHR_surface", "VK_EXT_metal_surface", "VK_KHR_portability_enumeration" }
		return extensions, true
	end
	if platform.android then
		---@type vk.InstanceExtensionName[]
		local extensions = { "VK_KHR_surface", "VK_KHR_android_surface" }
		return extensions, false
	end
	if platform.windows then
		---@type vk.InstanceExtensionName[]
		local extensions = { "VK_KHR_surface", "VK_KHR_win32_surface" }
		return extensions, false
	end
	---@type vk.InstanceExtensionName[]
	local extensions = { "VK_KHR_surface", "VK_KHR_xlib_surface" }
	return extensions, false
end

---@class hood-vk.Instance: hood.Instance
---@field headless boolean
---@field handle vk.Instance
---@field rankDeviceType fun(deviceType: vk.PhysicalDeviceType, powerPreference: "low-power"|"high-performance"|nil): number # static helper, not a method
local VKInstance = {}
VKInstance.__index = VKInstance
VKInstance.instanceSurfaceExtensions = instanceSurfaceExtensions

---@param descriptor hood.InstanceDescriptor
function VKInstance.new(descriptor)
	local hasValidate = false
	local hasHeadless = false
	for _, flag in ipairs(descriptor.flags or {}) do
		if flag == "validate" then hasValidate = true end
		if flag == "headless" then hasHeadless = true end
	end

	---@type string[]
	local layers = {}
	if hasValidate then
		layers[#layers + 1] = "VK_LAYER_KHRONOS_validation"
	end

	if os.getenv("RENDERDOC_CAPTUREFILE_PREFIX") then
		layers[#layers + 1] = "VK_LAYER_RENDERDOC_Capture"
	end

	local extensions, portability = instanceSurfaceExtensions({
		windows = isWindows,
		android = isAndroid,
		ios = isIOS,
	}, hasHeadless)

	local handle = vk.createInstance({
		flags = portability and vk.InstanceCreateFlagBits.ENUMERATE_PORTABILITY_BIT_KHR or 0,
		applicationInfo = {
			name = "Hood",
			version = 1,
			engineName = "Hood",
			engineVersion = 1,
			apiVersion = vk.ApiVersion.V1_0
		},
		enabledLayerNames = layers,
		enabledExtensionNames = extensions
	})

	return setmetatable({ handle = handle, headless = hasHeadless }, VKInstance)
end

-- Higher wins. The CPU device type is a software rasterizer (lavapipe, llvmpipe,
-- ...): it is ranked below every GPU type so it is only picked when the machine
-- has no GPU at all. No preference is the battery-friendly ordering, which is
-- what "low-power" asks for.
local deviceTypeRanks = {
	lowPower = {
		[vk.PhysicalDeviceType.INTEGRATED_GPU] = 5,
		[vk.PhysicalDeviceType.DISCRETE_GPU] = 4,
		[vk.PhysicalDeviceType.VIRTUAL_GPU] = 3,
		[vk.PhysicalDeviceType.OTHER] = 2,
		[vk.PhysicalDeviceType.CPU] = 0,
	},
	highPerformance = {
		[vk.PhysicalDeviceType.DISCRETE_GPU] = 5,
		[vk.PhysicalDeviceType.INTEGRATED_GPU] = 4,
		[vk.PhysicalDeviceType.VIRTUAL_GPU] = 3,
		[vk.PhysicalDeviceType.OTHER] = 2,
		[vk.PhysicalDeviceType.CPU] = 0,
	},
}

--- Rank a physical device type for adapter selection; higher is better. CPU
--- always ranks last, whatever the preference, so a software renderer is never
--- chosen over an available GPU.
---@param deviceType vk.PhysicalDeviceType
---@param powerPreference "low-power"|"high-performance"|nil
---@return number
local function rankDeviceType(deviceType, powerPreference)
	local ranks = powerPreference == "high-performance"
		and deviceTypeRanks.highPerformance
		or deviceTypeRanks.lowPower
	local rank = ranks[deviceType]
	return rank ~= nil and rank or ranks[vk.PhysicalDeviceType.OTHER]
end
VKInstance.rankDeviceType = rankDeviceType

---@param config hood.AdapterConfig
---@param self hood-vk.Instance
---@return hood-vk.Adapter?
function VKInstance:requestAdapter(config)
	config = config or {}

	local devices = {}
	for _, physicalDevice in ipairs(self.handle:enumeratePhysicalDevices()) do
		local props = vk.getPhysicalDeviceProperties(physicalDevice)

		devices[#devices + 1] = {
			device = physicalDevice,
			score = rankDeviceType(props.deviceType, config.powerPreference)
		}
	end

	table.sort(devices, function(a, b)
		return a.score > b.score
	end)

	if #devices > 0 then
		return VKAdapter.new(self, devices[1].device)
	end
end

---@param window winit.Window
---@param self hood-vk.Instance
---@return hood-vk.Surface
function VKInstance:createSurface(window)
	return VKSurface.new(self, window)
end

return VKInstance
