--- The frames by hand, with nothing but the functions of the driver.

local ffi = require("ffi")
local vk = require("vkapi")
local things = require("hood-bench.things")

local SIZE = things.SIZE

return function(it)
	local device = it.device.handle
	local handle, fns = device.handle, device.v1_0
	local queue = it.queue.handle
	local pool = device:createCommandPool({ flags = vk.CommandPoolCreateFlagBits.RESET_COMMAND_BUFFER, queueFamilyIndex = it.queue.familyIdx })
	-- Frames in flight, as a program has them.
	local COUNT = 3
	local commands = device:allocateCommandBuffers({ commandPool = pool, level = 0, commandBufferCount = COUNT })
	local fences = ffi.new("VkFence[?]", COUNT)
	for index = 0, COUNT - 1 do fences[index] = device:createFence({ flags = 1 }) end

	-- Layouts and a pass which fit the pipelines of hood.
	local pass = device:createRenderPass({
		attachments = { { format = vk.Format.R8G8B8A8_UNORM, samples = 1, loadOp = vk.AttachmentLoadOp.CLEAR, storeOp = vk.AttachmentStoreOp.STORE,
			stencilLoadOp = 2, stencilStoreOp = 1, initialLayout = 0, finalLayout = vk.ImageLayout.SHADER_READ_ONLY_OPTIMAL } },
		subpasses = { { pipelineBindPoint = 0, colorAttachments = { { attachment = 0, layout = vk.ImageLayout.COLOR_ATTACHMENT_OPTIMAL } } } },
		dependencies = { { srcSubpass = vk.SUBPASS_EXTERNAL, dstSubpass = 0, srcStageMask = 0x400, dstStageMask = 0x400, srcAccessMask = 0x180, dstAccessMask = 0x180 } },
	})
	local views = ffi.new("VkImageView[1]", it.view.handle)
	local framebuffer = device:createFramebuffer({ renderPass = pass, attachmentCount = 1, pAttachments = views, width = SIZE, height = SIZE, layers = 1 })
	local clear = vk.ClearValueArray(1)
	clear[0].color.float32[3] = 1
	local beginPass = vk.RenderPassBeginInfo()
	beginPass.renderPass, beginPass.framebuffer = pass, framebuffer
	beginPass.renderArea.extent.width, beginPass.renderArea.extent.height = SIZE, SIZE
	beginPass.clearValueCount, beginPass.pClearValues = 1, clear
	local viewport, scissor = vk.Viewport(), vk.Rect2D()
	viewport.y, viewport.width, viewport.height, viewport.maxDepth = SIZE, SIZE, -SIZE, 1
	scissor.extent.width, scissor.extent.height = SIZE, SIZE

	local buffers, sets = {}, {}
	local offsets = ffi.new("VkDeviceSize[1]")
	for index = 1, 2 do
		buffers[index] = ffi.new("VkBuffer[1]", it.vertices[index].handle)
		sets[index] = ffi.new("VkDescriptorSet[1]", it.groups[index].set)
	end
	local countSets = { ffi.new("VkDescriptorSet[1]", it.countGroups[1].set), ffi.new("VkDescriptorSet[1]", it.countGroups[2].set) }
	local pipelines = { it.pipelines[1].handle, it.pipelines[2].handle }
	local layout, countLayout, countPipeline = it.pipelines[1].layout, it.countPipeline.layout, it.countPipeline.handle
	local indices, written = it.indices.handle, it.written.handle

	-- One upload buffer for each frame, mapped for good.
	local uploads, mapped = {}, {}
	for index = 1, COUNT do
		uploads[index] = it.device:createBuffer({ size = 256 * 1024, usages = { "COPY_SRC" }, mapped = true })
		mapped[index] = uploads[index].mappedBase
	end
	local copies = ffi.new("VkBufferCopy[?]", things.WRITES)
	local memory = vk.MemoryBarrierArray(1)

	local beginInfo = vk.CommandBufferBeginInfo({})
	local submits, submitted = vk.SubmitInfoArray(1), ffi.new("VkCommandBuffer[1]")
	submits[0].commandBufferCount, submits[0].pCommandBuffers = 1, submitted

	local slot = 0
	local function start()
		slot = (slot + 1) % COUNT
		fns.vkWaitForFences(handle, 1, fences + slot, 1, 0xffffffffffffffffULL)
		fns.vkResetFences(handle, 1, fences + slot)
		local command = commands[slot + 1]
		fns.vkBeginCommandBuffer(command, beginInfo)
		return command
	end
	local function begin(command)
		fns.vkCmdBeginRenderPass(command, beginPass, 0)
		fns.vkCmdBindPipeline(command, 0, pipelines[1])
		fns.vkCmdSetViewport(command, 0, 1, viewport)
		fns.vkCmdSetScissor(command, 0, 1, scissor)
		fns.vkCmdBindDescriptorSets(command, 0, layout, 0, 1, sets[1], 0, nil)
		fns.vkCmdBindVertexBuffers(command, 0, 1, buffers[1], offsets)
		fns.vkCmdBindIndexBuffer(command, indices, 0, 0)
	end
	local function submit(command)
		fns.vkEndCommandBuffer(command)
		submitted[0] = command
		fns.vkQueueSubmit(queue, 1, submits, fences[slot])
	end
	local function finish(command)
		fns.vkCmdEndRenderPass(command)
		submit(command)
	end

	local frames = {}
	frames.held = clear -- C keeps only a pointer to them
	function frames.empty()
		local command = start()
		begin(command)
		finish(command)
	end
	function frames.draws()
		local command = start()
		begin(command)
		for _ = 1, things.DRAWS do fns.vkCmdDrawIndexed(command, 3, 1, 0, 0, 0) end
		finish(command)
	end
	function frames.rebinding()
		local command = start()
		begin(command)
		for index = 1, things.DRAWS do
			local which = index % 2 + 1
			fns.vkCmdBindVertexBuffers(command, 0, 1, buffers[which], offsets)
			fns.vkCmdBindDescriptorSets(command, 0, layout, 0, 1, sets[which], 0, nil)
			fns.vkCmdDrawIndexed(command, 3, 1, 0, 0, 0)
		end
		finish(command)
	end
	function frames.pipelines()
		local command = start()
		begin(command)
		for index = 1, things.DRAWS do
			fns.vkCmdBindPipeline(command, 0, pipelines[index % 2 + 1])
			fns.vkCmdDrawIndexed(command, 3, 1, 0, 0, 0)
		end
		finish(command)
	end
	function frames.writes()
		local command = start()
		local into, data = mapped[slot + 1], it.data
		for index = 0, things.WRITES - 1 do
			ffi.copy(into + index * 64, data, 64)
			local copy = copies[index]
			copy.srcOffset, copy.dstOffset, copy.size = index * 64, index * 64, 64
		end
		fns.vkCmdCopyBuffer(command, uploads[slot + 1].handle, written, things.WRITES, copies)
		memory[0].srcAccessMask, memory[0].dstAccessMask = 0x1000, 0x9000
		fns.vkCmdPipelineBarrier(command, 0x1000, 0x11000, 0, 1, memory, 0, nil, 0, nil)
		begin(command)
		finish(command)
	end
	function frames.passes()
		local command = start()
		for _ = 1, 100 do
			fns.vkCmdBeginRenderPass(command, beginPass, 0)
			fns.vkCmdBindPipeline(command, 0, pipelines[1])
			fns.vkCmdEndRenderPass(command)
		end
		submit(command)
	end
	function frames.compute()
		local command = start()
		memory[0].srcAccessMask, memory[0].dstAccessMask = 0x40, 0x60
		fns.vkCmdBindPipeline(command, 1, countPipeline)
		for index = 1, things.DISPATCHES do
			fns.vkCmdBindDescriptorSets(command, 1, countLayout, 0, 1, countSets[index % 2 + 1], 0, nil)
			fns.vkCmdPipelineBarrier(command, 0x800, 0x800, 0, 1, memory, 0, nil, 0, nil)
			fns.vkCmdDispatch(command, 1, 1, 1)
		end
		submit(command)
	end
	return frames, function() fns.vkQueueWaitIdle(queue) end
end
