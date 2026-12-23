local ffi = require("ffi")
local web = require("web")
local wgpu = require("webgpu")

local C = ffi.C

--- Start a request the browser answers later, and let the browser run until it has.
---
--- hood's calls return when they are done, and the browser only goes on when the program lets go of
--- it. This is what `EventLoop:run` does once a frame, so it needs no more than a program has.
---@param callbackType string
---@param infoType string
---@param start fun(info: ffi.cdata*)
---@return ffi.cdata*? object # What the request is for, if it is for an object
---@return string? message # Why it failed
return function(callbackType, infoType, start)
	local done, status, object, message = false, nil, nil, nil

	local callback = ffi.cast(callbackType, function(code, first, second)
		-- A request for an object has it before the message.
		local text = first
		if ffi.istype("WGPUStringView const *", first) == false then
			object, text = first, second
		end
		status = tonumber(code)
		message = text.data ~= nil and ffi.string(text.data, text.length) or ""
		done = true
	end)

	start(wgpu.new(infoType, { mode = C.WGPUCallbackMode_AllowSpontaneous, callback = callback }))
	while not done do web.poll() end
	callback:free()

	-- Every status enum has success as 1.
	if status ~= 1 then return nil, message end
	return object
end
