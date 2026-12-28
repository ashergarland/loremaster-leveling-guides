-- Loremaster Leveling Guides: the services every other module is written against.
-- This file turns Core's modules (Events, SavedVars, Settings, Bootstrap, Commands,
-- Locale) into the upstream-shaped functions of ns, so code ported from Polestar
-- keeps its call shapes and nothing outside Core/ needs to change. It is the
-- implementation of docs/retail/PACK_CONTRACT.md 8.1; the final list, with the
-- departures from the contract table, is in PORT_AUDIT.md ("Core services API").
--
--   Locale        ns.L[key], ns.L(key, ...), ns.Locale (Core/Locale.lua), ns.LC(context, text), ns.Quoted(name)
--   Messages      ns.On(message, fn, owner?) -> handle, ns.Off(handle), ns.Fire(message, ...)
--                 fn(...) gets the arguments of Fire; ns.MSG names them (Core/Messages.lua)
--   Game events   ns.RegisterEvent(event, fn, ownerOrUnit?) -> boolean, ns.UnregisterEvent(event, fn, unit?)
--                 fn(event, ...); a string third argument is a unit ("player"), a table an owner
--   Hooks         ns.Hook(target|nil, method, fn) -> true if newly hooked (hooksecurefunc, once, never taints)
--                 ns.Hook(label, fn) -> fn wrapped so an error is reported and does not escape
--   Timers        ns.After(delay, fn), ns.NewTimer(delay, fn), ns.NewTicker(interval, fn, n)
--   Lifecycle     ns.OnInit(fn), ns.OnLogin(fn), ns.IsLoggedIn() (Core/Bootstrap.lua)
--   Settings      ns.Get, ns.Set, ns.RegisterDefaults, ns.RegisterMigration (Core/Settings.lua), ns.DB
--   Character     ns.CharState() -> LoremasterLevelingGuidesCharDB.progress (nil until OnInitialize)
--   Commands      ns.RegisterCommand(name, fn, help) -> /llg <name> (fn(rest))
--   Frames        ns.Hidden, ns.UIParent, ns.DragWindow (Core/Frames.lua)
--   Shims         ns.LiteMode(), ns.GamepadUI() -> false
--   Levels        ns.Levels (Core/Levels.lua)
--   Helpers       ns.Safe(fn) (a repeating failure is reported once per error text per Services.SAFE_REPORT_INTERVAL;
--                 Services.suppressedErrors counts the rest),
--                 ns.SafeCall(fn, ...), ns.CreateFrameUnder(kind, name, parent, template),
--                 ns.Debug(...), ns.DebugLog(n), ns.NoteError(err, times?), ns.Errors(), ns.debug

local _, ns = ...
local Api, Events, SavedVars, Settings, Bootstrap, Commands, Locale =
	ns.Api, ns.Events, ns.SavedVars, ns.Settings, ns.Bootstrap, ns.Commands, ns.Locale

local Services = ns.NewModule("Services")
ns.Services = Services

local SECTIONS = SavedVars.SECTIONS

-- ---- locale helpers -----------------------------------------------------------

-- A word with more than one meaning gets a key per meaning: ns.LC("boss", "Chest")
-- is the entry "boss: Chest", and "Chest" while there is none.
function ns.LC(context, text)
	return Locale.Lookup(tostring(context) .. ": " .. tostring(text)) or text
end

-- A name in running text, in the client's own quote marks; a name that already holds
-- double quotes, guillemets or corner brackets keeps its own. nil and "" come back as they are.
local OWN_QUOTES = { '"', "\226\128\156", "\226\128\157", "\226\128\158", "\194\171", "\194\187", "\227\128\140", "\227\128\141", "\227\128\142", "\227\128\143" }
function ns.Quoted(name)
	if type(name) ~= "string" or name == "" then return name end
	for _, quote in ipairs(OWN_QUOTES) do
		if name:find(quote, 1, true) then return name end
	end
	return (ns.LC("quote marks", "\226\128\156%s\226\128\157"):format(name))
end

