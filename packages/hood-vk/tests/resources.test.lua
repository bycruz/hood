local ffi = require("ffi")
local test = require("lde-test")
local vk = require("hood-vk")
local vkConversions = require("hood-vk.convert")

local instance = vk.new({ backend = "vulkan", flags = { "headless" } })
local device = instance:requestAdapter({}):requestDevice()
	---@cast device hood-vk.Device

-- ─── Buffer ───────────────────────────────────────────────────────────────────

test.it("buffer: every usage flag creates", function()
	for _, usage in ipairs({ "VERTEX", "INDEX", "UNIFORM", "STORAGE", "COPY_DST", "COPY_SRC",
		"INDIRECT", "MAP_READ" }) do
		local buf = device:createBuffer({ size = 256, usages = { usage } })
		test.equal(type(buf), "table", usage)
		buf:destroy()
	end
end)

test.it("buffer: float round-trip via queue:writeBuffer + getMappedRange", function()
	local N = 8
	local src = ffi.new("float[8]", { 1.5, -2.0, 3.14, 0.0, -1.0, 100.0, 0.001, 42.0 })
	local buf = device:createBuffer({ size = N * ffi.sizeof("float"), usages = { "MAP_READ" } })

	-- A queue write is staged now and executed by the next submission, so waiting idle is what
	-- makes it the gpu's before it is read back.
	device.queue:writeBuffer(buf, ffi.sizeof(src), src)
	device.queue:waitIdle()

	buf:mapAsync()
	local dst = ffi.cast("float*", buf:getMappedRange())
	for i = 0, N - 1 do
		-- Compare via string to avoid direct float == float issues in assertions
		test.equal(tostring(dst[i]), tostring(src[i]))
	end
	buf:unmap()
end)

test.it("buffer: uint32 round-trip via queue:writeBuffer", function()
	local N = 16
	local src = ffi.new("uint32_t[16]")
	for i = 0, N - 1 do src[i] = i * 3 + 7 end

	local buf = device:createBuffer({ size = N * ffi.sizeof("uint32_t"), usages = { "MAP_READ" } })
	device.queue:writeBuffer(buf, ffi.sizeof(src), src)
	device.queue:waitIdle()

	buf:mapAsync()
	local dst = ffi.cast("uint32_t*", buf:getMappedRange())
	for i = 0, N - 1 do
		test.equal(tonumber(dst[i]), tonumber(src[i]))
	end
	buf:unmap()
end)

test.it("buffer: a write that does not fit is rejected", function()
	local buf = device:createBuffer({ size = 256, usages = { "VERTEX", "COPY_DST" } })

	test.errors(function()
		device.queue:writeBuffer(buf, 512, ffi.new("char[512]"))
	end, "hood: buffer write of 512 bytes at offset 0 exceeds the 256 byte buffer [VERTEX, COPY_DST]")

	test.errors(function()
		device.queue:writeBuffer(buf, 128, ffi.new("char[256]"), 192)
	end, "hood: buffer write of 128 bytes at offset 192 exceeds the 256 byte buffer [VERTEX, COPY_DST]")

	test.errors(function()
		device.queue:writeBuffer(buf, 128, ffi.new("char[64]"))
	end, "hood: buffer write of 128 bytes reads past the end of its 64 byte source")
end)

test.it("buffer: exact-fit write still succeeds", function()
	local N = 64
	local src = ffi.new("uint32_t[?]", N)
	for i = 0, N - 1 do src[i] = i * 2 + 1 end

	local size = N * ffi.sizeof("uint32_t")
	local buf = device:createBuffer({ size = size, usages = { "MAP_READ" } })
	device.queue:writeBuffer(buf, size, src)
	device.queue:waitIdle()

	buf:mapAsync()
	local dst = ffi.cast("uint32_t*", buf:getMappedRange())
	test.equal(tonumber(dst[0]), 1)
	test.equal(tonumber(dst[N - 1]), tonumber(src[N - 1]))
	buf:unmap()
end)

