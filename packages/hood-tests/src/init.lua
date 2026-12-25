--- The scenes in a browser, for WebGPU. Prints what each of them came to, for `tools/browser.mjs`.

local Stage = require("hood-tests.stage")
local scenes = require("hood-tests.scenes")

local stage = Stage.new("webgpu")
for index, scene in ipairs(scenes) do
	local isDrawn, result = pcall(scene.draw, stage)
	print(string.format("%s %d %s", isDrawn and "scene" or "failed", index,
		isDrawn and result:gsub(".", function(byte) return string.format("%02x", byte:byte()) end) or tostring(result)))
end
print("done")