-- ---- safe calls ---------------------------------------------------------------

ns.SafeCall = Events.SafeCall

local function finish(ok, ...)
	if ok then return ... end
end

-- An OnUpdate or a ticker that fails once usually fails on every call, which would put an
-- error into the client's handler (and ns.NoteError) 60 times a second. So ns.Safe reports
-- the first failure of each distinct error text (file, line and message: the signature),
-- then holds the same text back for SAFE_REPORT_INTERVAL seconds (the client's GetTime
-- clock) and counts it. Signatures are shared by every wrapped function, so a callback
-- rewrapped each frame is throttled as well.
-- The next report after the interval carries the held count on a second line. Nothing is
-- dropped without a trace: a held failure is counted in Events.errorCount and in
-- Services.suppressedErrors at once, and in ns.Errors() with the next report of its text.
-- A client with no clock reports every failure.
Services.SAFE_REPORT_INTERVAL = 5 -- seconds; 0 reports every failure
Services.suppressedErrors = 0 -- ns.Safe failures held back so far
local DEFAULT_INTERVAL = 5
-- Signatures remembered at once. Text past the table shares one record, so the table
-- cannot grow and a failure that varies its text is still limited to MAX_SIGNATURES + 1
-- reports per interval.
local MAX_SIGNATURES = 32

local signatures, size = {}, 0 -- error text -> { at = when it was last reported, held = repeats since }
local overflow = { at = -math.huge, held = 0 }

local function clock()
	local getTime = Api.Resolve("GetTime")
	if not getTime then return nil end
	local ok, now = pcall(getTime)
	if ok and type(now) == "number" and not Api.IsSecret(now) and now == now then return now end
	return nil
end

local function interval()
	local value = Services.SAFE_REPORT_INTERVAL
	if type(value) ~= "number" or value ~= value then return DEFAULT_INTERVAL end
	return value
end

-- A clock that went backwards counts as past the interval, so a failure is never held for good.
local function due(record, now, window)
	return now < record.at or now - record.at >= window
end

-- -> held, text, shared. held: the failures held back since the last report that this one
-- stands for, nil when this failure is held back too. shared: those were other texts.
local function admit(err)
	local now = clock()
	if now == nil or Api.IsSecret(err) then return 0, err end
	local window = interval()
	if window <= 0 then return 0, err end
	local text = err
	if type(text) ~= "string" then
		local ok, converted = pcall(tostring, err)
		text = ok and converted or "?"
	end
	local record, shared = signatures[text], false
	if not record then
		if size >= MAX_SIGNATURES then
			for key, old in pairs(signatures) do
				if due(old, now, window) then
					signatures[key] = nil
					size = size - 1
				end
			end
		end
		if size < MAX_SIGNATURES then
			signatures[text] = { at = now, held = 0 }
			size = size + 1
			if overflow.held > 0 and due(overflow, now, window) then
				local held = overflow.held
				overflow.at, overflow.held = now, 0
				return held, text, true
			end
			return 0, text
		end
		record, shared = overflow, true
	end
	if not due(record, now, window) then
		record.held = record.held + 1
		return nil, text
	end
	local held = record.held
	record.at, record.held = now, 0
	return held, text, shared
end

local function throttled(err)
	local held, text, shared = admit(err)
	if held == nil then
		Events.errorCount = Events.errorCount + 1
		Services.suppressedErrors = Services.suppressedErrors + 1
		return err
	end
	if held > 0 then
		err = string.format(shared and "%s\n%s: %d more of other errors held back since the last report"
			or "%s\n%s: %d more of this error held back since the last report", text, ns.Constants.DISPLAY_NAME, held)
	end
	return Events.Report(err, shared and 0 or held)
end

-- fn wrapped so its errors reach the error handler and stop there (nil stays nil): for
-- OnUpdate scripts and timer callbacks, which the client would otherwise run bare.
-- The values fn returns come back unchanged; a failing call returns nothing.
function ns.Safe(fn)
	if type(fn) ~= "function" then return nil end
	return function(...)
		return finish(xpcall(fn, throttled, ...))
	end
