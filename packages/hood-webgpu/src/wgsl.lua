-- What a shader says about its bindings.
--
-- WebGPU wants more in a bind group layout than hood's descriptors carry: whether a storage buffer is
-- only read, how a texture is sampled and what shape its view has, and the format of a storage
-- texture. It refuses a pipeline whose layout differs from its shader. The shader has all of it in its
-- declarations, so it is read from there instead of asking every program for it.

---@class hood-webgpu.Binding
---@field space string? # Address space of a buffer: "uniform" or "storage"
---@field access string? # Access of a storage buffer
---@field type string # The declared type without whitespace

local wgsl = {}

--- Takes the comments out, block comments being nested in WGSL.
---@param source string
---@return string
local function stripComments(source)
	local parts, from = {}, 1
	while true do
		local at = source:find("/[/*]", from)
		if not at then break end
		parts[#parts + 1] = source:sub(from, at - 1)
		if source:sub(at + 1, at + 1) == "/" then
			from = source:find("\n", at, true) or #source + 1
		else
			local depth, position = 1, at + 2
			while depth > 0 do
				local mark = source:find("[/*][/*]", position)
				if not mark then
					position = #source + 1
					break
				end
				local two = source:sub(mark, mark + 1)
				if two == "/*" then
					depth, position = depth + 1, mark + 2
				elseif two == "*/" then
					depth, position = depth - 1, mark + 2
				else
					position = mark + 1
				end
			end
			parts[#parts + 1] = " "
			from = position
		end
	end
	parts[#parts + 1] = source:sub(from)
	return table.concat(parts)
end

--- The bindings of group 0, which is the only one hood has, by number.
---@param source string
---@param into table<number, hood-webgpu.Binding>? # Bindings of the other stages
---@return table<number, hood-webgpu.Binding>
function wgsl.bindings(source, into)
	local bindings = into or {}
	-- Every binding is one declaration up to its semicolon, with attributes in any order.
	for attributes, space, kind in stripComments(source):gmatch("(@[^;{}]-)%f[%w_]var%s*(%b<>)%s*[%w_]+%s*:%s*([^;=]+)") do
		local group, binding = attributes:match("@group%s*%(%s*(%d+)"), attributes:match("@binding%s*%(%s*(%d+)")
		if tonumber(group) == 0 and binding then
			local name, access = space:gsub("%s", ""):match("^<([%w_]+),?([%w_]*)>$")
			bindings[tonumber(binding)] = { space = name, access = access ~= "" and access or "read",
				type = (kind:gsub("%s", "")) }
		end
	end
	for attributes, kind in stripComments(source):gmatch("(@[^;{}]-)%f[%w_]var%s+[%w_]+%s*:%s*([^;=]+)") do
		local group, binding = attributes:match("@group%s*%(%s*(%d+)"), attributes:match("@binding%s*%(%s*(%d+)")
		if tonumber(group) == 0 and binding then
			bindings[tonumber(binding)] = { type = (kind:gsub("%s", "")) }
		end
	end
	return bindings
end

return wgsl
