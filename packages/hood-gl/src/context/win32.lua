local ffi = require("ffi")
---@alias user32.HDC winapi.user32.ffi.HDC
---@alias user32.HWND winapi.user32.ffi.HWND
---@alias user32.HMODULE winapi.kernel32.ffi.HMODULE
---@alias wgl.HGLRC winapi.wgl.ffi.HGLRC
---@alias wgl.HDC winapi.wgl.ffi.HDC

local user32 = require("winapi.user32")
local kernel32 = require("winapi.kernel32")
local wgl = require("winapi.wgl")
local gdi = require("winapi.gdi")

local current ---@type Win32Context? # The last one made current

---@class Win32Context
---@field display user32.HDC
---@field ctx wgl.HGLRC
---@field _hwnd user32.HWND?
---@field _class string?
local Win32Context = {}
Win32Context.__index = Win32Context

---@class hood-gl.Wgl
---@field createContextAttribs fun(display: user32.HDC, shared: wgl.HGLRC?, attributes: ffi.cdata*): wgl.HGLRC
---@field swapInterval (fun(interval: number): number)?

---@type hood-gl.Wgl?
local extensions = nil

--- What is not in opengl32 itself. The driver answers for it only while a context is current, so the first
--- call makes one of the old kind to ask with.
---@param display user32.HDC # With its pixel format set
---@return hood-gl.Wgl
local function loadExtensions(display)
	if extensions ~= nil then return extensions end

	local old = wgl.createContext(display)
	if old == nil or not wgl.makeCurrent(display, old) then
		error("Failed to create OpenGL context: " .. tostring(kernel32.getLastErrorMessage()))
	end
	local create = wgl.getProcAddress("wglCreateContextAttribsARB")
	local interval = wgl.getProcAddress("wglSwapIntervalEXT")
	wgl.makeCurrent(display, nil)
	wgl.deleteContext(old)

	if create == nil then error("The OpenGL driver is too old: hood needs OpenGL 4.5") end
	extensions = {
		createContextAttribs = ffi.cast("HGLRC (*)(HDC, HGLRC, const int *)", create),
		swapInterval = interval ~= nil and ffi.cast("BOOL (*)(int)", interval) or nil,
	}
	return extensions
end

local CONTEXT_ATTRIBUTES = ffi.new("const int[7]", {
	0x2091, 4, -- WGL_CONTEXT_MAJOR_VERSION_ARB
	0x2092, 5, -- WGL_CONTEXT_MINOR_VERSION_ARB
	0x9126, 1, -- WGL_CONTEXT_PROFILE_MASK_ARB: the core profile
	0,
})

--- The same context as on Linux. Without a version asked for, a driver may answer with one before 4.5.
---@param display user32.HDC # With its pixel format set
---@param sharedCtx Win32Context?
---@return wgl.HGLRC
local function createContext(display, sharedCtx)
	local context = loadExtensions(display).createContextAttribs(display, sharedCtx and sharedCtx.ctx, CONTEXT_ATTRIBUTES)
	if context == nil then
		error("Failed to create an OpenGL 4.5 context: " .. tostring(kernel32.getLastErrorMessage()))
	end
	return context
end

local headlessClassCount = 0

---Register a window class for a headless OpenGL context.
local function registerHeadlessClass()
	headlessClassCount = headlessClassCount + 1
	local className = "Hood_Headless_GL_" .. tostring(headlessClassCount)

	local hInstance = kernel32.getModuleHandle(nil)

	local wc = user32.WndClassEx()
	wc.style = assert(tonumber(bit.bor(user32.CS.HREDRAW, user32.CS.VREDRAW)))
	wc.lpfnWndProc = ffi.cast("void*", user32.defWindowProc)
	wc.hInstance = hInstance
	wc.hCursor = user32.loadCursor(nil, ffi.cast("const char*", user32.IDC.ARROW))
	wc.lpszClassName = className
	wc.hbrBackground = user32.getSysColorBrush(user32.COLOR.WINDOW)

	local atom = user32.registerClass(wc)
	if atom == 0 then
		error("Failed to register headless window class: " .. tostring(kernel32.getLastErrorMessage()))
	end

	return className, hInstance
