--- Draws every scene with every backend this machine has, and compares what comes out byte by byte.
---
--- Vulkan and OpenGL draw here. WebGPU needs a browser: the scenes are built for the web and run in a headless
--- Chrome by `tools/browser.mjs`, which takes node. A backend which is not here is skipped and says why, unless
--- the environment variable HOOD_BACKENDS names it, as in HOOD_BACKENDS=vulkan,opengl,webgpu.
local test = require("lde-test")

local Stage = require("hood-tests.stage")
local scenes = require("hood-tests.scenes")

--- How far a channel may be off: a driver rounds a blend, or a colour between two vertices, as it likes.
local TOLERANCE = 1

---@class hood-tests.Drawn
---@field backend string
---@field results table<number, string>
---@field failures table<number, string>

---@param backend hood.InstanceBackend
---@return hood-tests.Drawn
local function drawHere(backend)
	local stage = Stage.new(backend)
	local results, failures = {}, {}
	for index, scene in ipairs(scenes) do
		local isDrawn, result = xpcall(scene.draw, debug.traceback, stage)
		if isDrawn then results[index] = result else failures[index] = result end
	end
	return { backend = backend, results = results, failures = failures }
end

---@return hood-tests.Drawn
local function drawInBrowser()
	local quiet = jit.os == "Windows" and " >nul 2>nul" or " >/dev/null 2>&1"
	assert(os.execute("node --version" .. quiet) == 0, "there is no node to run a browser with")
	local output = "target/webgpu.txt"
	os.remove(output)
	local pipe = io.popen("lde compile --target web 2>&1 && node tools/browser.mjs hood-tests-web " .. output .. " 2>&1")
	local log = pipe:read("*a")
	pipe:close()
	local file = assert(io.open(output, "r"), log)

	local results, failures, others = {}, {}, {}
	for line in file:lines() do
		local kind, index, rest = line:match("^(%a+) (%d+) (.*)$")
		if kind == "scene" then
			results[tonumber(index)] = rest:gsub("%x%x", function(byte) return string.char(tonumber(byte, 16)) end)
		elseif kind == "failed" then
			failures[tonumber(index)] = rest
		elseif line ~= "done" then
			others[#others + 1] = line
		end
	end
	file:close()
	-- An error of WebGPU ends the program, and what it was drawing then has no line of its own.
	for index in ipairs(scenes) do
		if not results[index] and not failures[index] then failures[index] = "nothing was drawn: " .. table.concat(others, "\n") end
	end
	assert(next(results), table.concat(others, "\n"))
	return { backend = "webgpu", results = results, failures = failures }
end

local required = os.getenv("HOOD_BACKENDS")
---@type hood-tests.Drawn[]
local drawn = {}
for _, backend in ipairs({ "vulkan", "opengl", "webgpu" }) do
	local isHere, result
	if backend == "webgpu" then isHere, result = pcall(drawInBrowser) else isHere, result = pcall(drawHere, backend) end
	if isHere then
		drawn[#drawn + 1] = result
	elseif required and ("," .. required .. ","):find("," .. backend .. ",", 1, true) then
		test.it("draws with " .. backend, function() error(result, 0) end)
	else
		test.skip("draws with " .. backend .. ": " .. tostring(result))
	end
end

--- Where two results are not the same, for a person to find it.
---@param name string
---@param got string
---@param wanted string
local function assertSame(name, got, wanted)
	test.equal(#got, #wanted, name .. ": how many bytes there are")
	local count, first = 0, nil
	for index = 1, #got do
		if math.abs(got:byte(index) - wanted:byte(index)) > TOLERANCE then
			count, first = count + 1, first or index
		end
	end
	if not first then return end
	local pixel = math.floor((first - 1) / 4)
	local from = pixel * 4 + 1
	error(string.format("%s: %d of %d bytes differ, the first in pixel %d, %d: %s, not %s", name, count, #got, pixel % 16,
		math.floor(pixel / 16), table.concat({ got:byte(from, from + 3) }, " "), table.concat({ wanted:byte(from, from + 3) }, " ")), 0)
end

for index, scene in ipairs(scenes) do
	for _, one in ipairs(drawn) do
		test.it(one.backend .. ": " .. scene.name, function()
			if one.failures[index] then error(one.failures[index], 0) end
			local result = one.results[index]
			for pixel, colour in pairs(scene.pixels or {}) do
				assertSame(string.format("pixel %d, %d", pixel % 16, math.floor(pixel / 16)), result:sub(pixel * 4 + 1, pixel * 4 + 4),
					string.char(unpack(colour)))
			end
			local reference = drawn[1]
			if one ~= reference and reference.results[index] then
				assertSame("next to " .. reference.backend, result, reference.results[index])
			end
		end)
	end
end
