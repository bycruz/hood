local ffi = require("ffi")

local glx = require("x11api.glx") ---@cast glx glx & hood-gl.GlxExtras
local x11 = require("x11api")

ffi.cdef [[void *hood_gl_dlopen(const char *path, int flags) __asm__("dlopen");]]

---@class hood-gl.Libc
---@field hood_gl_dlopen fun(path: string, flags: number): ffi.cdata*
local libc = ffi.C --[[@as hood-gl.Libc]]

-- RTLD_LAZY. LuaJIT unloads its libraries when it closes, and Mesa's driver would go with this one while
-- its threads still run, which crashes a program as it exits. This reference is never given back.
libc.hood_gl_dlopen("libGL.so.1", 0x1)

local current ---@type X11Context? # The last one made current

--- @class X11Context
--- @field display XDisplay
--- @field window winit.Window
--- @field ctx userdata
local X11Context = {}
X11Context.__index = X11Context

---@param display XDisplay
---@param sharedCtx X11Context?
---@param window winit-x11.Window?
function X11Context.new(display, sharedCtx, window)
	local screen = x11.defaultScreen(display)

	local fbConfig = glx.chooseFBConfig(display, screen, {
		glx.RENDER_TYPE,
		glx.RGBA_BIT,
		glx.DRAWABLE_TYPE,
		glx.WINDOW_BIT,
		glx.DOUBLEBUFFER,
		1,
		glx.DEPTH_SIZE,
		24,
	})
	if not fbConfig then
		error("Failed to choose FBConfig")
	end

	-- 4.5 for clip control and texture readback. An older context takes neither, and drawing into
	-- a texture comes out in the wrong rows rather than failing.
	local ctx = glx.createContextAttribsARB(display, fbConfig, sharedCtx and sharedCtx.ctx, 1, {
		glx.CONTEXT_MAJOR_VERSION_ARB,
		4,
		glx.CONTEXT_MINOR_VERSION_ARB,
		5,
		glx.CONTEXT_PROFILE_MASK_ARB,
		glx.CONTEXT_CORE_PROFILE_BIT_ARB,
	})
	if not ctx then
		error("Failed to create GLX context with attributes")
	end

	return setmetatable({ ctx = ctx, display = display, window = window }, X11Context)
end

---@param sharedCtx X11Context?
function X11Context.fromHeadless(sharedCtx)
	local display = x11.openDisplay(nil)
	if display == nil then error("hood-gl: there is no X display to make an OpenGL context on") end

	return X11Context.new(display, sharedCtx)
end

---@param window winit-x11.Window
---@param sharedCtx X11Context?
function X11Context.fromWindow(window, sharedCtx)
	return X11Context.new(window.display, sharedCtx, window)
end

--- Makes it current unless it was the last one that was. A driver takes long to do or even to answer that, and
--- it is asked for with every write. A program that makes a context of its own current has to submit after.
function X11Context:ensureCurrent()
	if current ~= self then self:makeCurrent() end
end

---@return boolean # true on success, false on failure
function X11Context:makeCurrent()
	current = self
	if self.window then
		return glx.makeCurrent(self.display, self.window.id, self.ctx) ~= 0
	end

	return glx.makeContextCurrent(self.display, 0, 0, self.ctx) ~= 0
end

function X11Context:swapBuffers()
	if self.window then
		glx.swapBuffers(self.display, self.window.id)
	end
end

---@param interval number
function X11Context:setSwapInterval(interval)
	if glx.swapIntervalEXT then
		glx.swapIntervalEXT(self.display --[[@as XDisplay]], self.window.id --[[@as number]], interval --[[@as number]])
	end
end

function X11Context:destroy()
	if current == self then current = nil end
	glx.destroyContext(self.display, self.ctx)
end

return X11Context
