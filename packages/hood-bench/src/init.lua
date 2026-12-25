--- Draws the same frames with hood and by hand, and prints what the difference is.
---
---   lde run                      Vulkan and OpenGL
---   lde run -- vulkan draws      one backend, one frame
---   lde compile --target web     then ../hood-tests/tools/browser.mjs, for WebGPU

local ffi = require("ffi")
local things = require("hood-bench.things")

local isWeb = jit.arch == "wasm32"
local HANDS = { vulkan = "by_vulkan", opengl = "by_opengl", webgpu = "by_webgpu" }

---@type fun(): number # In microseconds
local now
if isWeb then
	now = function() return os.clock() * 1e6 end
elseif jit.os == "Windows" then
	ffi.cdef("int QueryPerformanceCounter(int64_t *count); int QueryPerformanceFrequency(int64_t *frequency);")
	local count, frequency = ffi.new("int64_t[1]"), ffi.new("int64_t[1]")
	ffi.C.QueryPerformanceFrequency(frequency)
	local perMicrosecond = tonumber(frequency[0]) / 1e6
	now = function() ffi.C.QueryPerformanceCounter(count) return tonumber(count[0]) / perMicrosecond end
else
	ffi.cdef("typedef struct { long seconds, nanoseconds; } hood_bench_Time; int clock_gettime(int clock, hood_bench_Time *into);")
	local time, CLOCK = ffi.new("hood_bench_Time"), jit.os == "OSX" and 6 or 1
	now = function() ffi.C.clock_gettime(CLOCK, time) return tonumber(time.seconds) * 1e6 + tonumber(time.nanoseconds) / 1e3 end
end

-- The two take turns, since a driver and a processor are not as fast at all times.
local ROUNDS, WARMUP, FRAMES = 8, 200, 60
-- A clock which is coarse, as a browser's is, needs more than one frame to show anything.
local TOGETHER = 1
if isWeb then ROUNDS, WARMUP, FRAMES, TOGETHER = 4, 20, 10, 20 end

---@class hood-bench.Way
---@field frame fun()
---@field wait fun()
---@field times number[]
---@field bytes number

---@param way hood-bench.Way
local function warmUp(way)
	for _ = 1, WARMUP do way.frame() way.wait() end
end

---@param way hood-bench.Way
local function round(way)
	local times, count = way.times, #way.times
	for index = 1, FRAMES do times[count + index] = 0 end
	for _ = 1, 5 do way.frame() way.wait() end
	for index = 1, FRAMES do
		local from = now()
		for _ = 1, TOGETHER do way.frame() end
		times[count + index] = (now() - from) / TOGETHER
		way.wait()
	end
end

--- The garbage a frame leaves.
---@param way hood-bench.Way
local function garbage(way)
	collectgarbage() collectgarbage()
	collectgarbage("stop")
	local before = collectgarbage("count")
	for _ = 1, 100 do way.frame() end
	way.bytes = (collectgarbage("count") - before) * 1024 / 100
	collectgarbage("restart")
	way.wait()
end

--- The time the middle frame takes.
---@param way hood-bench.Way
---@return number microseconds
local function middle(way)
	table.sort(way.times)
	return way.times[math.floor(#way.times / 2)]
end

local wanted, only = (arg or {})[1], (arg or {})[2]
for _, backend in ipairs(isWeb and { "webgpu" } or { "vulkan", "opengl" }) do
	if not wanted or wanted == backend then
		local isHere, it = pcall(things.new, backend)
		if not isHere then
			print(backend .. ": " .. tostring(it))
		else
			local byHood = require("hood-bench.by_hood")(it)
			local byHand, wait = require("hood-bench." .. HANDS[backend])(it)
			print(string.format("\n%-9s %-52s %9s %9s %9s %8s %8s", backend, "", "by hand", "hood", "more", "garbage", "by hand"))
			for _, frame in ipairs(things.FRAMES) do
				if not only or only == frame[1] then
					local byHandWay = { frame = byHand[frame[1]], wait = wait, times = {}, bytes = 0 }
					local hoodWay = { frame = byHood[frame[1]], wait = function() it.queue:waitIdle() end, times = {}, bytes = 0 }
					warmUp(byHandWay) warmUp(hoodWay)
					for _ = 1, ROUNDS do round(byHandWay) round(hoodWay) end
					garbage(byHandWay) garbage(hoodWay)
					local hand, with = middle(byHandWay), middle(hoodWay)
					print(string.format("%-9s %-52s %7.1fus %7.1fus %+7.1fus %7dB %7dB", frame[1], frame[2], hand, with, with - hand, hoodWay.bytes, byHandWay.bytes))
				end
			end
		end
	end
end
print("done")
if isWeb then return end
