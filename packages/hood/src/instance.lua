-- Which backend an instance is made on.
--
-- Each backend is a package of its own, installed only when the app names it in lde.json, so
-- asking for one that is not here says which feature to name rather than failing in a require.
local Instance = {}

local PACKAGES = {
	vulkan = "hood-vk",
	opengl = "hood-gl",
	webgpu = "hood-webgpu",
}

--- The feature that installs each of them.
local FEATURES = {
	vulkan = "vk",
	opengl = "gl",
	webgpu = "webgpu",
}

---@param descriptor hood.InstanceDescriptor
---@return hood.Instance
function Instance.new(descriptor)
	---@type hood.InstanceBackend
	local backend = descriptor.backend

	local package = PACKAGES[backend]
	if not package then
		error("No supported backends specified in instance descriptor.")
	end

	-- NOTE: This dynamically requires the backend specific module to avoid loading unnecessary code
	local ok, instance = pcall(require, package)
	---@cast instance hood.InstanceBackendModule

	-- One that is here and could not start, on a machine with no Vulkan driver, says why itself.
	if not ok and not tostring(instance):find("module '" .. package .. "' not found", 1, true) then
		error(instance, 0)
	end

	if not ok then
		error("hood was installed without the " .. backend .. " backend: name it where hood "
			.. "is depended on, as {\"features\": [\""
			.. FEATURES[backend] .. "\"]}")
	end

	return instance.new(descriptor)
end

return Instance
