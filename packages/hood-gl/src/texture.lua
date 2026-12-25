local ffi = require("ffi")

local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants
local layout = require("hood-core.layout")
local glConversions = require("hood-gl.convert")
local GLTextureView = require("hood-gl.texture_view")

---@class hood-gl.Texture
---@field framebuffer number
---@field id number? # if nil, it is the backbuffer (default framebuffer)
---@field context hood-gl.Context? # only present if id is nil
---@field descriptor hood.TextureDescriptor
---@field format hood.TextureFormat
---@field destroyed boolean?
---@field framebuffers table<hood-gl.State, hood-gl.Framebuffer>? # The last one with it as the first attachment
local GLTexture = {}
GLTexture.__index = GLTexture

---@param device hood-gl.Device
---@param descriptor hood.TextureDescriptor
function GLTexture.new(device, descriptor)
	local levels = descriptor.mipLevelCount or 1
	local extents = descriptor.extents
	local format = assert(glConversions.internalTextureFormat[descriptor.format], "Unsupported texture format")

	local id ---@type number
	if extents.dim == "1d" then
		local type = extents.count and gl.TEXTURE_1D_ARRAY or gl.TEXTURE_1D
		id = gl.createTextures(type, 1)[1]

		if extents.count then
			gl.textureStorage2D(id, levels, format, extents.width, extents.count)
		else
			gl.textureStorage1D(id, levels, format, extents.width)
		end
	elseif extents.dim == "2d" then
		local type = extents.count and gl.TEXTURE_2D_ARRAY or gl.TEXTURE_2D
		id = gl.createTextures(type, 1)[1]

		if extents.count then
			gl.textureStorage3D(id, levels, format, extents.width, extents.height, extents.count)
		else
			gl.textureStorage2D(id, levels, format, extents.width, extents.height)
		end
	elseif descriptor.extents.dim == "3d" then
		id = gl.createTextures(gl.TEXTURE_3D, 1)[1]
		gl.textureStorage3D(id, levels, format, extents.width, extents.height, extents.depth)
	else
		error("Unsupported texture extents")
	end

	return setmetatable({ framebuffer = 0, id = id, format = format, descriptor = descriptor }, GLTexture)
end

---@param desc hood.TextureWriteDescriptor
---@param data ffi.cdata*
---@param self hood-gl.Texture
function GLTexture:writeData(desc, data)
	local extents = self.descriptor.extents
	local mip = desc.mip or 0
	local layer = desc.layer or 0

	local format = assert(glConversions.textureFormat[self.descriptor.format], "Unsupported texture format")
	local type = assert(glConversions.textureType[self.descriptor.format], "Unsupported texture format")

	data = ffi.cast("const uint8_t *", data) + (desc.offset or 0)
	local rowsPerImage = desc.rowsPerImage

	local width = desc.width or extents.width
	local height = desc.height or extents.height
	local depth = desc.depth or extents.depth
	local _, rowTexels = layout.rows(self.descriptor.format, width, desc.bytesPerRow, desc.rowLength)

	gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1)
	gl.pixelStorei(gl.UNPACK_IMAGE_HEIGHT, rowsPerImage or 0)
	gl.pixelStorei(gl.UNPACK_ROW_LENGTH, rowTexels)

	if extents.dim == "1d" then
		if extents.count then
			gl.textureSubImage2D(self.id, mip, 0, layer, width, 1, format, type, data)
		else
			gl.textureSubImage1D(self.id, mip, 0, width, format, type, data)
		end
	elseif extents.dim == "2d" then
		if extents.count then
			gl.textureSubImage3D(self.id, mip, 0, desc.y or 0, layer, width, height, 1, format, type, data)
		else
			gl.textureSubImage2D(self.id, mip, 0, desc.y or 0, width, height, format, type, data)
		end
	elseif extents.dim == "3d" then
		gl.textureSubImage3D(self.id, mip, 0, 0, 0, width, height, depth, format, type, data)
	else
		error("Unsupported texture extents")
	end

	gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4)
	gl.pixelStorei(gl.UNPACK_IMAGE_HEIGHT, 0)
	gl.pixelStorei(gl.UNPACK_ROW_LENGTH, 0)
end

--- The default framebuffer of a window's context, which is what a swapchain draws into. It is
--- not a texture of the driver's: there is no name to free and the window owns the pixels.
---@param context hood-gl.Context
function GLTexture.forContextViewport(context)
	return setmetatable({ framebuffer = 0, id = nil, context = context }, GLTexture)
end

---@param self hood-gl.Texture
function GLTexture:destroy()
	-- A backbuffer has no name of its own: the window's context owns it.
	if self.id then
		self.destroyed = true
		gl.deleteTextures({ self.id })
	end
end

---@param descriptor hood.TextureViewDescriptor
function GLTexture:createView(descriptor)
	return GLTextureView.new(self, descriptor)
end

---@param self hood-gl.Texture
function GLTexture:__tostring()
	if self.context then
		return "GLBackbuffer(" .. tostring(self.context) .. ")"
	end

	return "GLTexture(" .. tostring(self.id) .. ")"
end

return GLTexture
