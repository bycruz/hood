--- The frames by hand, with nothing but the functions of webgpu.h.

local ffi = require("ffi")
local wgpu = require("webgpu")
local things = require("hood-bench.things")

local C = ffi.C
local SIZE = things.SIZE

return function(it)
	local device, queue = it.device.handle, it.queue.handle
	local colors = ffi.new("WGPURenderPassColorAttachment[1]")
	colors[0].view, colors[0].depthSlice = it.view.handle, wgpu.WGPU_DEPTH_SLICE_UNDEFINED
	colors[0].loadOp, colors[0].storeOp, colors[0].clearValue.a = C.WGPULoadOp_Clear, C.WGPUStoreOp_Store, 1
	local descriptor = wgpu.new("WGPURenderPassDescriptor", { colorAttachments = colors, colorAttachmentCount = 1 })
	local submitted = ffi.new("WGPUCommandBuffer[1]")

	local pipelines = { it.pipelines[1].handle, it.pipelines[2].handle }
	local layout, countLayout = it.pipelines[1].layout, it.countPipeline.layout
	local groups, countGroups, vertices = {}, {}, {}
	for index = 1, 2 do
		groups[index] = it.groups[index]:create(layout)
		countGroups[index] = it.countGroups[index]:create(countLayout)
		vertices[index] = it.vertices[index].handle
	end
	local WHOLE, U16, indices = wgpu.WGPU_WHOLE_SIZE, C.WGPUIndexFormat_Uint16, it.indices.handle

	local function begin(encoder)
		local pass = C.wgpuCommandEncoderBeginRenderPass(encoder, descriptor)
		C.wgpuRenderPassEncoderSetPipeline(pass, pipelines[1])
		C.wgpuRenderPassEncoderSetViewport(pass, 0, 0, SIZE, SIZE, 0, 1)
		C.wgpuRenderPassEncoderSetBindGroup(pass, 0, groups[1], 0, nil)
		C.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vertices[1], 0, WHOLE)
		C.wgpuRenderPassEncoderSetIndexBuffer(pass, indices, U16, 0, WHOLE)
		return pass
	end
	local function submit(encoder)
		submitted[0] = C.wgpuCommandEncoderFinish(encoder, nil)
		C.wgpuQueueSubmit(queue, 1, submitted)
		C.wgpuCommandBufferRelease(submitted[0])
		C.wgpuCommandEncoderRelease(encoder)
	end
	local function finish(encoder, pass)
		C.wgpuRenderPassEncoderEnd(pass)
		C.wgpuRenderPassEncoderRelease(pass)
		submit(encoder)
	end
	local function start() return C.wgpuDeviceCreateCommandEncoder(device, nil) end

	local frames = {}
	frames.held = colors -- C keeps only a pointer to them
	function frames.empty()
		local encoder = start()
		finish(encoder, begin(encoder))
	end
	function frames.draws()
		local encoder = start()
		local pass = begin(encoder)
		for _ = 1, things.DRAWS do C.wgpuRenderPassEncoderDrawIndexed(pass, 3, 1, 0, 0, 0) end
		finish(encoder, pass)
	end
	function frames.rebinding()
		local encoder = start()
		local pass = begin(encoder)
		for index = 1, things.DRAWS do
			local which = index % 2 + 1
			C.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vertices[which], 0, WHOLE)
			C.wgpuRenderPassEncoderSetBindGroup(pass, 0, groups[which], 0, nil)
			C.wgpuRenderPassEncoderDrawIndexed(pass, 3, 1, 0, 0, 0)
		end
		finish(encoder, pass)
	end
	function frames.pipelines()
		local encoder = start()
		local pass = begin(encoder)
		for index = 1, things.DRAWS do
			C.wgpuRenderPassEncoderSetPipeline(pass, pipelines[index % 2 + 1])
			C.wgpuRenderPassEncoderDrawIndexed(pass, 3, 1, 0, 0, 0)
		end
		finish(encoder, pass)
	end
	function frames.writes()
		local buffer, data = it.written.handle, it.data
		for index = 0, things.WRITES - 1 do C.wgpuQueueWriteBuffer(queue, buffer, index * 64, data, 64) end
		frames.empty()
	end
	function frames.passes()
		local encoder = start()
		for _ = 1, 100 do
			local pass = C.wgpuCommandEncoderBeginRenderPass(encoder, descriptor)
			C.wgpuRenderPassEncoderSetPipeline(pass, pipelines[1])
			C.wgpuRenderPassEncoderEnd(pass)
			C.wgpuRenderPassEncoderRelease(pass)
		end
		submit(encoder)
	end
	function frames.compute()
		local encoder = start()
		local pass = C.wgpuCommandEncoderBeginComputePass(encoder, nil)
		C.wgpuComputePassEncoderSetPipeline(pass, it.countPipeline.handle)
		for index = 1, things.DISPATCHES do
			C.wgpuComputePassEncoderSetBindGroup(pass, 0, countGroups[index % 2 + 1], 0, nil)
			C.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1)
		end
		C.wgpuComputePassEncoderEnd(pass)
		C.wgpuComputePassEncoderRelease(pass)
		submit(encoder)
	end
	return frames, function() end
end
