---@class hood.Instance
---@field new fun(descriptor: hood.InstanceDescriptor): hood.Instance
---@field requestAdapter fun(self: hood.Instance, options: hood.AdapterConfig?): hood.Adapter?, string? # The second says why there is none, where that is known
---@field createSurface fun(self: hood.Instance, window: winit.Window): hood.Surface

---@class hood.InstanceDescriptor
---@field backend hood.InstanceBackend
---@field flags hood.InstanceFlag[]?

---@class hood.InstanceBackendModule
---@field new fun(descriptor: hood.InstanceDescriptor): hood.Instance
