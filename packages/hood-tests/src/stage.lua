--- What the scenes draw with: a device of any backend, and short ways to make things with it.

local ffi = require("ffi")
local hood = require("hood")

---@class hood-tests.Stage
---@field backend hood.InstanceBackend
---@field device hood.Device
---@field queue hood.Queue
local Stage = {}
Stage.__index = Stage

local SIZE = 16
Stage.SIZE = SIZE

--- Rows of a copy to a buffer are this far apart in WebGPU.
local ROW = 256

---@param backend hood.InstanceBackend
---@return hood-tests.Stage
function Stage.new(backend)
	local instance = hood.Instance.new({ backend = backend, flags = { "headless" } })
	local adapter, message = instance:requestAdapter({})
	local device = assert(adapter, message):requestDevice()
	return setmetatable({ backend = backend, device = device, queue = device.queue }, Stage)
end

---@param usages hood.BufferUsage[]
---@param data ffi.cdata*
---@return hood.Buffer
function Stage:buffer(usages, data)
	local size = ffi.sizeof(data)
	usages[#usages + 1] = "COPY_DST"
	local buffer = self.device:createBuffer({ size = size, usages = usages })
	self.queue:writeBuffer(buffer, size, data)
	return buffer
end

---@param ... number
---@return hood.Buffer
function Stage:floats(...)
	return self:buffer({ "VERTEX" }, ffi.new("float[?]", select("#", ...), ...))
end

---@param options { format: hood.TextureFormat?, size: number?, width: number?, height: number?, count: number?, mips: number?, usages: hood.TextureUsage[]? }?
---@return hood.Texture
function Stage:texture(options)
	options = options or {}
	return self.device:createTexture({
		extents = { dim = "2d", width = options.width or options.size or SIZE, height = options.height or options.size or SIZE, count = options.count },
		format = options.format or "rgba8unorm",
		mipLevelCount = options.mips,
		usages = options.usages or { "RENDER_ATTACHMENT", "COPY_SRC", "TEXTURE_BINDING" },
	})
end

---@param filter hood.FilterMode?
---@param address hood.AddressMode?
---@param mips hood.FilterMode?
---@return hood.Sampler
function Stage:sampler(filter, address, mips)
	filter, address = filter or "nearest", address or "clamp-to-edge"
	return self.device:createSampler({ addressModeU = address, addressModeV = address, addressModeW = address,
		magFilter = filter, minFilter = filter, mipmapFilter = mips or "nearest" })
end

--- The layout and the bind group of a shader, with what it reads by name.
---@param shader hood.ShaderSource
---@param resources table<string, hood.Buffer|hood.TextureView|hood.Sampler>
---@return hood.BindGroupLayout
---@return hood.BindGroup
function Stage:bind(shader, resources)
	local layout = self.device:createBindGroupLayout(shader)
	local entries = {}
	for index, binding in ipairs(shader:layout()) do
		local entry = { type = binding.type, binding = binding.binding, visibility = binding.visibility, access = "WRITE_ONLY" }
		local kind = binding.type:match("buffer") or binding.type:match("sampler") or "texture"
		entry[kind] = assert(resources[binding.name], binding.name)
		entries[index] = entry
	end
	return layout, self.device:createBindGroup({ layout = layout, entries = entries })
end

---@param shader hood.ShaderSource
---@param options { layout: hood.BindGroupLayout?, buffers: hood.VertexLayout[]?, targets: hood.ColorTargetState[]?, target: table?, depth: hood.DepthStencilState?, primitive: hood.PrimitiveState? }?
---@return hood.Pipeline
function Stage:pipeline(shader, options)
	options = options or {}
	local target = options.target or {}
	target.format = target.format or "rgba8unorm"
	return self.device:createPipeline({
		layout = options.layout or self.device:createBindGroupLayout({}),
		vertex = { module = shader, buffers = options.buffers or {} },
		fragment = { module = shader, targets = options.targets or { target } },
		depthStencil = options.depth,
		primitive = options.primitive,
	})
end

--- A pass over views, black and see-through unless it is told what to begin with.
---@param encoder hood.CommandEncoder
---@param views hood.TextureView[]
---@param draw fun(encoder: hood.CommandEncoder)
---@param options { ops: hood.LoadOp[]?, depth: hood.TextureView?, clearDepth: number?, size: number? }?
function Stage:pass(encoder, views, draw, options)
	options = options or {}
	local attachments = {}
	for index, view in ipairs(views) do
		attachments[index] = { texture = view, op = options.ops and options.ops[index] or { type = "clear", color = { r = 0, g = 0, b = 0, a = 0 } } }
	end
	encoder:beginRendering({
		colorAttachments = attachments,
		depthStencilAttachment = options.depth and { texture = options.depth, op = { type = "clear", depth = options.clearDepth or 1 } } or nil,
	})
	draw(encoder)
	encoder:endRendering()
end

--- The bytes of a texture, without the room between its rows.
---@param texture hood.Texture
---@param options { width: number?, height: number?, layer: number?, mip: number?, texel: number? }?
---@return string
function Stage:read(texture, options)
	options = options or {}
	local width, height, texel = options.width or SIZE, options.height or SIZE, options.texel or 4
	local buffer = self.device:createBuffer({ size = ROW * height, usages = { "MAP_READ" } })
	local encoder = self.device:createCommandEncoder()
	encoder:copyTextureToBuffer({ texture = texture, mipLevel = options.mip, origin = { z = options.layer or 0 } },
		{ buffer = buffer, bytesPerRow = ROW }, { width = width, height = height })
	self.queue:submit(encoder:finish())
	self.queue:waitIdle()

	buffer:mapAsync()
	local from = ffi.cast("const uint8_t *", buffer:getMappedRange())
	local rows = {}
	for row = 0, height - 1 do rows[row + 1] = ffi.string(from + row * ROW, width * texel) end
	buffer:unmap()
	buffer:destroy()
	return table.concat(rows)
end

--- The bytes of a buffer made with MAP_READ.
---@param buffer hood.Buffer
---@param size number
---@return string
function Stage:readBuffer(buffer, size)
	self.queue:waitIdle()
	buffer:mapAsync()
	local bytes = ffi.string(buffer:getMappedRange(), size)
	buffer:unmap()
	return bytes
end

--- One pass over a new texture, and what it left there.
---@param draw fun(encoder: hood.CommandEncoder)
---@param options { format: hood.TextureFormat?, op: hood.LoadOp?, depth: hood.TextureView?, clearDepth: number? }?
---@return string
function Stage:picture(draw, options)
	options = options or {}
	local target = self:texture({ format = options.format })
	local encoder = self.device:createCommandEncoder()
	self:pass(encoder, { target:createView({}) }, function(recorder)
		recorder:setViewport(0, 0, SIZE, SIZE)
		draw(recorder)
	end, { ops = options.op and { options.op }, depth = options.depth, clearDepth = options.clearDepth })
	self.queue:submit(encoder:finish())
	return self:read(target)
end

return Stage
