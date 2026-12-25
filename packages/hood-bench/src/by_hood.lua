--- The frames with hood. `record` and `submit` are what an app does; waiting for the GPU is not measured.

local things = require("hood-bench.things")

local SIZE = things.SIZE

return function(it)
	local device, queue = it.device, it.queue
	-- An app has these once, too.
	local descriptor = { colorAttachments = { { op = { type = "clear", color = { r = 0, g = 0, b = 0, a = 1 } }, texture = it.view } } }
	local compute = {}
	local vertices, groups, pipelines, indices = it.vertices, it.groups, it.pipelines, it.indices
	local frames = {}

	local function begin()
		local encoder = device:createCommandEncoder()
		encoder:beginRendering(descriptor)
		encoder:setPipeline(pipelines[1])
		encoder:setViewport(0, 0, SIZE, SIZE)
		encoder:setBindGroup(0, groups[1])
		encoder:setVertexBuffer(0, vertices[1])
		encoder:setIndexBuffer(indices, "u16")
		return encoder
	end

	local function finish(encoder)
		encoder:endRendering()
		queue:submit(encoder:finish())
	end

	function frames.empty()
		finish(begin())
	end

	function frames.draws()
		local encoder = begin()
		for _ = 1, things.DRAWS do encoder:drawIndexed(3, 1) end
		finish(encoder)
	end

	function frames.rebinding()
		local encoder = begin()
		for index = 1, things.DRAWS do
			local which = index % 2 + 1
			encoder:setVertexBuffer(0, vertices[which])
			encoder:setBindGroup(0, groups[which])
			encoder:drawIndexed(3, 1)
		end
		finish(encoder)
	end

	function frames.pipelines()
		local encoder = begin()
		for index = 1, things.DRAWS do
			encoder:setPipeline(pipelines[index % 2 + 1])
			encoder:drawIndexed(3, 1)
		end
		finish(encoder)
	end

	function frames.writes()
		local buffer, data = it.written, it.data
		for index = 0, things.WRITES - 1 do queue:writeBuffer(buffer, 64, data, index * 64) end
		finish(begin())
	end

	function frames.passes()
		local encoder = device:createCommandEncoder()
		for _ = 1, 100 do
			encoder:beginRendering(descriptor)
			encoder:setPipeline(pipelines[1])
			encoder:endRendering()
		end
		queue:submit(encoder:finish())
	end

	function frames.compute()
		local encoder = device:createCommandEncoder()
		encoder:beginComputePass(compute)
		encoder:setComputePipeline(it.countPipeline)
		for index = 1, things.DISPATCHES do
			encoder:setBindGroup(0, it.countGroups[index % 2 + 1])
			encoder:dispatchWorkgroups(1, 1, 1)
		end
		encoder:endComputePass()
		queue:submit(encoder:finish())
	end

	return frames
end
