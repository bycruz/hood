local bit = require("bit")

local M = {}

local stageMap = {
	vert = "vertex",
	frag = "fragment",
	comp = "compute",
}

-- DJB2 hash — 31-bit to stay positive, good enough for a cache key
local function djb2(s)
	local h = 5381
	for i = 1, #s do
		h = bit.band(bit.lshift(h, 5) + h + string.byte(s, i), 0x7FFFFFFF)
	end
	return string.format("%07x", h)
end

local isWindows = jit.os == "Windows"
local cacheDir = (os.getenv("TMPDIR") or isWindows and os.getenv("TEMP") or "/tmp") .. "/hood-shader-cache"
os.execute(isWindows and string.format('mkdir "%s" 2>nul', (cacheDir:gsub("/", "\\")))
	or string.format('mkdir -p "%s"', cacheDir))

-- Shaderc's compiler and glslang's, by both of its names. A machine mostly has one of them.
local COMPILERS = {
	'glslc -fshader-stage=%s "%s" -o "%s" 2>&1',
	'glslangValidator -V -S %s "%s" -o "%s" 2>&1',
	'glslang -V -S %s "%s" -o "%s" 2>&1',
}

---@param path string
---@return string?
local function read(path)
	local file = io.open(path, "rb")
	if not file then return nil end
	local content = file:read("*a")
	file:close()
	return content
end

--- Compile GLSL source to SPIR-V, caching results by content hash.
---@param source string GLSL source code
---@param stage "vert"|"frag"|"comp" shader stage
---@return string SPIR-V binary
function M.compile(source, stage)
	assert(stageMap[stage], "Unknown shader stage: " .. tostring(stage))
	local key = djb2(source .. "\0" .. stage)
	local outPath = cacheDir .. "/" .. key .. ".spv"

	local cached = read(outPath)
	if cached then return cached end

	-- Test files run at the same time, so each compiles into files of its own and moves the result.
	local own = string.format("%s/%s-%s", cacheDir, key, tostring({}):match("0x(%x+)"))
	local srcPath, ownPath = own .. "." .. stage, own .. ".spv"
	local sf = assert(io.open(srcPath, "w"), "cannot write to cache dir: " .. cacheDir)
	sf:write(source)
	sf:close()

	local output, spv = {}, nil
	for index, command in ipairs(COMPILERS) do
		local name = index == 1 and stageMap[stage] or stage
		local pipe = io.popen(string.format(command, name, srcPath, ownPath))
		output[index] = pipe:read("*a")
		pipe:close()
		spv = read(ownPath)
		if spv then break end
	end

	os.remove(srcPath)
	if not spv then
		error("no shader compiler worked (is glslc or glslang installed?):\n" .. table.concat(output, "\n"))
	end
	-- Renaming fails on Windows where another file was first, with the same shader.
	if not os.rename(ownPath, outPath) then os.remove(ownPath) end
	return spv
end

return M
