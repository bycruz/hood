local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants
local extra = require("hood-gl.extra")

---@type table<string, number>
local TARGETS = {
	["1d"] = gl.TEXTURE_1D,
	["2d"] = gl.TEXTURE_2D,
	["3d"] = gl.TEXTURE_3D,
	["1d-array"] = gl.TEXTURE_1D_ARRAY,
	["2d-array"] = gl.TEXTURE_2D_ARRAY,
	["cube"] = 0x8513, -- GL_TEXTURE_CUBE_MAP
	["cube-array"] = 0x9009, -- GL_TEXTURE_CUBE_MAP_ARRAY
}

---@class hood-gl.TextureView
---@field texture hood-gl.Texture
---@field id number?           # same as texture.id (nil for backbuffer)
---@field context hood-gl.Context?
---@field framebuffer number
---@field format number?
---@field descriptor hood.TextureDescriptor?
---@field baseMipLevel integer
---@field levelCount integer
---@field baseArrayLayer integer
---@field layerCount integer?
---@field dimension string
---@field own number? # The texture of the driver's which is this view, where it is not all of the texture
local GLTextureView = {}
GLTextureView.__index = GLTextureView

---@param texture hood-gl.Texture
---@param descriptor hood.TextureViewDescriptor
function GLTextureView.new(texture, descriptor)
	descriptor = descriptor or {}
	local mipLevelCount = texture.descriptor and texture.descriptor.mipLevelCount or 1
	local extents = texture.descriptor and texture.descriptor.extents
	local whole = extents and extents.dim .. (extents.count and "-array" or "") or "2d"
	return setmetatable({
		texture = texture,
		id = texture.id,
		context = texture.context,
		framebuffer = texture.framebuffer,
		format = texture.format,
		descriptor = texture.descriptor,
		baseMipLevel = descriptor.baseMipLevel or 0,
		levelCount = descriptor.levelCount or mipLevelCount - (descriptor.baseMipLevel or 0),
		baseArrayLayer = descriptor.baseArrayLayer or 0,
		layerCount = descriptor.layerCount,
		dimension = descriptor.dimension and descriptor.dimension:gsub("_", "-") or whole,
		whole = whole,
	}, GLTextureView)
end

--- What a shader reads the view through: the texture, or an object of its own for a part of it.
---@return number
function GLTextureView:sampled()
	if self.own then return self.own end

	local descriptor = self.descriptor --[[@as hood.TextureDescriptor]]
	local layers = descriptor.extents.dim ~= "3d" and descriptor.extents.count or 1
	local count = self.layerCount
	if not count then
		count = self.dimension == "cube" and 6 or self.dimension:find("array", 1, true) and layers - self.baseArrayLayer or 1
	end

	if self.dimension == self.whole and self.baseMipLevel == 0 and self.levelCount == (descriptor.mipLevelCount or 1)
		and self.baseArrayLayer == 0 and count == layers then
		self.own = self.id
	else
		self.own = extra.genTexture()
		extra.glTextureView(self.own, TARGETS[self.dimension], self.id, self.format --[[@as number]], self.baseMipLevel,
			self.levelCount, self.baseArrayLayer, count)
	end
	return self.own --[[@as number]]
end

---@param self hood-gl.TextureView
function GLTextureView:destroy()
	if self.own and self.own ~= self.id then gl.deleteTextures({ self.own }) end
	self.own = nil
	self.texture = nil --[[@as hood-gl.Texture]]
end

return GLTextureView
