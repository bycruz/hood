-- The functions of OpenGL which glapi does not have. Each is looked up when it is first called, since Windows
-- only answers while a context is current.
local ffi = require("ffi")

local getProcAddress = jit.os == "Windows" and require("winapi.wgl").getProcAddress or require("x11api.glx").getProcAddress

-- In the library itself, where `getProcAddress` does not find it on Windows.
ffi.cdef [[void hood_gl_glGenTextures(int count, unsigned int *names) __asm__("glGenTextures");]]
local library = ffi.load(jit.os == "Windows" and "opengl32" or "libGL.so.1")

local TYPES = {
	glColorMaski = "void (*)(unsigned int, unsigned char, unsigned char, unsigned char, unsigned char)",
	glEnablei = "void (*)(unsigned int, unsigned int)",
	glDisablei = "void (*)(unsigned int, unsigned int)",
	glBlendFuncSeparatei = "void (*)(unsigned int, unsigned int, unsigned int, unsigned int, unsigned int)",
	glClearBufferfv = "void (*)(unsigned int, int, const float *)",
	glClearBufferuiv = "void (*)(unsigned int, int, const uint32_t *)",
	glDisableVertexArrayAttrib = "void (*)(unsigned int, unsigned int)",
	glDrawArraysInstancedBaseInstance = "void (*)(unsigned int, int, int, int, unsigned int)",
	glDrawElementsInstancedBaseVertexBaseInstance =
	"void (*)(unsigned int, int, unsigned int, const void *, int, int, unsigned int)",
	glCopyNamedBufferSubData = "void (*)(unsigned int, unsigned int, ptrdiff_t, ptrdiff_t, ptrdiff_t)",
	glNamedFramebufferDrawBuffers = "void (*)(unsigned int, int, const unsigned int *)",
	glTextureView = "void (*)(unsigned int, unsigned int, unsigned int, unsigned int, unsigned int, unsigned int, unsigned int, unsigned int)",
}

---@class hood-gl.Extra
---@field genTexture fun(): number
---@field glColorMaski fun(target: number, r: boolean, g: boolean, b: boolean, a: boolean)
---@field glEnablei fun(what: number, target: number)
---@field glDisablei fun(what: number, target: number)
---@field glBlendFuncSeparatei fun(target: number, source: number, destination: number, sourceAlpha: number, destinationAlpha: number)
---@field glClearBufferfv fun(kind: number, target: number, value: ffi.cdata*)
---@field glClearBufferuiv fun(kind: number, target: number, value: ffi.cdata*)
---@field glDisableVertexArrayAttrib fun(array: number, location: number)
---@field glDrawArraysInstancedBaseInstance fun(mode: number, first: number, count: number, instances: number, firstInstance: number)
---@field glDrawElementsInstancedBaseVertexBaseInstance fun(mode: number, count: number, type: number, indices: ffi.cdata*, instances: number, baseVertex: number, firstInstance: number)
---@field glCopyNamedBufferSubData fun(from: number, into: number, fromOffset: number, intoOffset: number, size: number)
---@field glNamedFramebufferDrawBuffers fun(framebuffer: number, count: number, attachments: ffi.cdata*)
---@field glTextureView fun(view: number, target: number, texture: number, format: number, level: number, levels: number, layer: number, layers: number)
local extra = setmetatable({}, {
	__index = function(self, name)
		local address = getProcAddress(name)
		if address == nil then error("hood: this OpenGL driver has no " .. name .. ", which is in OpenGL 4.5") end
		local found = ffi.cast(TYPES[name], address)
		rawset(self, name, found)
		return found
	end,
})

--- A name for a texture which is a view of another one.
---@return number
function extra.genTexture()
	local name = ffi.new("unsigned int[1]")
	library.hood_gl_glGenTextures(1, name)
	return name[0]
end

return extra
