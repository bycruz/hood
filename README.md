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

| Backend     | Windows | Linux | macOS |
| ----------- | ------- | ----- | ----- |
| OpenGL 4.3+ | ✅      | ✅    | ❌    |
| Vulkan      | ✅      | ✅    | ❌    |

The WebGPU backend runs in browsers, with [lunajit](https://github.com/lunajit/lunajit) as the Lua VM. It takes
WGSL shaders.

## Installation

Use this package with the [lde](https://lde.sh/) package manager.

```bash
lde add hood
```

Edit the `"features"` in `lde.json` to enable the desired backend.  
Accepted options are `"gl"`, `"vk"` and `"webgpu"`

```jsonc
"dependencies": {
	"hood": { "version": "0.2", "features": ["vk"] }
}
```

## Example

You can run the example quite simply with

```bash
ldx triangle --git https://github.com/bycruz/hood
```
