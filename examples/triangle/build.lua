-- Shaderc's compiler and glslang's, by both of its names. A machine mostly has one of them.
local COMPILERS = {
	"glslc -fshader-stage=%s %s -o %s",
	"glslangValidator -V -S %s %s -o %s",
	"glslang -V -S %s %s -o %s",
}

---@param stage "vert" | "frag"
---@param glslPath string
---@param outputPath string
local function glslToSpirv(stage, glslPath, outputPath)
	for _, command in ipairs(COMPILERS) do
		if os.execute(string.format(command, stage, glslPath, outputPath)) == 0 then return end
	end

	error("Failed to compile " .. glslPath .. ": it takes glslc or glslang")
end

---@param path string
local function exists(path)
	local handle = io.open(path, "r")
	if handle then
		handle:close()
		return true
	end

	return false
end

if os.getenv("VULKAN") then
	local inputVertex = "shaders/triangle.vert.glsl"
	local outputVertex = "shaders/triangle.vert.spv"
	if not exists(outputVertex) then
		print("SPIR-V vertex shader not found, compiling GLSL to SPIR-V...")
		glslToSpirv("vert", inputVertex, outputVertex)
	end

	local inputFragment = "shaders/triangle.frag.glsl"
	local outputFragment = "shaders/triangle.frag.spv"
	if not exists(outputFragment) then
		print("SPIR-V fragment shader not found, compiling GLSL to SPIR-V...")
		glslToSpirv("frag", inputFragment, outputFragment)
	end
end