test.it("buffer: mapped buffer is writable directly by the CPU", function()
	local N = 32
	local size = N * ffi.sizeof("uint32_t")
	local buf = device:createBuffer({ size = size, usages = { "VERTEX", "COPY_DST" }, mapped = true })

	test.equal(buf.isMapped, true)

	local src = ffi.new("uint32_t[?]", N)
	for i = 0, N - 1 do src[i] = i * 7 + 3 end
	device.queue:writeBuffer(buf, size, src)

	-- No submission and no staging: the bytes are in the buffer's own memory.
	local dst = ffi.cast("uint32_t*", buf:getMappedRange())
	test.equal(tonumber(dst[0]), 3)
	test.equal(tonumber(dst[N - 1]), tonumber(src[N - 1]))
end)

test.it("buffer: a queue write is executed by the next submit", function()
	-- The bytes are staged now but the copy is only recorded, so nothing is in the buffer until
	-- the submission that follows carries the pending writes before its own commands.
	local N = 16
	local size = N * ffi.sizeof("uint32_t")
	local src = ffi.new("uint32_t[?]", N)
	for i = 0, N - 1 do src[i] = 700 + i end

	local buffer = device:createBuffer({ size = size, usages = { "COPY_SRC", "COPY_DST" } })
	device.queue:writeBuffer(buffer, size, src)

	local readback = device:createBuffer({ size = size, usages = { "MAP_READ", "COPY_DST" } })
	local encoder = device:createCommandEncoder()
	encoder:copyBuffer(buffer, readback, size)
	device.queue:submit(encoder:finish())
	device.queue:waitIdle()

	readback:mapAsync()
	local dst = ffi.cast("uint32_t*", readback:getMappedRange())
	test.equal(tonumber(dst[0]), 700)
	test.equal(tonumber(dst[N - 1]), 700 + N - 1)
	readback:unmap()

	buffer:destroy()
	readback:destroy()
end)

test.it("buffer: mapped write is visible to the GPU", function()
	-- A direct CPU write only matters if a later GPU operation sees it, so copy
	-- it with the GPU into a readback buffer instead of trusting the mapping.
	local N = 16
	local size = N * ffi.sizeof("uint32_t")
	local src = ffi.new("uint32_t[?]", N)
	for i = 0, N - 1 do src[i] = 100 + i end

	local mapped = device:createBuffer({ size = size, usages = { "COPY_SRC", "COPY_DST" }, mapped = true })
	device.queue:writeBuffer(mapped, size, src)

	local readback = device:createBuffer({ size = size, usages = { "MAP_READ", "COPY_DST" } })
	local encoder = device:createCommandEncoder()
	encoder:copyBuffer(mapped, readback, size)
	local cmd = encoder:finish()
	device.queue:submit(cmd)
	device.queue:waitIdle()

	readback:mapAsync()
	local dst = ffi.cast("uint32_t*", readback:getMappedRange())
	test.equal(tonumber(dst[0]), 100)
	test.equal(tonumber(dst[N - 1]), 100 + N - 1)
	readback:unmap()
end)

test.it("buffer: two staged writes in one frame do not clobber each other", function()
	-- Both writes land in the same shared staging buffer, so the second one must
	-- not overwrite the first one's bytes before the GPU has copied them out.
	local N = 8
	local size = N * ffi.sizeof("uint32_t")
	local first = device:createBuffer({ size = size, usages = { "MAP_READ", "COPY_DST" } })
	local second = device:createBuffer({ size = size, usages = { "MAP_READ", "COPY_DST" } })

	local a = ffi.new("uint32_t[?]", N)
	local b = ffi.new("uint32_t[?]", N)
	for i = 0, N - 1 do a[i] = 1000 + i; b[i] = 2000 + i end

	local encoder = device:createCommandEncoder()
	encoder:writeBuffer(first, size, a)
	encoder:writeBuffer(second, size, b)
	local cmd = encoder:finish()
	device.queue:submit(cmd)
	device.queue:waitIdle()

	first:mapAsync()
	local da = ffi.cast("uint32_t*", first:getMappedRange())
	second:mapAsync()
	local db = ffi.cast("uint32_t*", second:getMappedRange())
	test.equal(tonumber(da[0]), 1000)
	test.equal(tonumber(da[N - 1]), 1000 + N - 1)
	test.equal(tonumber(db[0]), 2000)
	test.equal(tonumber(db[N - 1]), 2000 + N - 1)
	first:unmap()
	second:unmap()
end)

