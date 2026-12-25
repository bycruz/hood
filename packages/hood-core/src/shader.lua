-- What a pipeline is made of: source in the language of its backend, or an object which writes it.
--
-- An object like that is a shader of lusl, or anything else with the same methods. hood does not depend on lusl
-- for it, as it does not depend on winit for the window it is handed.
local shader = {}

---@alias hood.ShaderLanguage "spirv" | "glsl" | "wgsl"


--- What each language is called where a shader is asked to write it.
---@type table<hood.ShaderLanguage, hood.ShaderTarget>
local TARGETS = { spirv = "spirv", glsl = "glsl430", wgsl = "wgsl" }

local NAMES = { spirv = "SPIR-V", glsl = "GLSL", wgsl = "WGSL" }
local BACKENDS = { spirv = "Vulkan", glsl = "OpenGL", wgsl = "WebGPU" }

--- The source of a stage, in the language of a backend.
---@param module hood.ShaderModule
---@param stage "vertex" | "fragment" | "compute"
---@param language hood.ShaderLanguage
---@return string
function shader.source(module, stage, language)
	local writer = module --[[@as hood.ShaderSource]]
	if writer.emit then return writer:emit(stage, TARGETS[language]) end
	---@cast module { type: hood.ShaderLanguage, source: string }

	if module.type ~= language then
		error(string.format("Only %s shaders are supported in the %s backend.", NAMES[language], BACKENDS[language]), 4)
	end
	return module.source
end

--- The bindings a layout is made of, which a shader knows itself.
---
--- OpenGL reads a texture and its sampler through one binding, that of the texture. A shader says which sampler
--- each texture is read with, and `textures` is that by the binding of the sampler.
---@param given hood.BindingLayout[] | hood.ShaderSource
---@return hood.BindingLayout[] entries
---@return table<number, number[]>? textures # Nothing where the bindings are listed by hand
function shader.bindings(given)
	local written = given --[[@as hood.ShaderSource]]
	if not written.layout then return given --[[@as hood.BindingLayout[] ]], nil end

	local entries = written:layout()
	---@type table<string, integer>
	local bindingOf = {}
	for _, entry in ipairs(entries) do
		if entry.group ~= 0 then
			error(string.format("hood: `%s` is in bind group %d, and there is only group 0", entry.name, entry.group), 4)
		end
		bindingOf[entry.name] = entry.binding
	end

	---@type table<number, number[]>
	local textures = {}
	for texture, sampler in pairs(written:samplerPairs()) do
		local list = textures[bindingOf[sampler]] or {}
		list[#list + 1] = bindingOf[texture]
		textures[bindingOf[sampler]] = list
	end
	return entries --[[@as unknown]] --[[@as hood.BindingLayout[] ]], textures
end

return shader