end

-- ---- messages -----------------------------------------------------------------

-- Several handlers may listen to one message: each gets a handle of its own unless an
-- owner is given, and an owner has one handler per message (a second replaces the first).
function ns.On(message, fn, owner)
	if type(message) ~= "string" or message == "" or type(fn) ~= "function" then return nil end
	local handle = { message = message }
	handle.key = owner ~= nil and owner or handle
	Events.Listen(message, handle.key, function(_, _, ...) return fn(...) end)
	return handle
end

function ns.Off(handle)
	if type(handle) ~= "table" or handle.message == nil then return end
	Events.Unlisten(handle.message, handle.key)
end

function ns.Fire(message, ...)
	Events.Send(message, ...)
end

-- ---- game events --------------------------------------------------------------

-- The handler is called fn(event, ...). The owner is the function itself unless a table is
-- given, so a function registered twice for one event is registered once.
function ns.RegisterEvent(event, fn, ownerOrUnit)
	if type(event) ~= "string" or event == "" or type(fn) ~= "function" then return false end
	local unit, owner
	if type(ownerOrUnit) == "string" then
		if ownerOrUnit == "" then return false end
		unit = ownerOrUnit
	else
		owner = ownerOrUnit
	end
	if owner == nil then owner = fn end
	local ok = Events.Register(event, owner, function(_, name, ...) return fn(name, ...) end, unit)
	return ok == true
end

function ns.UnregisterEvent(event, fnOrOwner, unit)
	if type(event) ~= "string" or fnOrOwner == nil then return end
	Events.Unregister(event, fnOrOwner, unit)
end

-- ---- hooks --------------------------------------------------------------------

local hooked = setmetatable({}, { __mode = "k" }) -- target -> method -> fn -> true

local function hookOnce(target, method, fn)
	if type(method) ~= "string" or method == "" or type(fn) ~= "function" then return false end
	local secure = Api.Resolve("hooksecurefunc")
	if not secure then return false end
	if target == nil then target = _G end
	if type(target) ~= "table" then return false end
	local byMethod = hooked[target]
	if not byMethod then
		byMethod = {}
		hooked[target] = byMethod
	end
	local byFn = byMethod[method]
	if not byFn then
		byFn = {}
		byMethod[method] = byFn
	end
	if byFn[fn] then return false end
	local safe = ns.Safe(fn)
	local ok
	if target == _G then
		ok = pcall(secure, method, safe)
	else
		ok = pcall(secure, target, method, safe)
	end
	if ok then byFn[fn] = true end
	return ok
end

-- Two shapes, told apart by the argument count. (label, fn) is upstream Polestar's
-- profiling wrapper, here error isolation only. (target, method, fn) is a post-hook
-- through hooksecurefunc that runs fn(...) with the original's arguments after the
-- original; it never changes arguments or results, so it cannot taint the game's code.
-- A nil target is a global function. The same fn is hooked on the same method once.
function ns.Hook(...)
	local count = select("#", ...)
	if count == 2 then
		local label, fn = ...
		if type(label) == "string" and type(fn) == "function" then return ns.Safe(fn) end
		return nil
	end
	local target, method, fn = ...
	return hookOnce(target, method, fn)
end

-- ---- timers -------------------------------------------------------------------

local function delayOf(value)
	value = tonumber(value) or 0
	if value ~= value or value < 0 then return 0 end
	return value
end

-- C_Timer.After with the callback through ns.Safe; a client without it runs fn at once.
-- -> true when it was scheduled
function ns.After(delay, fn)
	if type(fn) ~= "function" then return false end
	local after = Api.Resolve("C_Timer.After")
	if after and pcall(after, delayOf(delay), ns.Safe(fn)) then return true end
	Events.SafeCall(fn)
	return false
end

-- nil without C_Timer (or on bad arguments): there is no timer to hold.
function ns.NewTimer(delay, fn)
	local make = Api.Resolve("C_Timer.NewTimer")
	if not make or type(fn) ~= "function" then return nil end
	local ok, timer = pcall(make, delayOf(delay), ns.Safe(fn))
	if ok then return timer end
	return nil
