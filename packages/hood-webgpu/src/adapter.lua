local Device = require("hood-webgpu.device")

---@class hood-webgpu.Adapter: hood.Adapter
---@field instance hood-webgpu.Instance
---@field handle ffi.cdata*
local Adapter = {}
Adapter.__index = Adapter

---@param instance hood-webgpu.Instance
---@param handle ffi.cdata*
---@return hood-webgpu.Adapter
function Adapter.new(instance, handle)
	return setmetatable({ instance = instance, handle = handle }, Adapter)
end

---@return hood-webgpu.Device
function Adapter:requestDevice()
	return Device.new(self)
end

return Adapter
