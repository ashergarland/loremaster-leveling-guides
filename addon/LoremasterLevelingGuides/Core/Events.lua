-- Loremaster Leveling Guides: event dispatcher and coalescing helper.
-- One hidden frame carries every game event the runtime listens to (one more
-- per unit that an event is asked for alone); modules register an owner and a
-- handler instead of making frames of their own. Handlers run isolated: an
-- error is reported through the client's error handler and never stops the
-- other handlers.
--
--   Events.Register(event, owner, fn, unit?) -> true | false, reason
--       game event; fn is a function or the name of a method on owner (nil: owner[event]);
--       called as fn(owner, event, ...). Registering the same event, owner and
--       unit again replaces the handler. With `unit` ("player") only that
--       unit's event is delivered: RegisterUnitEvent where the frame has it,
--       and a check of the event's first argument either way.
--   Events.RegisterCoalesced(event, owner, delay, fn)
--       as Register, but a burst of the event calls fn once, `delay` seconds
--       after the first, with the latest arguments.
--   Events.Unregister(event, owner, unit?), Events.UnregisterAll(owner)
--   Events.Listen(message, owner, fn), Events.Unlisten(message, owner),
--   Events.Send(message, ...)
--       the runtime's own messages: never reach the client's event system
--   Events.Coalesce(key, delay, fn, ...) -> true if it scheduled, false if it
--       joined a call already waiting (that call now runs fn with these arguments)
--   Events.CancelCoalesced(key), Events.IsCoalescing(key)
--   Events.SafeCall(fn, ...) -> ok, results...  pcall that reports errors
--   Events.Report(err, repeats?) -> err          what SafeCall does with an error: the client's error
--       handler, the error count and ns.NoteError; `repeats` more of the same error are counted with it
--   Events.Dispatch(event, ...)                 what the frame's OnEvent calls
--   Events.DispatchUnit(unit, event, ...)       the same for a unit's frame
--   Events.errorCount                           handler and callback errors so far

local _, ns = ...
local Api = ns.Api

local Events = ns.NewModule("Events")
ns.Events = Events
Events.errorCount = 0

local gameHandlers, messageHandlers, pending = {}, {}, {}
local frames = {} -- unit, or "" for every unit's events -> frame

local function report(err, repeats)
	repeats = tonumber(repeats) or 0
	Events.errorCount = Events.errorCount + 1
	local getHandler = Api.Resolve("geterrorhandler")
	local handler = getHandler and getHandler()
	if type(handler) == "function" then handler(err) end
	-- ns.NoteError (Core/Services.lua) keeps the last few for a report; `repeats` are
	-- the same errors held back since the last report (Services.lua, ns.Safe).
	local note = ns.NoteError
	if note then pcall(note, err, 1 + repeats) end
	return err
end

Events.Report = report

function Events.SafeCall(fn, ...)
	return xpcall(fn, report, ...)
end

local function invoke(entry, event, ...)
	local fn = entry.fn
	if type(fn) == "string" then fn = entry.owner[fn] end
	if type(fn) ~= "function" then
		report(ns.DISPLAY_NAME .. ": no handler for " .. tostring(event) .. " on " .. tostring(entry.owner))
		return
	end
	xpcall(fn, report, entry.owner, event, ...)
end

