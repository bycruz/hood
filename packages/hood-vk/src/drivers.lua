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

return drivers