end

function ns.NewTicker(interval, fn, iterations)
	local make = Api.Resolve("C_Timer.NewTicker")
	if not make or type(fn) ~= "function" then return nil end
	local ok, ticker = pcall(make, delayOf(interval), ns.Safe(fn), iterations)
	if ok then return ticker end
	return nil
end

-- ---- lifecycle, settings, character state ---------------------------------------

ns.OnInit = Bootstrap.OnInit
ns.OnLogin = Bootstrap.OnLogin
ns.IsLoggedIn = Bootstrap.IsLoggedIn

-- Two call shapes. (section, key, default) with section "settings" or "progress" is the
-- contract's; (path, default) is upstream Polestar's dotted path under settings
-- ("nav.arrowScale"). A first argument that is a section name and a string second
-- argument read as the first shape; Set needs the third argument to be present (nil clears).
function ns.Get(first, second, third)
	if SECTIONS[first] and type(second) == "string" then return Settings.Get(first, second, third) end
	return Settings.Get("settings", first, second)
end

function ns.Set(first, ...)
	local second, third = ...
	if select("#", ...) >= 2 and SECTIONS[first] and type(second) == "string" then
		return Settings.Set(first, second, third)
	end
	return Settings.Set("settings", first, second)
end

function ns.RegisterDefaults(section, defaults)
	return Settings.RegisterDefaults(section, defaults)
end

function ns.RegisterMigration(name, fn, opts)
	return Settings.RegisterMigration(name, fn, opts)
end

function ns.CharState()
	return SavedVars.CharState()
end

-- ---- commands, shims ------------------------------------------------------------

function ns.RegisterCommand(name, fn, help)
	if type(name) ~= "string" then error("RegisterCommand: name must be a string", 2) end
	Commands.Register(name:lower(), fn, help)
	return true
end

-- Retail has no Lite Mode and no separate gamepad interface style; the callers ask and get no.
function ns.LiteMode() return false end
function ns.GamepadUI() return false end

-- ---- parenting, debug log, error notes -------------------------------------------

-- A frame made with no parent and then set under `parent`: a frame created with a game
-- frame as its parent can leave that game frame tainted.
function ns.CreateFrameUnder(kind, name, parent, template)
	local create = Api.Resolve("CreateFrame")
	if not create then return nil end
	local frame = create(kind, name, nil, template)
	if parent then frame:SetParent(parent) end
	return frame
end

local DEBUG_LINES = 200
local debugLog, debugCount, debugNext = {}, 0, 0

local function log(text)
	debugNext = debugNext % DEBUG_LINES + 1
	debugLog[debugNext] = text
	if debugCount < DEBUG_LINES then debugCount = debugCount + 1 end
end

ns.debug = false

-- A debug line: always into the rolling log, to chat while ns.debug is on.
function ns.Debug(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	log(table.concat(parts, " "))
	if ns.debug then ns.Print("[debug]", ...) end
end

-- The last n debug lines (all kept by default), oldest first.
function ns.DebugLog(n)
	n = math.min(tonumber(n) or debugCount, debugCount)
	local out = {}
	for k = n - 1, 0, -1 do
		out[#out + 1] = debugLog[(debugNext - 1 - k) % DEBUG_LINES + 1]
	end
	return out
end

-- The errors caught this session, for a report: each message's first line and how often it
-- came, oldest first, the last MAX_ERRORS kept.
local MAX_ERRORS = 5
local errors = {}

function ns.NoteError(err, times)
	times = tonumber(times) or 1
	local message = tostring(err):match("^[^\n]*")
	log("error: " .. message .. (times > 1 and " (x" .. times .. ")" or ""))
	for i = 1, #errors do
		if errors[i].message == message then
			errors[i].count = errors[i].count + times
			return
		end
	end
	if #errors >= MAX_ERRORS then table.remove(errors, 1) end
	errors[#errors + 1] = { message = message, count = times }
end

function ns.Errors()
	return errors
end
