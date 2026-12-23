local ffi = require("ffi")
local wgpu = require("webgpu")

local C = ffi.C

--- What hood's names are in WebGPU.
local convert = {}

---@type table<hood.TextureFormat, number>
convert.textureFormat = {
	["rgba8unorm"] = C.WGPUTextureFormat_RGBA8Unorm,
	["rgba8unorm-srgb"] = C.WGPUTextureFormat_RGBA8UnormSrgb,
	["rgba8uint"] = C.WGPUTextureFormat_RGBA8Uint,
	["r8unorm"] = C.WGPUTextureFormat_R8Unorm,
	["bgra8unorm"] = C.WGPUTextureFormat_BGRA8Unorm,
	["bgra8unorm-srgb"] = C.WGPUTextureFormat_BGRA8UnormSrgb,
	["depth16unorm"] = C.WGPUTextureFormat_Depth16Unorm,
	["depth24plus"] = C.WGPUTextureFormat_Depth24Plus,
	["depth32float"] = C.WGPUTextureFormat_Depth32Float,
}

--- Bytes a texel takes, for the formats that can be written to and read back.
---@type table<hood.TextureFormat, number>
convert.texelSize = {
	["rgba8unorm"] = 4,
	["rgba8unorm-srgb"] = 4,
	["rgba8uint"] = 4,
	["r8unorm"] = 1,
	["bgra8unorm"] = 4,
	["bgra8unorm-srgb"] = 4,
}

convert.textureUsage = {
	["COPY_SRC"] = wgpu.WGPUTextureUsage_CopySrc,
	["COPY_DST"] = wgpu.WGPUTextureUsage_CopyDst,
	["TEXTURE_BINDING"] = wgpu.WGPUTextureUsage_TextureBinding,
	["STORAGE_BINDING"] = wgpu.WGPUTextureUsage_StorageBinding,
	["RENDER_ATTACHMENT"] = wgpu.WGPUTextureUsage_RenderAttachment,
	-- Not a usage here: a pass that ends does not keep such an attachment, which is the same to a program.
	["TRANSIENT"] = 0,
}

convert.textureDimension = {
	["1d"] = C.WGPUTextureDimension_1D,
	["2d"] = C.WGPUTextureDimension_2D,
	["3d"] = C.WGPUTextureDimension_3D,
}

-- Written with an underscore by programs made for hood-vk, which takes only that.
convert.viewDimension = {
	["1d"] = C.WGPUTextureViewDimension_1D,
	["2d"] = C.WGPUTextureViewDimension_2D,
	["3d"] = C.WGPUTextureViewDimension_3D,
	["cube"] = C.WGPUTextureViewDimension_Cube,
	["2d-array"] = C.WGPUTextureViewDimension_2DArray,
	["2d_array"] = C.WGPUTextureViewDimension_2DArray,
	["cube-array"] = C.WGPUTextureViewDimension_CubeArray,
	["cube_array"] = C.WGPUTextureViewDimension_CubeArray,
}

convert.textureAspect = {
	["all"] = C.WGPUTextureAspect_All,
	["color"] = C.WGPUTextureAspect_All,
	["depth"] = C.WGPUTextureAspect_DepthOnly,
	["stencil"] = C.WGPUTextureAspect_StencilOnly,
}

convert.bufferUsage = {
	["VERTEX"] = wgpu.WGPUBufferUsage_Vertex,
	["INDEX"] = wgpu.WGPUBufferUsage_Index,
	["UNIFORM"] = wgpu.WGPUBufferUsage_Uniform,
	["STORAGE"] = wgpu.WGPUBufferUsage_Storage,
	["INDIRECT"] = wgpu.WGPUBufferUsage_Indirect,
	["COPY_SRC"] = wgpu.WGPUBufferUsage_CopySrc,
	["COPY_DST"] = wgpu.WGPUBufferUsage_CopyDst,
	["MAP_READ"] = 0, -- See `hood-webgpu.buffer`.
}

convert.shaderStage = {
	["VERTEX"] = wgpu.WGPUShaderStage_Vertex,
	["FRAGMENT"] = wgpu.WGPUShaderStage_Fragment,
	["COMPUTE"] = wgpu.WGPUShaderStage_Compute,
}

---@type table<hood.CompareFunction, number>
convert.compareFunction = {
	["never"] = C.WGPUCompareFunction_Never,
	["less"] = C.WGPUCompareFunction_Less,
	["equal"] = C.WGPUCompareFunction_Equal,
	["less-equal"] = C.WGPUCompareFunction_LessEqual,
	["greater"] = C.WGPUCompareFunction_Greater,
	["not-equal"] = C.WGPUCompareFunction_NotEqual,
	["greater-equal"] = C.WGPUCompareFunction_GreaterEqual,
	["always"] = C.WGPUCompareFunction_Always,
}

convert.filterMode = {
	["nearest"] = C.WGPUFilterMode_Nearest,
	["linear"] = C.WGPUFilterMode_Linear,
}

