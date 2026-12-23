local test = require("lde-test")
local wgsl = require("hood-webgpu.wgsl")

test.it("wgsl: reads what a shader declares its bindings as", function()
	local bindings = wgsl.bindings([[
		struct Frame { scale: vec2f, }
		@group(0) @binding(0) var<uniform> frame: Frame;
		@group(0) @binding(1) var<storage, read> bands: array<vec4f>;
		@binding(2) @group(0) var<storage, read_write> out: array<u32>;
		@group(0) @binding(3) var<storage> small: array<atomic<u32>, 4>;
		@group(0) @binding(4)
		var picture: texture_2d_array<f32>;
		@group(0) @binding(5) var picked: sampler;
		@group(0) @binding(6) var image: texture_storage_2d<rgba8unorm, write>;
	]])
	test.equal(bindings[0].space, "uniform")
	test.equal(bindings[1].access, "read")
	test.equal(bindings[2].access, "read_write")
	test.equal(bindings[3].access, "read", "a storage buffer is only read unless it says otherwise")
	test.equal(bindings[4].type, "texture_2d_array<f32>")
	test.equal(bindings[5].type, "sampler")
	test.equal(bindings[6].type, "texture_storage_2d<rgba8unorm,write>")
end)

test.it("wgsl: ignores comments, other groups and other variables", function()
	local bindings = wgsl.bindings([[
		// @group(0) @binding(0) var<uniform> gone: Frame;
		/* @group(0) @binding(1) var<uniform> gone: Frame; /* nested */ @group(0) @binding(2) var gone: sampler; */
		@group(1) @binding(3) var other: sampler;
		var<private> counter: u32;
		@fragment fn main(@location(0) x: f32) -> @location(0) vec4f { var y: f32 = x; return vec4f(y); }
	]])
	test.equal(next(bindings), nil)
end)
