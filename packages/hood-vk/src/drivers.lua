-- Which Vulkan drivers a machine needs, so that the others are not loaded.
--
-- The loader opens every driver that is installed, and a Linux desktop has one for each GPU there is:
-- a dozen libraries, and the compiler they share, in the memory of a process that draws with one of
-- them. Which GPUs the machine has is in sysfs, so the loader is told to open theirs and no others.
--
-- It is a guess about files that belong to the system, so it is only made where all of it is known,
-- and what it comes to is checked: see `VKInstance.new`, which opens every driver after all where a
-- GPU the machine has is not among the devices.
local ffi = require("ffi")

local drivers = {}

--- The manifests of a vendor's drivers, by the vendor its GPUs say they are, as the names Mesa, the
--- vendors and the distributions give them.
local MANIFESTS = {
	["0x10de"] = "nvidia*,nouveau*",
	["0x1002"] = "radeon*,amd*",
	["0x8086"] = "intel*",
}

--- What says which drivers to load already, which is the person running the app or their distribution.
local OVERRIDES = { "VK_DRIVER_FILES", "VK_ICD_FILENAMES", "VK_ADD_DRIVER_FILES", "VK_LOADER_DRIVERS_SELECT",
	"VK_LOADER_DRIVERS_DISABLE" }

-- The render nodes the kernel hands out: from 128, one a GPU.
local FIRST_NODE, LAST_NODE = 128, 191

---@param path string
---@return string?
local function firstLine(path)
	local file = io.open(path, "r")
	if file == nil then return nil end

	local line = file:read("*l")
	file:close()

	return line
end