convert.mipmapFilterMode = {
	["nearest"] = C.WGPUMipmapFilterMode_Nearest,
	["linear"] = C.WGPUMipmapFilterMode_Linear,
}

convert.addressMode = {
	["clamp-to-edge"] = C.WGPUAddressMode_ClampToEdge,
	["repeat"] = C.WGPUAddressMode_Repeat,
	["mirrored-repeat"] = C.WGPUAddressMode_MirrorRepeat,
}

convert.indexFormat = {
	["u16"] = C.WGPUIndexFormat_Uint16,
	["u32"] = C.WGPUIndexFormat_Uint32,
}

convert.cullMode = {
	["none"] = C.WGPUCullMode_None,
	["front"] = C.WGPUCullMode_Front,
	["back"] = C.WGPUCullMode_Back,
}

convert.frontFace = {
	["clockwise"] = C.WGPUFrontFace_CW,
	["counter-clockwise"] = C.WGPUFrontFace_CCW,
}

--- Vertex attribute formats by type and size, as in `hood-vk.pipeline`.
local attributeFormats = {
	f32 = { C.WGPUVertexFormat_Float32, C.WGPUVertexFormat_Float32x2, C.WGPUVertexFormat_Float32x3,
		C.WGPUVertexFormat_Float32x4 },
	i32 = { C.WGPUVertexFormat_Sint32, C.WGPUVertexFormat_Sint32x2, C.WGPUVertexFormat_Sint32x3,
		C.WGPUVertexFormat_Sint32x4 },
	u32 = { C.WGPUVertexFormat_Uint32, C.WGPUVertexFormat_Uint32x2, C.WGPUVertexFormat_Uint32x3,
		C.WGPUVertexFormat_Uint32x4 },
	f16 = { C.WGPUVertexFormat_Float16, C.WGPUVertexFormat_Float16x2, nil, C.WGPUVertexFormat_Float16x4 },
	i16 = { C.WGPUVertexFormat_Sint16, C.WGPUVertexFormat_Sint16x2, nil, C.WGPUVertexFormat_Sint16x4 },
	u16 = { C.WGPUVertexFormat_Uint16, C.WGPUVertexFormat_Uint16x2, nil, C.WGPUVertexFormat_Uint16x4 },
	i8 = { C.WGPUVertexFormat_Sint8, C.WGPUVertexFormat_Sint8x2, nil, C.WGPUVertexFormat_Sint8x4 },
	u8 = { C.WGPUVertexFormat_Uint8, C.WGPUVertexFormat_Uint8x2, nil, C.WGPUVertexFormat_Uint8x4 },
}

local normalizedFormats = {
	i16 = { C.WGPUVertexFormat_Snorm16, C.WGPUVertexFormat_Snorm16x2, nil, C.WGPUVertexFormat_Snorm16x4 },
	u16 = { C.WGPUVertexFormat_Unorm16, C.WGPUVertexFormat_Unorm16x2, nil, C.WGPUVertexFormat_Unorm16x4 },
	i8 = { C.WGPUVertexFormat_Snorm8, C.WGPUVertexFormat_Snorm8x2, nil, C.WGPUVertexFormat_Snorm8x4 },
	u8 = { C.WGPUVertexFormat_Unorm8, C.WGPUVertexFormat_Unorm8x2, nil, C.WGPUVertexFormat_Unorm8x4 },
}

local componentSize = { f16 = 2, i16 = 2, u16 = 2, i8 = 1, u8 = 1 }

---@param attribute hood.VertexLayout.Attribute
---@param stride number
---@return number
function convert.attributeFormat(attribute, stride)
	local formats = attribute.normalized and normalizedFormats[attribute.type] or attributeFormats[attribute.type]
	local size = attribute.size
	-- There is no format of three small components. A shader may declare fewer than it is given, so four do
	-- where the fourth is still inside of the vertex.
	if size == 3 and componentSize[attribute.type] and attribute.offset + 4 * componentSize[attribute.type] <= stride then
		size = 4
	end
	local format = formats and formats[size]
	if not format then
		error(string.format("Unsupported vertex attribute: type=%s size=%d normalized=%s",
			attribute.type, attribute.size, tostring(attribute.normalized or false)))
	end
	return format
end

--- Look up a name and say which one it is if there is none.
---@param names table<string, number>
---@param name string
---@param what string
---@return number
function convert.name(names, name, what)
	return names[name] or error("hood: unsupported " .. what .. ": " .. tostring(name), 3)
end

--- The flags of a list of names.
---@param flags table<string, number>
---@param names string[]
---@param what string
---@return number
function convert.flags(flags, names, what)
	local value = 0
	for _, name in ipairs(names) do
		value = bit.bor(value, flags[name] or error("hood: unsupported " .. what .. ": " .. tostring(name), 3))
	end
	return value
end

return convert