-- Game-event entries carry the unit they were asked for (nil: every unit's);
-- a frame's dispatch reaches only the entries of its own unit.
local function dispatch(map, event, unit, ...)
	local list = map[event]
	if not list then return end
	local snapshot = {}
	for i = 1, #list do
		if list[i].unit == unit then snapshot[#snapshot + 1] = list[i] end
	end
	for i = 1, #snapshot do
		local entry = snapshot[i]
		if entry.active then invoke(entry, event, ...) end
	end
end

local function add(map, event, owner, fn, unit)
	if type(event) ~= "string" or event == "" then error("event name must be a non-empty string", 3) end
	if owner == nil then error("an owner is required", 3) end
	if unit ~= nil and (type(unit) ~= "string" or unit == "") then error("unit must be a unit token string", 3) end
	if fn == nil then fn = event end
	local list = map[event]
	if not list then
		list = {}
		map[event] = list
	end
	for i = 1, #list do
		if list[i].owner == owner and list[i].unit == unit then
			list[i].fn = fn
			return false
		end
	end
	list[#list + 1] = { owner = owner, fn = fn, unit = unit, active = true }
	return true
end

local function remove(map, event, owner, unit)
	local list = map[event]
	if not list then return false end
	for i = #list, 1, -1 do
		if list[i].owner == owner and list[i].unit == unit then
			list[i].active = false
			table.remove(list, i)
			if #list == 0 then map[event] = nil end
			return true
		end
	end
	return false
end

local function hasUnit(list, unit)
	if not list then return false end
	for i = 1, #list do
		if list[i].unit == unit then return true end
	end
	return false
end

local function frameFor(unit)
	local key = unit or ""
	local frame = frames[key]
	if frame then return frame end
	frame = CreateFrame("Frame")
	frame:SetScript("OnEvent", function(_, event, ...)
		if unit then Events.DispatchUnit(unit, event, ...) else Events.Dispatch(event, ...) end
	end)
	frames[key] = frame
	return frame
end

local function listen(event, unit)
	local frame = frameFor(unit)
	if unit and frame.RegisterUnitEvent then return pcall(frame.RegisterUnitEvent, frame, event, unit) end
	return pcall(frame.RegisterEvent, frame, event)
end

function Events.Dispatch(event, ...)
	dispatch(gameHandlers, event, nil, ...)
end

function Events.DispatchUnit(unit, event, ...)
	-- A client without RegisterUnitEvent sends every unit's event to the frame.
	if (...) ~= unit then return end
	dispatch(gameHandlers, event, unit, ...)
end

function Events.Register(event, owner, fn, unit)
	local had = hasUnit(gameHandlers[event], unit)
	local added = add(gameHandlers, event, owner, fn, unit)
	if added and not had then
		local ok, err = listen(event, unit)
		if not ok then
			remove(gameHandlers, event, owner, unit)
			return false, tostring(err)
		end
	end
	return true
end

function Events.Unregister(event, owner, unit)
	if remove(gameHandlers, event, owner, unit) and not hasUnit(gameHandlers[event], unit) then
		local frame = frames[unit or ""]
		if frame then pcall(frame.UnregisterEvent, frame, event) end
	end
end

function Events.Listen(message, owner, fn)
	add(messageHandlers, message, owner, fn)
end

function Events.Unlisten(message, owner)
	remove(messageHandlers, message, owner)
end

function Events.UnregisterAll(owner)
	local owned = {}
	for event, list in pairs(gameHandlers) do
		for i = 1, #list do
			if list[i].owner == owner then owned[#owned + 1] = { event, list[i].unit } end
		end
	end
	for _, entry in ipairs(owned) do Events.Unregister(entry[1], owner, entry[2]) end
	local messages = {}
	for message in pairs(messageHandlers) do messages[#messages + 1] = message end
	for _, message in ipairs(messages) do remove(messageHandlers, message, owner) end
end

function Events.Send(message, ...)
	dispatch(messageHandlers, message, nil, ...)
end

function Events.HandlerCount(event)
	local list = gameHandlers[event] or messageHandlers[event]
	return list and #list or 0
end

function Events.Coalesce(key, delay, fn, ...)
	local slot = pending[key]
	if slot then
		slot.fn, slot.n, slot.args = fn, select("#", ...), { ... }
		return false
	end
	slot = { fn = fn, n = select("#", ...), args = { ... } }
	pending[key] = slot
	local after = Api.Resolve("C_Timer.After")
	local function fire()
		if pending[key] ~= slot then return end
		pending[key] = nil
		xpcall(slot.fn, report, unpack(slot.args, 1, slot.n))
	end
	if after then after(delay, fire) else fire() end
	return true
end

function Events.CancelCoalesced(key)
	pending[key] = nil
end

function Events.IsCoalescing(key)
	return pending[key] ~= nil
end

function Events.RegisterCoalesced(event, owner, delay, fn)
	local key = "event:" .. event .. ":" .. tostring(owner)
	local function call(o, ev, ...)
		local target = fn
		if type(target) == "string" then target = o[target] end
		if type(target) ~= "function" then
			report(ns.DISPLAY_NAME .. ": no handler for " .. tostring(ev) .. " on " .. tostring(o))
			return
		end
		target(o, ev, ...)
	end
	return Events.Register(event, owner, function(o, ev, ...)
		Events.Coalesce(key, delay, call, o, ev, ...)
	end)
end