--- The drivers of the GPUs this machine has, as the loader takes them, and how many GPUs that is:
--- nothing where any of it is not known, and every driver is to be loaded.
---@param read (fun(path: string): string?)? # The first line of a file, for a test to stand in for
---@param getenv (fun(name: string): string?)?
---@return string? globs
---@return number gpus
function drivers.wanted(read, getenv)
	read, getenv = read or firstLine, getenv or os.getenv

	for _, name in ipairs(OVERRIDES) do
		if getenv(name) ~= nil then return nil, 0 end
	end

	local vendors, globs, gpus = {}, {}, 0

	---@param vendor string
	local function add(vendor)
		if not vendors[vendor] then
			vendors[vendor] = true
			globs[#globs + 1] = MANIFESTS[vendor]
		end
	end

	for node = FIRST_NODE, LAST_NODE do
		local device = "/sys/class/drm/renderD" .. node .. "/device/"

		-- A GPU that is not on a PCI bus -- a phone's, a board's -- names no vendor, and one whose
		-- vendor is not above has a driver this does not know the name of.
		if read(device .. "uevent") ~= nil then
			local vendor = read(device .. "vendor")
			if vendor == nil or MANIFESTS[vendor] == nil then return nil, 0 end

			add(vendor)
			gpus = gpus + 1
		end
	end

	-- NVIDIA's own driver has a render node only where its modesetting is on.
	if not vendors["0x10de"] and read("/proc/driver/nvidia/version") ~= nil then
		add("0x10de")
		gpus = gpus + 1
	end

	if gpus == 0 then return nil, 0 end

	return table.concat(globs, ","), gpus
end

local declared = false

--- Calls `make` with the loader told to open these drivers alone. The variable is the process's, and
--- so what it starts would have it too: it is taken back once the drivers are open.
---@generic T
---@param globs string
---@param make fun(): T
---@return boolean ok
---@return T
function drivers.with(globs, make)
	if not declared then
		ffi.cdef [[
			int setenv(const char *name, const char *value, int overwrite);
			int unsetenv(const char *name);
		]]
		declared = true
	end

	ffi.C.setenv("VK_LOADER_DRIVERS_SELECT", globs, 1)
	local ok, made = pcall(make)
	ffi.C.unsetenv("VK_LOADER_DRIVERS_SELECT")

	return ok, made
end

-- The libraries a driver compiles shaders with, as their files are called. What they run and read is tens
-- of megabytes, all of it done with once an app's pipelines are made.
local COMPILERS = { "/libnvidia-gpucomp.so", "/libnvidia-glvkspirv.so", "/libLLVM" }

local PAGE = 4096

-- In an entry of /proc/self/pagemap, by its upper half: the page is in memory, and it is the file's own
-- rather than a copy this process has written to.
local PRESENT, OF_FILE = 0x80000000, 0x20000000

---@class hood-vk.Libc
---@field hood_open fun(path: string, flags: number): number
---@field hood_pread fun(file: number, into: ffi.cdata*, size: number, at: number): number
---@field hood_close fun(file: number): number
---@field hood_madvise fun(address: ffi.cdata*, length: number, advice: number): number
---@field hood_dlopen fun(path: string, flags: number): ffi.cdata*
---@field hood_dlclose fun(library: ffi.cdata*): number
---@type hood-vk.Libc?
local libc = nil

-- RTLD_LAZY and RTLD_NOLOAD: one more reference to a library that is loaded, and nothing for one that is not.
local HELD = 0x5

---@return hood-vk.Libc
local function declareLibc()
	if libc ~= nil then return libc end

	ffi.cdef [[
		int hood_open(const char *path, int flags) __asm__("open");
		ssize_t hood_pread(int file, void *into, size_t size, long at) __asm__("pread");
		int hood_close(int file) __asm__("close");
		int hood_madvise(void *address, size_t length, int advice) __asm__("madvise");
		void *hood_dlopen(const char *path, int flags) __asm__("dlopen");
		int hood_dlclose(void *library) __asm__("dlclose");
	]]
	local C = ffi.C --[[@as hood-vk.Libc]]
	libc = C

	return C
end

--- Whether every page of a mapping that is in memory is the file's own. A page this process has written
--- to is not one to let go of: what was written would go with it.
---@param C hood-vk.Libc
---@param pagemap number # /proc/self/pagemap, open
---@param from number
---@param to number
---@param entries ffi.cdata*
---@param room number # How many entries fit
---@return boolean
local function untouched(C, pagemap, from, to, entries, room)
	local words = ffi.cast("uint32_t *", entries)
	local page, last = from / PAGE, to / PAGE

	while page < last do
		local count = math.min(room, last - page)
		if tonumber(C.hood_pread(pagemap, entries, count * 8, page * 8)) ~= count * 8 then return false end

		for index = 0, count - 1 do
			local flags = words[index * 2 + 1]
			if bit.band(flags, PRESENT) ~= 0 and bit.band(flags, OF_FILE) == 0 then return false end
		end

		page = page + count
	end

	return true
end

--- The read-only mappings of the files these names are part of.
---@param names string[]
---@return { from: number, to: number, path: string }[]
local function mapped(names)
	local found = {}
	local maps = io.open("/proc/self/maps", "r")
	if maps == nil then return found end

	for line in maps:lines() do
		for _, name in ipairs(names) do
			if line:find(name, 1, true) ~= nil then
				local first, last, path = line:match("^(%x+)%-(%x+) r%-[x-]p %x+ %S+ %d+%s+(/.*)$")

				if first ~= nil and last ~= nil and path ~= nil then
					found[#found + 1] = { from = tonumber(first, 16) or 0, to = tonumber(last, 16) or 0, path = path }
				end

				break
			end
		end
	end

	maps:close()

	return found
end

--- Takes the driver's shader compiler out of this process's memory, once every pipeline is made. Its
--- code and tables are read back from the file, a page at a time, if another ever is: what is let go of
--- is the mapping of pages the system has in its file cache, so it is the system that has them to spare.
---
--- Each library is held loaded while it is looked at: one the driver unloaded on a thread of its own
--- between the list of mappings being read and the pages being dropped would leave its addresses to
--- whatever was mapped there next.
---
--- Only where the libraries are known by name and nothing has been written to what is let go of. Linux
--- alone says which of its pages are which.
---@param names string[]? # Parts of the files' paths, for a test
---@return number bytes # How much address space was let go of
function drivers.releaseCompilers(names)
	names = names or COMPILERS

	if jit.os ~= "Linux" or jit.android == true then return 0 end

	local C = declareLibc()
	local pagemap = C.hood_open("/proc/self/pagemap", 0)
	if pagemap < 0 then return 0 end

	---@type table<string, ffi.cdata*>
	local held = {}
	for _, mapping in ipairs(mapped(names)) do
		if held[mapping.path] == nil then
			local library = C.hood_dlopen(mapping.path, HELD)
			if library ~= nil then held[mapping.path] = library end
		end
	end

	local room = 1024
	local entries = ffi.new("uint64_t[?]", room)
	local released = 0

	for _, mapping in ipairs(mapped(names)) do
		local from, size = mapping.from, mapping.to - mapping.from

		-- MADV_DONTNEED.
		if held[mapping.path] ~= nil and untouched(C, pagemap, from, mapping.to, entries, room)
			and C.hood_madvise(ffi.cast("void *", from), size, 4) == 0 then
			released = released + size
		end
	end

	for _, library in pairs(held) do C.hood_dlclose(library) end
	C.hood_close(pagemap)

	return released
end

return drivers
