local test = require("lde-test")
local drivers = require("hood-vk.drivers")

--- What is asked of a machine with these GPUs, by the vendor each of them says it is.
---@param vendors (string|false)[] # In the order of their render nodes, false for one with no vendor
---@param extra table<string, string>? # Files besides theirs
---@param env table<string, string>?
---@return string?, number
local function wanted(vendors, extra, env)
	---@type table<string, string>
	local files = extra or {}

	for at, vendor in ipairs(vendors) do
		local device = "/sys/class/drm/renderD" .. 127 + at .. "/device/"

		files[device .. "uevent"] = "DRIVER=some"
		if vendor then files[device .. "vendor"] = vendor end
	end

	return drivers.wanted(function(path) return files[path] end, function(name) return env and env[name] end)
end

test.it("the drivers of one GPU are its vendor's", function()
	local globs, gpus = wanted({ "0x10de" })

	test.equal(globs, "nvidia*,nouveau*")
	test.equal(gpus, 1)
end)

test.it("a laptop with two GPUs loads the drivers of both", function()
	local globs, gpus = wanted({ "0x8086", "0x10de" })

	test.equal(globs, "intel*,nvidia*,nouveau*")
	test.equal(gpus, 2)
end)

test.it("two GPUs of one vendor are both looked for", function()
	local globs, gpus = wanted({ "0x1002", "0x1002" })

	test.equal(globs, "radeon*,amd*")
	test.equal(gpus, 2)
end)

test.it("an NVIDIA GPU with no render node is still one", function()
	local globs, gpus = wanted({ "0x8086" }, { ["/proc/driver/nvidia/version"] = "NVRM version" })

	test.equal(globs, "intel*,nvidia*,nouveau*")
	test.equal(gpus, 2)
end)

test.it("a machine that is not wholly known loads every driver", function()
	test.equal(wanted({}), nil, "no GPU at all, which is a software renderer's machine")
	test.equal(wanted({ false }), nil, "a GPU with no vendor")
	test.equal(wanted({ "0x10de", "0x1af4" }), nil, "one whose driver is not known beside one whose is")
end)

test.it("what was asked for already is left alone", function()
	for _, name in ipairs({ "VK_ICD_FILENAMES", "VK_DRIVER_FILES", "VK_LOADER_DRIVERS_DISABLE" }) do
		test.equal(wanted({ "0x10de" }, nil, { [name] = "" }), nil, name)
	end
end)

test.skipIf(jit.os ~= "Linux")("the variable is gone after the drivers are open, whatever came of it", function()
	local seen
	local ok, made = drivers.with("intel*", function()
		seen = os.getenv("VK_LOADER_DRIVERS_SELECT")
		return 5
	end)

	test.equal(seen, "intel*")
	test.truthy(ok)
	test.equal(made, 5)
	test.falsy((drivers.with("intel*", function() error("no driver") end)))
	test.equal(os.getenv("VK_LOADER_DRIVERS_SELECT"), nil)
end)
