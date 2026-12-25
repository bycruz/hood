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
| OpenGL 4.5+ | ✅      | ✅    | ❌    | ❌  | GLSL    |
| Vulkan      | ✅      | ✅    | 🌋    | ❌  | SPIR-V  |
| WebGPU      | ❌      | ❌    | ❌    | ✅  | WGSL    |

🌋 = Requires the [MoltenVK](https://github.com/KhronosGroup/MoltenVK) translation layer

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

All backends draw the same: `y` points up in the positions a vertex shader returns, their `z` goes from 0 to 1, and the
first row of a texture is its top. The [tests](./packages/hood-tests/src/scenes.lua) compare what comes out of them.

## Shaders

A shader is source in the language of the backend, or a shader of [lusl](https://github.com/bycruz/lusl), which is one
for all of them. hood asks it for what the backend takes, and for the layout of its bindings.

```lua
local layout = device:createBindGroupLayout(shader)
local pipeline = device:createPipeline({
	layout = layout,
	vertex = { module = shader, buffers = { vertexLayout } },
	fragment = { module = shader, targets = { { format = "rgba8unorm" } } },
})
```

Anything else with the methods of a [`hood.ShaderSource`](./packages/hood-core/src/types/pipeline.lua) works, too.

## Example

You can run the example quite simply with

```bash
ldx triangle --git https://github.com/bycruz/hood
```

It uses OpenGL, or Vulkan if the environment variable `VULKAN` is set, which macOS needs. Built with
`lde compile --target web`, it uses WebGPU.
