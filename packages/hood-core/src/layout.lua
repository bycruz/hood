local ffi = require("ffi")

---@class hood.Layout
local layout = {}

---@type table<hood.TextureFormat, boolean>
local depthFormats = {
	["depth16unorm"] = true,
	["depth24plus"] = true,
	["depth32float"] = true,
}

---@param format hood.TextureFormat
---@return boolean
function layout.isDepthFormat(format)
	return depthFormats[format] == true
end

--- Bytes a texel takes, for the formats that are written to and read back.
---@type table<hood.TextureFormat, number>
layout.texelSize = {
	["rgba8unorm"] = 4,
	["rgba8unorm-srgb"] = 4,
	["rgba8uint"] = 4,
	["r8unorm"] = 1,
	["bgra8unorm"] = 4,
	["bgra8unorm-srgb"] = 4,
}

--- How a write or a copy goes over its rows.
---@param format hood.TextureFormat
---@param width number
---@param bytesPerRow number?
---@param rowLength number? # In texels
---@return number stride # Bytes from one row to the next
---@return number texels # The same in texels
---@return number texel # Bytes of one
function layout.rows(format, width, bytesPerRow, rowLength)
	local texel = layout.texelSize[format]
	if not texel then error("hood: a texture of " .. tostring(format) .. " cannot be copied", 3) end
	local stride = bytesPerRow or (rowLength or width) * texel
	return stride, stride / texel, texel
end

--- Reject a write that does not fit its buffer, before it reaches a driver.
---
--- Neither vkCmdCopyBuffer nor glNamedBufferSubData bounds checks its destination: an
--- oversized write lands in whatever the driver placed after the buffer and surfaces later
--- as corrupted rendering or a device loss, pointing at nothing.
---@param buffer { descriptor: hood.BufferDescriptor }
---@param size number bytes to write
---@param offset number? byte offset into the buffer, defaults to 0
---@param data ffi.cdata*? source data, checked when its size is knowable
---@param dataSize number? the source's byte size, when the caller already knows it
function layout.assertWriteFits(buffer, size, offset, data, dataSize)
	offset = offset or 0

	if size < 0 or offset < 0 then
		error(string.format(
			"hood: buffer write has a negative size (%s) or offset (%s)",
			tostring(size), tostring(offset)))
	end

	local capacity = buffer.descriptor.size

	if offset + size > capacity then
		error(string.format(
			"hood: buffer write of %d bytes at offset %d exceeds the %d byte buffer [%s]",
			size, offset, capacity,
			table.concat(buffer.descriptor.usages, ", ")))
	end

	-- A frame writes its vertex data through here, so what is knowable of the source's size is
	-- read without a protected call: `ffi.sizeof` answers for any fixed-size cdata, and anything
	-- that is not cdata is a string or a table whose length this check does not know.
	--
	-- A cdata of a variable-length type (`uint8_t[?]` and the like) cannot be sized in compiled
	-- code at all, and this path runs every frame: the caller that hands one passes its size as
	-- `dataSize`, which is checked here instead of aborting the trace at `ffi.sizeof`.
	if dataSize ~= nil then
		if dataSize < size then
			error(string.format(
				"hood: buffer write of %d bytes reads past the end of its %d byte source",
				size, dataSize))
		end
	elseif type(data) == "cdata" then
		local sourceSize = ffi.sizeof(data)
		if sourceSize < size then
			error(string.format(
				"hood: buffer write of %d bytes reads past the end of its %d byte source",
				size, sourceSize))
		end
	end
end

return layout