test.it("buffer: upload bigger than the staging buffer still round-trips", function()
	-- Larger than the starting staging size, so staging has to grow, and the
	-- bytes written before the growth must not be lost.
	local BYTES = 1024 * 1024
	local N = BYTES / ffi.sizeof("uint32_t")
	local src = ffi.new("uint32_t[?]", N)
	for i = 0, N - 1 do src[i] = i % 65521 end

	local dst = device:createBuffer({ size = BYTES, usages = { "MAP_READ", "COPY_DST" } })
	device.queue:writeBuffer(dst, BYTES, src)
	device.queue:waitIdle()

	dst:mapAsync()
	local got = ffi.cast("uint32_t*", dst:getMappedRange())
	test.equal(tonumber(got[0]), 0)
	test.equal(tonumber(got[1]), 1)
	test.equal(tonumber(got[N - 1]), tonumber(src[N - 1]))
	dst:unmap()
end)

-- Host visible memory is a window on most machines -- a resizable BAR is what a large one is --
-- and it can be full of what the window manager and every other program are holding, so a buffer
-- of a size the window has no room for is asked of the memory beside it rather than failing.
test.it("buffer: a mapped buffer larger than the window host memory is allocated", function()
	local megabytes = 64
	local buffer = device:createBuffer({
		size = megabytes * 1024 * 1024,
		usages = { "COPY_SRC" },
		mapped = true,
	})

	test.truthy(buffer.isMapped, "a mapped buffer is one the CPU can write into")

	local pointer = buffer:mappedPointer()
	pointer[0] = 7
	pointer[megabytes * 1024 * 1024 - 1] = 9

	test.equal(tonumber(pointer[0]), 7, "and the whole of it is there to write into")
	test.equal(tonumber(pointer[megabytes * 1024 * 1024 - 1]), 9)

	buffer:destroy()
end)

test.it("buffer: destroy does not error", function()
	local buf = device:createBuffer({ size = 64, usages = { "VERTEX", "COPY_DST" } })
	buf:destroy()
	test.equal(true, true)
end)

-- ─── BindGroupLayout / BindGroup ─────────────────────────────────────────────

test.it("bind group layout: uniform-buffer binding", function()
	local layout = device:createBindGroupLayout({
		{ binding = 0, visibility = { "VERTEX" }, type = "uniform-buffer" },
	})
	test.equal(type(layout), "table")
	layout:destroy()
end)

test.it("bind group layout: storage-buffer binding", function()
	local layout = device:createBindGroupLayout({
		{ binding = 0, visibility = { "COMPUTE" }, type = "storage-buffer" },
	})
	test.equal(type(layout), "table")
	layout:destroy()
end)

