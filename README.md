# hood

A cross-platform graphics library for LuaJIT entirely from scratch.
Based upon the WebGPU and Vulkan specifications.

<p align="center">
  <img src="./examples/triangle/prev.png" alt="Triangle Example" width="400">
</p>

<p align="center">
  <em>See the <a href="./examples/triangle">triangle example</a> for the full code.</em>
</p>

## Backends

| Backend     | Windows | Linux | macOS | Web | Shaders |
| ----------- | ------- | ----- | ----- | --- | ------- |
| OpenGL 4.3+ | ✅      | ✅    | ❌    | ❌  | GLSL    |
| Vulkan      | ✅      | ✅    | ❌    | ❌  | SPIR-V  |
| WebGPU      | ❌      | ❌    | ❌    | ✅  | WGSL    |

An app for the web is made with `lde compile --target web` and runs on
[lunajit](https://github.com/lunajit/lunajit). The WebGPU backend comes with that target.

## Installation

Use this package with the [lde](https://lde.sh/) package manager.

```bash
lde add hood
```

Edit the `"features"` in `lde.json` to enable the desired backend.  
Accepted options are `"gl"` and `"vk"`. A build for the web has `"webgpu"` without naming it.

```jsonc
"dependencies": {
	"hood": { "version": "0.2", "features": ["vk"] }
}
```

## A triangle

All of a program which draws on the desktop and in a browser. Names and fields are those of WebGPU, with strings for
its enums; the types in `hood-core` list all of them.

```lua
local ffi = require("ffi")
local hood = require("hood")
local winit = require("winit")

local isWeb = jit.arch == "wasm32"

local loop = winit.EventLoop.new()
local window = winit.Window.new(loop, 800, 600)
loop:register(window)

local instance = hood.Instance.new({ backend = isWeb and "webgpu" or "vulkan" })
local surface = instance:createSurface(window)
local device = assert(instance:requestAdapter()):requestDevice()
local swapchain = assert(surface:configure(device, { presentMode = "fifo" }))

-- Position and colour of each vertex. (0, 0) is the middle of the window, and 1 is its right and its top.
local VERTICES = {
	0.0, 0.5, 1, 0, 0,
	-0.5, -0.5, 0, 1, 0,
	0.5, -0.5, 0, 0, 1,
}
local size = #VERTICES * ffi.sizeof("float")
local buffer = device:createBuffer({ size = size, usages = { "VERTEX", "COPY_DST" } })
device.queue:writeBuffer(buffer, size, ffi.new("float[?]", #VERTICES, VERTICES))

local WGSL = [[
struct Corner { @builtin(position) position: vec4f, @location(0) color: vec3f }

@vertex fn vertex(@location(0) position: vec2f, @location(1) color: vec3f) -> Corner {
	return Corner(vec4f(position, 0, 1), color);
}

@fragment fn fragment(corner: Corner) -> @location(0) vec4f { return vec4f(corner.color, 1); }
]]

---@param name string
local function shader(name)
	-- Vulkan takes SPIR-V, for example from `glslc triangle.vert -o triangle.vert.spv`.
	if isWeb then return { type = "wgsl", source = WGSL } end
	return { type = "spirv", source = assert(io.open(name .. ".spv", "rb")):read("*a") }
end

local pipeline = device:createPipeline({
	layout = device:createBindGroupLayout({}),
	vertex = {
		module = shader("triangle.vert"),
		buffers = {
			hood.VertexLayout.new()
				:withAttribute({ type = "f32", size = 2, offset = 0 })
				:withAttribute({ type = "f32", size = 3, offset = 8 }),
		},
	},
	fragment = { module = shader("triangle.frag"), targets = { { format = swapchain.format } } },
})

local function draw()
	local texture = swapchain:getCurrentTexture()
	if not texture then -- The window has another size now.
		swapchain = surface:configure(device, { presentMode = "fifo" }, swapchain) or swapchain
		return
	end

	local encoder = swapchain:createCommandEncoder()
	encoder:beginRendering({
		colorAttachments = {
			{ op = { type = "clear", color = { r = 0.1, g = 0.1, b = 0.1, a = 1 } }, texture = texture:createView({}) },
		},
	})
	encoder:setPipeline(pipeline)
	encoder:setViewport(0, 0, swapchain.width, swapchain.height)
	encoder:setVertexBuffer(0, buffer)
	encoder:draw(3, 1)
	encoder:endRendering()
	device.queue:submit(encoder:finish())
	device.queue:present(swapchain)
end

loop:run(function(event, handler)
	if event.name == "windowClose" then
		handler:exit()
	elseif event.name == "redraw" then
		draw()
	elseif event.name == "aboutToWait" then
		handler:requestRedraw(window)
	end
end)
```

In all backends `y` points up in the positions a vertex shader returns, and the first row of a texture is its top.

## Example

You can run the example quite simply with

```bash
ldx triangle --git https://github.com/bycruz/hood
```