end

---Create a headless OpenGL context (no visible window).
---@param sharedCtx Win32Context?
function Win32Context.fromHeadless(sharedCtx)
	local className, hInstance = registerHeadlessClass()

	local hwnd = user32.createWindow(
		0,            -- dwExStyle
		className,    -- lpClassName
		"Hood Headless GL", -- lpWindowName
		user32.WS.POPUP, -- dwStyle (hidden popup window)
		0, 0, 1, 1,   -- x, y, width, height
		nil,          -- hWndParent
		nil,          -- hMenu
		ffi.cast("void*", hInstance), -- hInstance
		nil           -- lpParam
	)

	if hwnd == nil then
		error("Failed to create headless window: " .. tostring(kernel32.getLastErrorMessage()))
	end

	local hdc = user32.getDC(hwnd)

	local pfDescriptor = gdi.NewPFD()
	local pf = gdi.choosePixelFormat(hdc, pfDescriptor)
	if pf == 0 then
		user32.destroyWindow(ffi.cast("void*", hwnd))
		error("Failed to choose pixel format: " .. tostring(kernel32.getLastErrorMessage()))
	end

	if gdi.setPixelFormat(hdc, pf, pfDescriptor) == 0 then
		user32.destroyWindow(ffi.cast("void*", hwnd))
		error("Failed to set pixel format: " .. tostring(kernel32.getLastErrorMessage()))
	end

	local ok, hglrc = pcall(createContext, hdc, sharedCtx)
	if not ok then
		user32.destroyWindow(ffi.cast("void*", hwnd))
		error(hglrc, 0)
	end

	return setmetatable({
		display = hdc,
		ctx = hglrc,
		_hwnd = hwnd,
		_class = className,
	}, Win32Context)
end

---@param window winit-win32.Window
---@param sharedCtx Win32Context?
function Win32Context.fromWindow(window, sharedCtx)
	local hdc = user32.getDC(window.hwnd)

	local pfDescriptor = gdi.NewPFD()
	local pf = gdi.choosePixelFormat(hdc, pfDescriptor)
	if pf == 0 then
		error("Failed to choose pixel format: " .. tostring(kernel32.getLastErrorMessage()))
	end

	if gdi.setPixelFormat(hdc, pf, pfDescriptor) == 0 then
		error("Failed to set pixel format: " .. tostring(kernel32.getLastErrorMessage()))
	end

	return setmetatable({ display = hdc, ctx = createContext(hdc, sharedCtx) }, Win32Context)
end

--- Makes it current unless it was the last one that was. A driver takes long to do or even to answer that, and
--- it is asked for with every write. A program that makes a context of its own current has to submit after.
function Win32Context:ensureCurrent()
	if current ~= self then self:makeCurrent() end
end

function Win32Context:makeCurrent()
	current = self
	if not wgl.makeCurrent(self.display --[[@as winapi.wgl.ffi.HDC]], self.ctx) then
		error("Failed to make OpenGL context current: " .. tostring(kernel32.getLastErrorMessage()))
	end
end

function Win32Context:swapBuffers()
	gdi.swapBuffers(ffi.cast("void*", self.display))
end

function Win32Context:setSwapInterval(interval)
	local setInterval = loadExtensions(self.display).swapInterval
	if setInterval then setInterval(interval) end
end

function Win32Context:destroy()
	if current == self then current = nil end
	wgl.deleteContext(self.ctx)

	if self._hwnd then
		user32.destroyWindow(ffi.cast("void*", self._hwnd))
		if self._class then
			user32.unregisterClass(self._class, kernel32.getModuleHandle(nil))
		end
	end
end

return Win32Context
