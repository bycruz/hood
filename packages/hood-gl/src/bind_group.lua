local gl = require("glapi") ---@cast gl gl & hood-gl.GlConstants
local glConversions = require("hood-gl.convert")

local UNIFORM, STORAGE, TEXTURE, SAMPLER, IMAGE = 1, 2, 3, 4, 5
local UNIFORM_BUFFER, SHADER_STORAGE_BUFFER = gl.UNIFORM_BUFFER, gl.SHADER_STORAGE_BUFFER

--- What it binds, as the calls take it: a kind, a unit and a name of OpenGL's for each.
---@class hood-gl.BindGroup: hood.BindGroup
---@field kinds number[]
---@field units number[]
---@field names number[]
---@field images table<number, hood.Binding> # The storage textures, which need more than that
local GLBindGroup = {}
GLBindGroup.__index = GLBindGroup

---@param descriptor hood.BindGroupDescriptor
---@return hood-gl.BindGroup
function GLBindGroup.new(descriptor)
	local layout = descriptor.layout --[[@as { textures: table<number, number[]>? }?]]
	local textures = layout and layout.textures
	local kinds, units, names, images = {}, {}, {}, {}

	---@param kind number
	---@param unit number
	---@param name number
	local function add(kind, unit, name)
		local index = #kinds + 1
		kinds[index], units[index], names[index] = kind, unit, name
	end

	for _, entry in ipairs(descriptor.entries) do
		local unit = entry.binding
		if entry.type == "uniform-buffer" or entry.type == "storage-buffer" or entry.type == "buffer" then
			local buffer = entry.buffer --[[@as hood-gl.Buffer]]
			if entry.type == "uniform-buffer" or entry.type == "buffer" and buffer.isUniform then
				add(UNIFORM, unit, buffer.id)
			elseif entry.type == "storage-buffer" or buffer.isStorage then
				add(STORAGE, unit, buffer.id)
			else
				error("Only uniform or storage buffers are supported in bind groups for now")
			end
		elseif entry.type == "texture" then
			add(TEXTURE, unit, (entry.texture --[[@as hood-gl.TextureView]]):sampled())
		elseif entry.type == "sampler" then
			local sampler = entry.sampler --[[@as hood-gl.Sampler]]
			-- A texture and its sampler are one here. A shader of lusl says which are read together.
			local read = textures and textures[unit]
			if read then
				for _, texture in ipairs(read) do add(SAMPLER, texture, sampler.id) end
			else
				add(SAMPLER, unit, sampler.id)
			end
		elseif entry.type == "storageTexture" then
			add(IMAGE, unit, (entry.texture --[[@as hood-gl.TextureView]]).id --[[@as number]])
			images[#kinds] = entry
		end
	end

	return setmetatable({ kinds = kinds, units = units, names = names, images = images }, GLBindGroup)
end

---@param unit number
---@param name number
---@param entry hood.Binding
local function bindImage(unit, name, entry)
	gl.bindImageTexture(unit, name, 0, entry.layer and 0 or 1, entry.layer or 0, glConversions.storageAccess[entry.access],
		(entry.texture --[[@as hood-gl.TextureView]]).format)
end

--- Binds one of its entries, and answers which one is next. There is no loop here: a short one inside of the
--- loop that runs the commands is what the compiler gives up on.
---@param index number
---@return number? next
---@param self hood-gl.BindGroup
function GLBindGroup:bind(index)
	local kind, unit, name = self.kinds[index], self.units[index], self.names[index]
	if kind == UNIFORM then
		gl.bindBufferBase(UNIFORM_BUFFER, unit, name)
	elseif kind == TEXTURE then
		gl.bindTextureUnit(unit, name)
	elseif kind == SAMPLER then
		gl.bindSampler(unit, name)
	elseif kind == STORAGE then
		gl.bindBufferBase(SHADER_STORAGE_BUFFER, unit, name)
	elseif kind == IMAGE then
		bindImage(unit, name, self.images[index])
	end
	return self.kinds[index + 1] and index + 1
end

--- There is nothing of the driver's to free.
---@param self hood-gl.BindGroup
function GLBindGroup:destroy()
	self.kinds, self.images = {}, {}
end

return GLBindGroup