test.it("bind group: uniform-buffer binding round-trip", function()
	local layout = device:createBindGroupLayout({
		{ binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer" },
	})
	local buf = device:createBuffer({ size = 64, usages = { "UNIFORM", "COPY_DST" } })
	local group = device:createBindGroup({
		layout = layout,
		entries = {
			{ binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer", buffer = buf },
		},
	})
	test.equal(type(group), "table")
	group:destroy()
	buf:destroy()
	layout:destroy()
end)

-- A layout is not the first group's to free: several groups are made with one, and a
-- destroy that freed it left every other group holding nothing.
test.it("bind group: a layout outlives the groups made with it", function()
	local layout = device:createBindGroupLayout({
		{ binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer" },
	})
	local buf = device:createBuffer({ size = 64, usages = { "UNIFORM", "COPY_DST" } })

	local first = device:createBindGroup({
		layout = layout,
		entries = { { binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer", buffer = buf } },
	})
	local second = device:createBindGroup({
		layout = layout,
		entries = { { binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer", buffer = buf } },
	})

	first:destroy()

	-- Still usable: the second group is made with the layout the first was, and a group
	-- made after both are freed is made with it as well.
	local third = device:createBindGroup({
		layout = layout,
		entries = { { binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer", buffer = buf } },
	})

	test.equal(type(third), "table")

	second:destroy()
	third:destroy()
	buf:destroy()
	layout:destroy()
end)

-- What a pool holds is fixed when it is made, so groups that are dropped have to give their
-- sets back: a screen with a bind group per picture makes hundreds of them.
test.it("bind group: sets are reused once their groups are dropped", function()
	local layout = device:createBindGroupLayout({
		{ binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer" },
	})
	local buf = device:createBuffer({ size = 64, usages = { "UNIFORM", "COPY_DST" } })

	for _ = 1, 2000 do
		local group = device:createBindGroup({
			layout = layout,
			entries = { { binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer", buffer = buf } },
		})

		group:destroy()
	end

	buf:destroy()
	layout:destroy()
end)

-- A screen with a bind group per picture is hundreds of them held at once. How many a pool
-- holds is the driver's to enforce -- this one hands out more than its own maxSets says it has,
-- and a driver that does refuse gets another pool made for it -- so what is checked here is that
-- the sets are handed out and given back without anything falling over.
test.it("bind group: hundreds of groups held at once", function()
	local layout = device:createBindGroupLayout({
		{ binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer" },
	})
	local buf = device:createBuffer({ size = 64, usages = { "UNIFORM", "COPY_DST" } })
	---@type hood-vk.BindGroup[]
	local groups = {}

	for index = 1, 900 do
		groups[index] = device:createBindGroup({
			layout = layout,
			entries = { { binding = 0, visibility = { "VERTEX", "FRAGMENT" }, type = "uniform-buffer", buffer = buf } },
		})
	end

	test.equal(#groups, 900, "nine hundred groups are held at once")

	for _, group in ipairs(groups) do
		group:destroy()
	end

	buf:destroy()
	layout:destroy()
end)

-- A pool that filled up has room again once groups made from it are gone, and that room is what is
-- used before the driver is asked for another pool. The driver here may hand out more sets than a pool
-- says it has, so one that keeps to it stands in.
test.it("bind group: a pool with room again is used before another is made", function()
	---@type { room: number }[]
	local pools = {}
	local stand = setmetatable({
		descriptorPools = {},
		descriptorSetPools = {},
		handle = {
			createDescriptorPool = function(_, info)
				pools[#pools + 1] = { room = info.maxSets }
				return pools[#pools]
			end,
			allocateDescriptorSets = function(_, info)
				local pool = info.descriptorPool
				if pool.room == 0 then error("out of pool memory") end
				pool.room = pool.room - 1
				return { {} }
			end,
			freeDescriptorSets = function(_, pool) pool.room = pool.room + 1 end
		}
	}, getmetatable(device))
	stand.descriptorPool = stand:createDescriptorPool()

	local layout, sets = 0, {}
	while #pools < 3 do sets[#sets + 1] = stand:createDescriptorSet(layout) end
	local first = pools[1]
	for _, set in ipairs(sets) do stand:freeDescriptorSet(set) end
	assert(pools[3]).room = 0
	assert(pools[2]).room = 0

	local set = stand:createDescriptorSet(layout)
	test.equal(#pools, 3, "no pool is made while one has room")
	test.equal(stand.descriptorSetPools[set], first)
end)

-- ─── Command buffer ──────────────────────────────────────────────────────────

-- A command buffer is handed back to the device's pool when it is done with, which is a call on
-- the device: the pool is the device's, and the buffer does not carry which one it came from.
test.it("command buffer: destroy hands it back to the device's pool", function()
	local encoder = device:createCommandEncoder()
	local buffer = encoder:finish()

	buffer:destroy()

	test.equal(true, true)
end)

-- ─── Texture ─────────────────────────────────────────────────────────────────

test.it("texture: colour formats create", function()
	for _, format in ipairs({ "rgba8unorm", "rgba8uint", "bgra8unorm", "bgra8unorm-srgb" }) do
		local tex = device:createTexture({
			extents = { dim = "2d", width = 4, height = 4 },
			format = format,
			usages = { "COPY_SRC" },
		})
		test.equal(type(tex), "table", format)
		tex:destroy()
	end
end)

test.it("texture: depth formats create", function()
	for _, format in ipairs({ "depth16unorm", "depth24plus", "depth32float" }) do
		local tex = device:createTexture({
			extents = { dim = "2d", width = 4, height = 4 },
			format = format,
			usages = { "RENDER_ATTACHMENT" },
		})
		test.equal(type(tex), "table", format)
		tex:destroy()
	end
end)

test.it("texture: createView infers format and aspect from texture", function()
	local tex = device:createTexture({
		extents = { dim = "2d", width = 4, height = 4 },
		format = "rgba8unorm",
		usages = { "TEXTURE_BINDING", "COPY_DST" },
	})
	local view = tex:createView({})
	test.equal(type(view), "table")
end)

test.it("texture: writeTexture + copyTextureToBuffer round-trip", function()
	local W, H = 4, 4
	local tex = device:createTexture({
		extents = { dim = "2d", width = W, height = H },
		format = "rgba8unorm",
		usages = { "COPY_DST", "COPY_SRC", "TEXTURE_BINDING" },
	})

	-- Fill with a recognisable per-byte pattern
	local src = ffi.new("uint8_t[64]")
	for i = 0, 63 do src[i] = i end

	device.queue:writeTexture(tex, { width = W, height = H, bytesPerRow = W * 4 }, src)

	local readback = device:createBuffer({ size = W * H * 4, usages = { "MAP_READ" } })

	local encoder = device:createCommandEncoder()
	encoder:copyTextureToBuffer(
		{ texture = tex },
		{ buffer = readback, bytesPerRow = W * 4 },
		{ width = W, height = H }
	)
	local cmd = encoder:finish()
	device.queue:submit(cmd)
	device.queue:waitIdle()

	readback:mapAsync()
	local dst = ffi.cast("uint8_t*", readback:getMappedRange())
	for i = 0, 63 do
		test.equal(tonumber(dst[i]), i)
	end
	readback:unmap()
end)

test.it("texture: a write of some of the rows leaves the others", function()
	local W, H = 4, 4
	local tex = device:createTexture({
		extents = { dim = "2d", width = W, height = H },
		format = "r8unorm",
		usages = { "COPY_DST", "COPY_SRC", "TEXTURE_BINDING" },
	})
	local src = ffi.new("uint8_t[16]", 7)

	device.queue:writeTexture(tex, { width = W, height = H, bytesPerRow = W, rowLength = W }, src)

	-- The rows are taken from where the offset says they are, as well as put where `y` does.
	for i = 0, 15 do src[i] = 100 + i end
	device.queue:writeTexture(tex, { width = W, height = 2, y = 1, offset = W, bytesPerRow = W, rowLength = W }, src)

	local readback = device:createBuffer({ size = W * H, usages = { "MAP_READ" } })
	local encoder = device:createCommandEncoder()

	encoder:copyTextureToBuffer({ texture = tex }, { buffer = readback, bytesPerRow = W * 4 }, { width = W, height = H })
	device.queue:submit(encoder:finish())
	device.queue:waitIdle()

	local dst = ffi.cast("uint8_t*", readback:getMappedRange())

	for i = 0, 15 do
		test.equal(tonumber(dst[i]), i >= 4 and i < 12 and 100 + i or 7, "byte " .. i)
	end

	readback:unmap()
end)

test.it("command buffer: staging nothing is uploaded from is given back", function()
	local buffer = require("hood-vk.command_buffer").new(device)
	local encoder = require("hood-vk.command_encoder").new(device, buffer)
	local target = device:createBuffer({ size = 64, usages = { "VERTEX", "COPY_DST" } })
	local src = ffi.new("uint8_t[64]")

	encoder:writeBuffer(target, 64, src)
	encoder:finish()
	buffer:reset()
	test.truthy(buffer.stagingBuffer ~= nil, "it is kept for the frame after an upload")

	for _ = 1, 100 do buffer:reset() end
	test.equal(buffer.stagingBuffer, nil, "and not for as long as the buffer lives")

	buffer:destroy()
	target:destroy()
end)

-- An app that stops drawing records nothing more, so what its last uploads were staged through is
-- given back when it says so rather than after so many frames.
test.it("queue: staging is given back when asked", function()
	local target = device:createBuffer({ size = 64, usages = { "VERTEX", "COPY_DST" } })
	device.queue:writeBuffer(target, 64, ffi.new("uint8_t[64]"))
	device.queue:waitIdle()

	local held = 0
	for _, buffer in ipairs(device.queue._buffers) do
		if buffer.stagingBuffer ~= nil then held = held + 1 end
	end
	test.truthy(held > 0, "an upload leaves its staging for the next frame")

	test.equal(device.queue:releaseStaging(), true)
	for _, buffer in ipairs(device.queue._buffers) do test.equal(buffer.stagingBuffer, nil) end

	-- A swapchain's command buffers are its own, and hold what its frames uploaded: all but the one whose
	-- frame is still being drawn.
	local buffers = {}
	for slot = 1, 3 do
		buffers[slot] = require("hood-vk.command_buffer").new(device)
		require("hood-vk.command_encoder").new(device, buffers[slot]):writeBuffer(target, 64, ffi.new("uint8_t[64]"))
		buffers[slot].unsubmitted = slot == 3
	end
	local swapchain = { commandBuffers = buffers, _slotSerial = { 0, math.huge, 0 } } --[[@as hood-vk.Swapchain]]
	device.queue._swapchains[swapchain] = true
	device.queue:releaseStaging()
	device.queue._swapchains[swapchain] = nil
	test.equal(assert(buffers[1]).stagingBuffer, nil)
	test.truthy(assert(buffers[2]).stagingBuffer ~= nil)
	test.truthy(assert(buffers[3]).stagingBuffer ~= nil, "nor the one being recorded into")

	device.queue:writeBuffer(target, 64, ffi.new("uint8_t[64]"))
	device.queue:waitIdle()
	target:destroy()
end)

-- One frame can upload more than a staging buffer holds, and what it filled first is kept beside the
-- bigger one that followed.
test.it("command buffer: giving staging back gives back what it outgrew", function()
	local buffer = require("hood-vk.command_buffer").new(device)
	local encoder = require("hood-vk.command_encoder").new(device, buffer)
	local size = 200 * 1024
	local target = device:createBuffer({ size = size, usages = { "VERTEX", "COPY_DST" } })
	local src = ffi.new("uint8_t[?]", size)

	encoder:writeBuffer(target, size, src)
	local first = assert(buffer.stagingBuffer)
	encoder:writeBuffer(target, size, src)
	test.truthy(buffer.stagingBuffer ~= first)
	encoder:finish()

	buffer:releaseStaging()
	test.equal(first.destroyed, true)
	test.equal(buffer.stagingBuffer, nil)

	buffer:destroy()
	target:destroy()
end)

-- An upload with no frame after it is never submitted by one, and an app that has stopped drawing would
-- hold its staging until it drew again.
test.it("queue: staging of a write no frame carried is given back", function()
	local target = device:createBuffer({ size = 64, usages = { "MAP_READ" } })
	local src = ffi.new("uint8_t[64]")
	src[5] = 42
	device.queue:writeBuffer(target, 64, src)
	local pending = assert(device.queue._pending)

	-- The gpu is given a moment, and nothing else here waits for it.
	local settled = false
	for _ = 1, 1e6 do
		settled = device.queue:releaseStaging()
		if settled then break end
	end
	test.equal(settled, true)
	test.equal(pending.stagingBuffer, nil)
	test.equal(ffi.cast("uint8_t *", target:getMappedRange())[5], 42, "and the write was made")

	target:unmap()
	target:destroy()
end)

test.it("texture: destroy does not error", function()
	local tex = device:createTexture({
		extents = { dim = "2d", width = 4, height = 4 },
		format = "rgba8unorm",
		usages = { "RENDER_ATTACHMENT" },
	})
	tex:destroy()
	test.equal(true, true)
end)

test.it("texture: destroy waits for the submission still reading it", function()
	-- The frame below copies the texture out; the texture is given back before that submission
	-- has finished, so its image and memory may only be freed after the queue says so. A driver
	-- notices a use-after-free here as a lost device rather than an error.
	local W, H = 4, 4
	local tex = device:createTexture({
		extents = { dim = "2d", width = W, height = H },
		format = "rgba8unorm",
		usages = { "COPY_DST", "COPY_SRC", "TEXTURE_BINDING" },
	})

	local src = ffi.new("uint8_t[64]")
	for i = 0, 63 do src[i] = 255 - i end

	device.queue:writeTexture(tex, { width = W, height = H, bytesPerRow = W * 4 }, src)

	local readback = device:createBuffer({ size = W * H * 4, usages = { "MAP_READ" } })
	local encoder = device:createCommandEncoder()
	encoder:copyTextureToBuffer(
		{ texture = tex },
		{ buffer = readback, bytesPerRow = W * 4 },
		{ width = W, height = H }
	)
	device.queue:submit(encoder:finish())

	tex:destroy()
	device.queue:waitIdle()

	readback:mapAsync()
	local dst = ffi.cast("uint8_t*", readback:getMappedRange())
	test.equal(tonumber(dst[0]), 255)
	test.equal(tonumber(dst[63]), 192)
	readback:unmap()

	readback:destroy()
end)

-- ─── Sampler ─────────────────────────────────────────────────────────────────

test.it("sampler: filter and address modes are accepted", function()
	for _, filter in ipairs({ "nearest", "linear" }) do
		for _, address in ipairs({ "clamp-to-edge", "repeat", "mirrored-repeat" }) do
			local s = device:createSampler({
				magFilter = filter, minFilter = filter, mipmapFilter = filter,
				addressModeU = address, addressModeV = address, addressModeW = address,
			})
			test.equal(type(s), "table", filter .. " + " .. address)
			s:destroy()
		end
	end
end)

test.it("sampler: compare op for shadow sampling", function()
	local s = device:createSampler({
		magFilter = "linear", minFilter = "linear",
		mipmapFilter = "nearest",
		addressModeU = "clamp-to-edge",
		addressModeV = "clamp-to-edge",
		addressModeW = "clamp-to-edge",
		compareOp = "less",
	})
	test.equal(type(s), "table")
end)

test.it("sampler: destroy does not error", function()
	local s = device:createSampler({
		magFilter = "nearest", minFilter = "nearest",
		mipmapFilter = "nearest",
		addressModeU = "clamp-to-edge",
		addressModeV = "clamp-to-edge",
		addressModeW = "clamp-to-edge",
	})
	s:destroy()
	test.equal(true, true)
end)

-- ─── Surface format choice ────────────────────────────────────────────────────
--- Which format a swapchain is made in decides how a shader's output is stored: write sRGB-encoded
--- values into an `-srgb` format and the hardware encodes them again, which is the difference
--- between the same app looking right and looking washed out. Drivers disagree about which format
--- to list first, so the choice cannot be left to the driver.

local ffiSurface = function(fmt, colorSpace)
	return { format = fmt, colorSpace = colorSpace or 0 }
end

local vkEnums = require("vkapi.ffi.enums")

test.it("surface format: the default preference is the unorm formats, in order", function()
	test.equal(vkConversions.defaultSurfaceFormats[1], "bgra8unorm")
	test.equal(vkConversions.defaultSurfaceFormats[2], "rgba8unorm")
end)

test.it("surface format: no request never takes an sRGB format, however early it is listed", function()
	-- Mesa's X11 surface lists B8G8R8A8_SRGB before the unorm one; taking it is the washed-out look.
	local formats = { ffiSurface(vkEnums.Format.B8G8R8A8_SRGB),
		ffiSurface(vkEnums.Format.B8G8R8A8_UNORM) }

	local picked = vkConversions.pickSurfaceFormat(formats, nil)
	test.equal(picked.format, vkEnums.Format.B8G8R8A8_UNORM)
end)

test.it("surface format: an sRGB-only surface is refused rather than drawn into", function()
	-- The hardware would encode every value the shaders write a second time; saying so is better
	-- than a window that looks wrong.
	local ok, err = pcall(vkConversions.pickSurfaceFormat,
		{ ffiSurface(vkEnums.Format.B8G8R8A8_SRGB) }, nil)

	test.equal(ok, false)
	test.truthy(tostring(err):match("offers none of the preferred formats"))
end)

test.it("surface format: the preference order decides, not the driver's list order", function()
	local bgra = ffiSurface(vkEnums.Format.B8G8R8A8_UNORM)
	local rgba = ffiSurface(vkEnums.Format.R8G8B8A8_UNORM)

	test.equal(vkConversions.pickSurfaceFormat({ rgba, bgra }, nil).format,
		vkEnums.Format.B8G8R8A8_UNORM)
	test.equal(vkConversions.pickSurfaceFormat({ bgra, rgba }, nil).format,
		vkEnums.Format.B8G8R8A8_UNORM)

	-- The same set, asked for the other way round.
	test.equal(vkConversions.pickSurfaceFormat({ bgra, rgba }, nil,
		{ "rgba8unorm", "bgra8unorm" }).format, vkEnums.Format.R8G8B8A8_UNORM)
end)

test.it("surface format: an sRGB non-linear entry is chosen where a format is listed twice", function()
	local bgra = vkEnums.Format.B8G8R8A8_UNORM
	-- A colour space other than sRGB is not what encoded bytes want to be shown through.
	local formats = { ffiSurface(bgra, 1000104000), ffiSurface(bgra, 0) }

	test.equal(vkConversions.pickSurfaceFormat(formats, nil).colorSpace, 0)
end)

test.it("surface format: a request is honoured wherever it sits in the list", function()
	-- The same set of formats in either order must answer the same thing when asked.
	local linear = vkEnums.Format.B8G8R8A8_UNORM
	local srgb = vkEnums.Format.B8G8R8A8_SRGB

	local first = vkConversions.pickSurfaceFormat({ ffiSurface(linear), ffiSurface(srgb) }, "bgra8unorm-srgb")
	local second = vkConversions.pickSurfaceFormat({ ffiSurface(srgb), ffiSurface(linear) }, "bgra8unorm-srgb")

	test.equal(first.format, srgb)
	test.equal(second.format, srgb)
end)

test.it("surface format: one the surface does not support is refused", function()
	local ok, err = pcall(vkConversions.pickSurfaceFormat,
		{ ffiSurface(vkEnums.Format.B8G8R8A8_UNORM) }, "bgra8unorm-srgb")

	test.equal(ok, false)
	test.truthy(tostring(err):match("Requested surface format not supported"))
end)

test.it("surface format: a surface that supports any format takes the first preference", function()
	-- VK_FORMAT_UNDEFINED alone is the old way of saying any format may be used.
	local picked = vkConversions.pickSurfaceFormat({ ffiSurface(vkEnums.Format.UNDEFINED) }, nil)

	test.equal(picked.format, vkEnums.Format.B8G8R8A8_UNORM)
	test.equal(picked.colorSpace, 0)
end)

test.it("surface format: every format hood names converts and inverts back", function()
	local names = { "rgba8unorm", "rgba8unorm-srgb", "rgba8uint", "bgra8unorm",
		"bgra8unorm-srgb", "depth16unorm", "depth24plus", "depth32float" }

	for _, name in ipairs(names) do
		local vkFormat = vkConversions.textureFormat[name]
		test.truthy(vkFormat, name .. " converts")
		test.equal(vkConversions.from.textureFormat[vkFormat], name,
			name .. " inverts back to itself")
	end
end)
