local vk = require("vkapi") ---@cast vk vk & hood-vk.VkExtras
local bit = require("bit")
local vkConversions = require("hood-vk.convert")

local VKSwapchain = require("hood-vk.swapchain")

local isWindows = jit.os == "Windows"
local isAndroid = jit.android == true

--- The extent a swapchain is made at for a surface. A surface that reports the special
--- 0xFFFFFFFF current extent leaves the choice to the swapchain -- a CAMetalLayer surface does,
--- and so does Xlib until the window is mapped -- and the window's own drawable size in pixels is
--- the answer. Android is the exception the other way: it reports a rotated window's old size for
--- a resize or two, and the window's current size is the one the frame should be made at.
---@param caps VkSurfaceCapabilitiesKHR
---@param window { width: number, height: number }
---@param android boolean?
---@return { width: number, height: number }
local function resolveExtent(caps, window, android)
	local extent = { width = caps.currentExtent.width, height = caps.currentExtent.height }
	if extent.width == 0xFFFFFFFF then
		extent.width = window.width
		extent.height = window.height
	elseif android and window.width > 0 and window.height > 0 then
		extent.width = math.max(caps.minImageExtent.width, math.min(caps.maxImageExtent.width, window.width))
		extent.height = math.max(caps.minImageExtent.height, math.min(caps.maxImageExtent.height, window.height))
	end
	return extent
end

--- The surface format a swapchain is made in decides how a shader's output is stored, so it is the
--- caller's to choose: `config.format` names one outright, and `config.preferredFormats` lists the
--- ones to take in order -- a driver's list order is not a preference, and Mesa's X11 surface and
--- Android's disagree about which should come first. With neither given,
--- `vkConversions.defaultSurfaceFormats` applies: the unorm formats, because the shaders this
--- library is used with write sRGB-encoded colour, which an `-srgb` format would encode again.
---@class hood.SurfaceConfig
---@field preferredFormats hood.TextureFormat[]?

---@class hood-vk.Surface
---@field window winit.Window
---@field handle vk.ffi.SurfaceKHR
---@field instance hood-vk.Instance
local VKSurface = {}
VKSurface.__index = VKSurface
VKSurface.resolveExtent = resolveExtent

---@param instance hood-vk.Instance
---@param window winit.Window
function VKSurface.new(instance, window)
	local handle ---@type VkSurfaceKHR
	if window.metalLayer ~= nil then
		-- iOS, and any window that hands out its CAMetalLayer: MoltenVK presents Metal drawables,
		-- so the surface is made from the layer the window already draws through.
		handle = instance.handle:createMetalSurfaceEXT({
			sType = vk.StructureType.METAL_SURFACE_CREATE_INFO_EXT,
			flags = 0,
			pLayer = window.metalLayer,
		})
	elseif isAndroid then ---@cast window { nativeWindow: ffi.ptr<unknown>? }
		local native = window.nativeWindow
		if native == nil then
			error("hood-vk: the Android window has no native surface yet")
		end
		handle = instance.handle:createAndroidSurfaceKHR({ window = native })
	elseif isWindows then ---@cast window winit-win32.Window
		local kernel32 = require("winapi.kernel32")

		handle = instance.handle:createWin32SurfaceKHR({
			hinstance = kernel32.getModuleHandle(nil),
			hwnd = window.hwnd,
		})
	else ---@cast window winit-x11.Window
		handle = instance.handle:createXlibSurfaceKHR({
			dpy = window.display,
			window = window.id,
		})
	end

	return setmetatable({ window = window, handle = handle, instance = instance }, VKSurface)
end

