local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants

local glConversions = {}

--- This is what is used for the stored data
---@type table<hood.TextureFormat, number>
glConversions.internalTextureFormat = {
	["rgba8unorm"] = gl.InternalFormat.Rgba8,
	["r8unorm"] = gl.InternalFormat.R8,
	["rgba8unorm-srgb"] = 0x8C43, -- GL_SRGB8_ALPHA8
	["rgba8uint"] = 0x8D7C, -- GL_RGBA8UI
	-- Which channel is first only shows where bytes go in or out.
	["bgra8unorm"] = gl.InternalFormat.Rgba8,
	["bgra8unorm-srgb"] = 0x8C43,
	["depth16unorm"] = 0x81A5, -- GL_DEPTH_COMPONENT16
	["depth24plus"] = gl.InternalFormat.DepthComponent24,
	["depth32float"] = 0x8CAC, -- GL_DEPTH_COMPONENT32F
}

--- This is whats used to access the data
---@type table<hood.TextureFormat, number>
glConversions.textureFormat = {
	["rgba8unorm"] = gl.PixelFormat.Rgba,
	["r8unorm"] = gl.PixelFormat.Red,
	["rgba8unorm-srgb"] = gl.PixelFormat.Rgba,
	["rgba8uint"] = 0x8D99, -- GL_RGBA_INTEGER
	["bgra8unorm"] = 0x80E1, -- GL_BGRA
	["bgra8unorm-srgb"] = 0x80E1,
}

--- Gets texture type by format
---@type table<hood.TextureFormat, number>
glConversions.textureType = {
	["rgba8unorm"] = gl.DataType.UnsignedByte,
	["r8unorm"] = gl.DataType.UnsignedByte,
	["rgba8unorm-srgb"] = gl.DataType.UnsignedByte,
	["rgba8uint"] = gl.DataType.UnsignedByte,
	["bgra8unorm"] = gl.DataType.UnsignedByte,
	["bgra8unorm-srgb"] = gl.DataType.UnsignedByte,
}

---@type table<hood.IndexFormat, number>
glConversions.indexFormat = {
	["u16"] = gl.DataType.UnsignedShort,
	["u32"] = gl.DataType.UnsignedInt,
}

---@type table<hood.StorageAccess, number>
glConversions.storageAccess = {
	["READ_ONLY"] = gl.BufferAccess.ReadOnly,
	["WRITE_ONLY"] = gl.BufferAccess.WriteOnly,
	["READ_WRITE"] = gl.BufferAccess.ReadWrite,
}

---@type table<hood.AddressMode, number>
glConversions.addressMode = {
	["clamp-to-edge"] = gl.TextureWrap.ClampToEdge,
	["repeat"] = gl.TextureWrap.Repeat,
	["mirrored-repeat"] = gl.TextureWrap.MirroredRepeat,
}

---@type table<hood.FilterMode, number>
glConversions.filterMode = {
	["nearest"] = gl.TextureFilter.Nearest,
	["linear"] = gl.TextureFilter.Linear,
}

--- How a texture is made smaller, by the filter in a level and the one between levels.
---@type table<hood.FilterMode, table<hood.FilterMode, number>>
glConversions.minFilter = {
	["nearest"] = { ["nearest"] = 0x2700, ["linear"] = 0x2702 }, -- GL_NEAREST_MIPMAP_NEAREST, GL_NEAREST_MIPMAP_LINEAR
	["linear"] = { ["nearest"] = 0x2701, ["linear"] = 0x2703 }, -- GL_LINEAR_MIPMAP_NEAREST, GL_LINEAR_MIPMAP_LINEAR
}

---@type table<hood.CompareFunction, number>
glConversions.compareFunction = {
	["never"] = gl.CompareFunc.Never,
	["less"] = gl.CompareFunc.Less,
	["equal"] = gl.CompareFunc.Equal,
	["less-equal"] = gl.CompareFunc.LessEqual,
	["greater"] = gl.CompareFunc.Greater,
	["not-equal"] = gl.CompareFunc.NotEqual,
	["greater-equal"] = gl.CompareFunc.GreaterEqual,
	["always"] = gl.CompareFunc.Always
}

---@type table<hood.CullMode, number>
glConversions.cullMode = {
	["front"] = gl.CullMode.Front,
	["back"] = gl.CullMode.Back,
}

---@type table<hood.FrontFace, number>
glConversions.frontFace = {
	["clockwise"] = gl.FrontFace.Cw,
	["counter-clockwise"] = gl.FrontFace.Ccw,
}

return glConversions
