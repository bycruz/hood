-- The WebGPU backend, for programs that run in a browser.
--
-- The declarations of webgpu.h are the `webgpu` module and the main loop is the `web` module, which
-- the web build of lj puts beside the program. Neither exists anywhere else.
return require("hood-webgpu.instance")
