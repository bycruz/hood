local test = require("lde-test")
local vk = require("vkapi")
local hoodvk = require("hood-vk")

local T = vk.PhysicalDeviceType

local preferences = { "default", "low-power", "high-performance" }
local gpuTypes = { T.INTEGRATED_GPU, T.DISCRETE_GPU, T.VIRTUAL_GPU, T.OTHER }

---@param deviceType vk.PhysicalDeviceType
---@param preference string
local function rank(deviceType, preference)
	if preference == "default" then preference = nil end
	return hoodvk.rankDeviceType(deviceType, preference)
end

test.it("adapter ranking: CPU never outranks a GPU, for every preference", function()
	for _, preference in ipairs(preferences) do
		local cpu = rank(T.CPU, preference)
		for _, gpuType in ipairs(gpuTypes) do
			test.greater(rank(gpuType, preference), cpu,
				"preference=" .. preference .. " gpuType=" .. tostring(gpuType))
		end
	end
end)

test.it("adapter ranking: default prefers integrated over discrete", function()
	test.greater(rank(T.INTEGRATED_GPU, "default"), rank(T.DISCRETE_GPU, "default"))
end)

test.it("adapter ranking: low-power prefers integrated over discrete", function()
	test.greater(rank(T.INTEGRATED_GPU, "low-power"), rank(T.DISCRETE_GPU, "low-power"))
end)

test.it("adapter ranking: high-performance prefers discrete over integrated", function()
	test.greater(rank(T.DISCRETE_GPU, "high-performance"), rank(T.INTEGRATED_GPU, "high-performance"))
end)

test.it("adapter ranking: virtual then other, both above CPU", function()
	for _, preference in ipairs(preferences) do
		local other = rank(T.OTHER, preference)
		test.greater(rank(T.VIRTUAL_GPU, preference), other)
		test.greater(other, rank(T.CPU, preference))
	end
end)

---@param extensions string[]
---@param name string
local function has(extensions, name)
	for _, extension in ipairs(extensions) do
		if extension == name then return true end
	end
	return false
end

test.it("instance extensions: iOS asks for a Metal surface and nothing of the Vulkan loader's", function()
	local extensions = hoodvk.instanceSurfaceExtensions({ ios = true }, false)
	test.truthy(has(extensions, "VK_KHR_surface"))
	test.truthy(has(extensions, "VK_EXT_metal_surface"))
	test.falsy(has(extensions, "VK_KHR_portability_enumeration"))
end)

test.it("instance extensions: macOS asks for a Metal surface", function()
	test.truthy(has(hoodvk.instanceSurfaceExtensions({ mac = true }, false), "VK_EXT_metal_surface"))
	test.falsy(has(hoodvk.instanceSurfaceExtensions({ mac = true }, false), "VK_KHR_xlib_surface"))
end)

test.it("instance extensions: a headless instance asks for no surface extension", function()
	local extensions = hoodvk.instanceSurfaceExtensions({ ios = true }, true)
	test.equal(#extensions, 0)
end)

test.it("instance extensions: other platforms keep their own surface extension", function()
	local android = hoodvk.instanceSurfaceExtensions({ android = true }, false)
	test.truthy(has(android, "VK_KHR_android_surface"))
	test.falsy(has(android, "VK_EXT_metal_surface"))

	local windows = hoodvk.instanceSurfaceExtensions({ windows = true }, false)
	test.truthy(has(windows, "VK_KHR_win32_surface"))

	local xlib = hoodvk.instanceSurfaceExtensions({}, false)
	test.truthy(has(xlib, "VK_KHR_xlib_surface"))
end)

test.it("swapchain extent: a 0xFFFFFFFF current extent uses the window's pixel size", function()
	local resolveExtent = require("hood-vk.surface").resolveExtent
	local caps = {
		currentExtent = { width = 0xFFFFFFFF, height = 0xFFFFFFFF },
		minImageExtent = { width = 1, height = 1 },
		maxImageExtent = { width = 8192, height = 8192 },
	}
	local extent = resolveExtent(caps, { width = 1170, height = 2532 }, false)
	test.equal(extent.width, 1170)
	test.equal(extent.height, 2532)
end)

test.it("device extensions: the portability subset is enabled whenever the device lists it", function()
	local deviceExtensions = require("hood-vk.device").deviceExtensions
	local withSubset = deviceExtensions(false, { "VK_KHR_swapchain", "VK_KHR_portability_subset" })
	test.truthy(has(withSubset, "VK_KHR_portability_subset"))
	test.truthy(has(withSubset, "VK_KHR_swapchain"))

	local withoutSubset = deviceExtensions(false, { "VK_KHR_swapchain" })
	test.falsy(has(withoutSubset, "VK_KHR_portability_subset"))

	local headless = deviceExtensions(true, { "VK_KHR_portability_subset" })
	test.truthy(has(headless, "VK_KHR_portability_subset"))
	test.falsy(has(headless, "VK_KHR_swapchain"))
end)

test.it("swapchain extent: a reported extent is kept, and Android clamps to the window", function()
	local resolveExtent = require("hood-vk.surface").resolveExtent
	local caps = {
		currentExtent = { width = 800, height = 600 },
		minImageExtent = { width = 1, height = 1 },
		maxImageExtent = { width = 1920, height = 1080 },
	}
	local kept = resolveExtent(caps, { width = 400, height = 300 }, false)
	test.equal(kept.width, 800)
	test.equal(kept.height, 600)

	local clamped = resolveExtent(caps, { width = 5000, height = 500 }, true)
	test.equal(clamped.width, 1920)
	test.equal(clamped.height, 500)
end)