---@param device hood-vk.Device
---@param config hood.SurfaceConfig
---@param oldSwapchain hood-vk.Swapchain?
---@return hood-vk.Swapchain? swapchain # Nothing where the surface has no size to make one for
---@param self hood-vk.Surface
function VKSurface:configure(device, config, oldSwapchain)
	-- The old swapchain is not torn down here: it is the `oldSwapchain` argument below, and is
	-- destroyed in full once its replacement exists.

	local caps = vk.getPhysicalDeviceSurfaceCapabilitiesKHR(device.pd, self.handle)
	local formats = vk.getPhysicalDeviceSurfaceFormatsKHR(device.pd, self.handle)

	local format = vkConversions.pickSurfaceFormat(formats, config.format, config.preferredFormats)

	local extent = resolveExtent(caps, self.window, isAndroid)

	-- A minimized or dragged window has no size to make a swapchain for, and one made for a
	-- degenerate extent is never given an image back. The caller keeps the swapchain it has and
	-- drops the frame; the window has a size again when it is restored.
	if extent.width == 0 or extent.height == 0 then
		return nil
	end

	-- Query supported present modes and validate requested mode
	local presentModes = vk.getPhysicalDeviceSurfacePresentModesKHR(device.pd, self.handle)
	local requestedPresentMode = vkConversions.presentMode[config.presentMode]

	---@type vk.PresentModeKHR?
	local presentMode = nil
	for _, mode in ipairs(presentModes) do
		if mode == requestedPresentMode then
			presentMode = requestedPresentMode
			break
		end
	end

    if not presentMode then -- Fall back to FIFO as IMMEDIATE is not guaranteed on android
        for _, mode in ipairs(presentModes) do
            if mode == vk.PresentModeKHR.FIFO then
                presentMode = mode
                break
            end
        end
    end
    if not presentMode then
        error("Requested present mode not supported: " .. tostring(config.presentMode))
    end

    -- How many images the swapchain cycles through. Every image is a whole colour buffer -- a phone
    -- screen of them is about ten megabytes each -- so the surface's own minimum is what is asked
    -- for, and one more only where the present mode needs it: mailbox replaces a frame already
    -- waiting to be shown, so three images let the cpu build the next frame while one is drawn and
    -- one waits, which is what keeps latency steady with that mode. FIFO spends two images on the
    -- same work: one drawn while one is presented, and a fourth would be memory a frame in flight
    -- only for throughput the display does not have. The minimum is at least two, because a
    -- swapchain of one image has nothing to draw into while the other is presented.
    local imageCount = math.max(2, caps.minImageCount)

    if presentMode == vk.PresentModeKHR.MAILBOX and imageCount < 3 then
        imageCount = 3
    end

    if caps.maxImageCount > 0 and imageCount > caps.maxImageCount then
        imageCount = caps.maxImageCount
    end

    -- What the compositor turns the frame by: the surface's current transform. `preTransform`
    -- tells the presentation engine whether the app has already made that turn. A screen here is
    -- laid out in the orientation the pixels are in, so the app has not: asking for IDENTITY makes
    -- the compositor turn it, and the frame is upright on a phone held sideways. The turn is only
    -- avoided where IDENTITY is not one of the transforms the surface supports.
    local preTransform = vk.SurfaceTransformFlagBitsKHR.IDENTITY
    if bit.band(caps.supportedTransforms, preTransform) == 0 then
    	preTransform = caps.currentTransform
    end

    -- A window with an alpha channel is shown with it, where the driver can; what a blended frame holds is
    -- already multiplied by its alpha. A driver that lists neither is not one that cannot: NVIDIA's
    -- lists only opaque on X11, and leaves the alpha for the compositor all the same.
    local compositeAlpha = vk.CompositeAlphaFlagBitsKHR.OPAQUE
    local premultiplied = vk.CompositeAlphaFlagBitsKHR.PRE_MULTIPLIED
    local inherit = vk.CompositeAlphaFlagBitsKHR.INHERIT
    if self.window.hasAlpha then
    	if bit.band(caps.supportedCompositeAlpha, premultiplied) ~= 0 then
    		compositeAlpha = premultiplied
    	elseif bit.band(caps.supportedCompositeAlpha, inherit) ~= 0 then
    		-- The driver leaves it to the window system, and what the window was made as is what says it.
    		compositeAlpha = inherit
    	end
    end

    local swapchainInfo = vk.SwapchainCreateInfoKHR({
    	surface = self.handle,
		minImageCount = imageCount,
		imageFormat = format.format,
		imageColorSpace = format.colorSpace,
		imageExtent = extent,
		imageArrayLayers = 1,
		imageUsage = vk.ImageUsageFlagBits.COLOR_ATTACHMENT,
		imageSharingMode = vk.SharingMode.EXCLUSIVE,
		preTransform = preTransform,
		compositeAlpha = compositeAlpha,
		presentMode = presentMode,
		clipped = 1,
		oldSwapchain = oldSwapchain and oldSwapchain.handle or nil
    })

	local newSwapchain = VKSwapchain.new(device, vkConversions.from.textureFormat[format.format],
		swapchainInfo)
	newSwapchain.surface = self

	if oldSwapchain then
		-- Framebuffers and image views reference images destroySwapchainKHR is about to
		-- invalidate, so they go first. This waits for the queue to go idle, which also makes it
		-- safe for the caller to drop whatever the old swapchain was rendering into.
		oldSwapchain:destroy()
	end

	return newSwapchain
end

--- Gives the surface back. Android takes a window's surface away whenever the app goes to the
--- background, and the one it hands back on return is a new one this has to be made for again.
function VKSurface:destroy()
	self.instance.handle:destroySurfaceKHR(self.handle)
end

return VKSurface
