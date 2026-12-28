-- Polestar Retail Nav core: which point we are guiding to, and where it is
-- relative to the player. The arrow and the map pins read from here.
-- Adapted from Polestar v0.5.0.3 (GPL-3.0-only), Nav/Nav.lua; see UPSTREAM.md.
-- Contract: docs/retail/PACK_CONTRACT.md 7.2 (the `wp` shape and the Engine
-- members Nav uses) and 5.3 (Nav never advances a step: the arrival it reports
-- is for display; the Engine decides completion).
--
-- Published (ns.Nav): SetTarget(wp), Clear(), GetTarget(), Refresh(),
-- SetEnabled(bool), plus the members the arrow, pins and layers use (README.md).
-- The target is pulled from ns.Engine.GetWaypoint() on ns.MSG.WAYPOINT_CHANGED;
-- Nav announces its own changes on Nav.CONSTANTS.MSG_TARGET, never on
-- WAYPOINT_CHANGED (the Engine owns that message).
--
-- All geometry is done in world yards from ns.Compat: wx grows north, wy grows
-- west, facing 0 is north and grows counter-clockwise. A target is mapped to
-- world space once and every distance and bearing after that is plain vector
-- maths. Every Compat/Engine/Theme/Media/UI member is read at call time and
-- nil-guarded: with any of them absent Nav degrades to "no arrow".

local _, ns = ...
local L = ns.L

local type, tonumber, pcall, pairs, setmetatable = type, tonumber, pcall, pairs, setmetatable
local sqrt, atan2, pi, max, abs = math.sqrt, math.atan2 or math.atan, math.pi, math.max, math.abs
local TWO_PI = 2 * pi

local Nav = ns.NewModule("Nav")
ns.Nav = Nav

local PREFIX = ns.Constants and ns.Constants.MESSAGE_PREFIX or "POLESTAR_RETAIL_"

-- Provisional names (docs/retail/CONTRACTS.md: renaming is mechanical): every
-- Nav-wide name lives here; Pins and Layers keep their own frame-name tables.
Nav.CONSTANTS = {
	ARROW_FRAME = "PolestarRetailNavArrow",
	COMMAND_ARROW = "arrow",
	COMMAND_WAY = "way",
	MSG_TARGET = PREFIX .. "NAV_TARGET_CHANGED", -- (target|nil)
	MSG_ARRIVED = PREFIX .. "NAV_ARRIVED",       -- (target): shown arrival, display only
	-- Texture directories under the UI/Media root, as ns.Media.Path(relative) takes them.
	MEDIA_NAV = "Nav\\",
	MEDIA_MAP = "Map\\",
	MEDIA_UI = "UI\\",
	FALLBACK_TEXTURE = "Interface\\Buttons\\WHITE8X8",
}
local K = Nav.CONSTANTS

Nav.DEFAULT_RADIUS = 8 -- yards, the guide format's goto default (PACK_CONTRACT 5.3, ASSUMED)

---------------------------------------------------------------------------
-- Media: paths are built at call time from ns.Media.Path(relative) (M owns
-- it); with ns.Media absent, or no path back, a built-in Blizzard texture.
---------------------------------------------------------------------------

function Nav.MediaPath(relative)
	local M = ns.Media
	if type(M) == "table" and type(M.Path) == "function" then
		local ok, path = pcall(M.Path, relative)
		if ok and type(path) == "string" and path ~= "" then return path end
	end
	return nil
end

-- `DIR .. "name"` resolves through Media.Path when the string is built, which
-- is at call time wherever the texture is set.
local dirMeta = {
	__concat = function(a, b)
		local dir, name
		if type(a) == "table" then dir, name = a, b else dir, name = b, a end
		return Nav.MediaPath(dir.dir .. name) or K.FALLBACK_TEXTURE
	end,
	__tostring = function(d) return d.dir end,
}
function Nav.MediaDir(dir)
	return setmetatable({ dir = dir }, dirMeta)
end
Nav.MEDIA = Nav.MediaDir(K.MEDIA_NAV)

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function isSecret(v)
	local A = ns.Api
	if type(A) == "table" and type(A.IsSecret) == "function" then return A.IsSecret(v) and true or false end
	return false
end

local function number(v)
	return not isSecret(v) and type(v) == "number" and v > -math.huge and v < math.huge
end
Nav.IsNumber = number

-- Wrap an angle into (-pi, pi].
local function wrap(a)
	a = a % TWO_PI
	if a > pi then a = a - TWO_PI end
	return a
end
Nav.WrapAngle = wrap

-- A number with `places` decimals, trailing zeros dropped ("1.5", "2").
function Nav.Decimal(n, places)
	local s = string.format("%." .. (places or 1) .. "f", n)
	if s:find("%.") then s = s:gsub("0+$", ""):gsub("%.$", "") end
	return s
end

-- Yards, or metres and kilometres under nav.distanceUnit "metres".
function Nav.FormatDistance(yards)
	if type(yards) ~= "number" then return "" end
	if ns.Get("nav.distanceUnit") == "metres" then
		local m = yards * 0.9144
		if m >= 999.5 then return Nav.Decimal(m / 1000, 1) .. " km" end
		return string.format("%d m", math.floor(m + 0.5))
	end
	return string.format("%d yd", math.floor(yards + 0.5))
end

-- Battleground UI maps (Enum.UIMapType.Orphan = 6): players enter them by
-- queueing rather than travelling, so outside an instance the arrow hides
-- cleanly instead of showing "On another continent" with no dial.
local BATTLEGROUND_MAPS = {
	[1459] = true, -- Alterac Valley
	[1460] = true, -- Warsong Gulch
	[1461] = true, -- Arathi Basin
	[2524] = true, -- Darkspear Islands
}

function Nav.IsBattlegroundMap(map)
	return map ~= nil and BATTLEGROUND_MAPS[map] == true
end

ns.RegisterDefaults("nav", {
	arrow = true,
	arrowScale = 1,
	arrowAlpha = 1,
	arrowEta = true,
	-- Hiding the guide window hides the arrow too (Nav.HiddenWithGuide).
	hideArrowWithGuide = false,
	-- Hiding the guide window hides the guide's map pins too (Nav.PinsHiddenWithGuide).
	hidePinsWithGuide = false,
	-- Hiding Polestar Retail (ns.Hidden) takes the arrow unless this is on (Nav.ArrowHidden).
	keepArrowWhenHidden = false,
	worldPins = true,
	minimapPins = true,
	trailDots = true,
	arrivalSound = true,
	-- How distances read: "yards" (the game's unit) or "metres".
	distanceUnit = "yards",
	-- The arrow's colours (Theme tokens "arrow" and "arrowNear"): false = the
	-- accent far away and success near; { r, g, b } = your own.
	arrowColor = false,
	arrowNearColor = false,
	-- arrowPos: { point, relPoint, x, y } once the arrow has been dragged; nil = default spot
})

---------------------------------------------------------------------------
-- Modules (arrow, layers) register here and are told about changes.
--   module:OnTarget(target)   the target changed (may be nil)
--   module:Refresh()          situation may have changed (zone, taxi, ticker)
--   module:OnSettings()       a nav.* setting changed
--   module:OnTheme()          colours/fonts changed
---------------------------------------------------------------------------

local modules = {}

local function notify(method, ...)
	for i = 1, #modules do
		local m = modules[i]
		if m[method] then ns.SafeCall(m[method], m, ...) end
	end
end

function Nav.RegisterModule(m)
	modules[#modules + 1] = m
end

---------------------------------------------------------------------------
-- Target model
---------------------------------------------------------------------------

local enabled = true
local engineWp    -- the Engine's waypoint as last pulled (its own table)
local engineView  -- its normalized copy, what Nav shows
local override    -- point picked with Nav.SetTarget, kept until the step changes
local dismissed   -- engine waypoint hidden by Clear until the Engine moves on
local target      -- what we guide to: override, else engine waypoint
local tC, tX, tY  -- target in world space (nil until resolvable)
local arrived = false
local chimed      -- { c, x, y, leave }: the point the arrival last chimed at, until the player leaves it
local floorHint
local ticker
local lastState

-- A waypoint as Nav reads it: a copy (Nav never writes to the Engine's table),
-- with the labels the arrow uses (`kind` = the goal type `t`, `label` = `text`).
local function normalize(wp)
	if type(wp) ~= "table" then return nil end
	local v = {}
	for k, val in pairs(wp) do v[k] = val end
	v.kind = v.kind or v.t
	v.label = v.label or v.text
	return v
end

local function resolve()
	tC, tX, tY = nil, nil, nil
	local C = ns.Compat
	if not (target and type(C) == "table" and type(C.MapToWorld) == "function") then return end
	if not (number(target.map) and number(target.x) and number(target.y)) then return end
	if target.r ~= nil and (not number(target.r) or target.r <= 0) then return end
	local ok, c, x, y = pcall(C.MapToWorld, target.map, target.x, target.y)
	if not (ok and number(c) and number(x) and number(y)) then return end
	tC, tX, tY = c, x, y
end

local function samePoint(a, b)
	return a ~= nil and b ~= nil and a.map == b.map and a.x == b.x and a.y == b.y
		and a.stepIndex == b.stepIndex and a.goalIndex == b.goalIndex
end

-- While a target exists, re-check the situation once a second: hidden frames
-- run no OnUpdate, so this is what brings them back after a taxi ride or
-- leaving an instance. No C_Timer: no ticker, the events below refresh.
local function tickRefresh()
	notify("Refresh", "tick")
end

local function updateTicker()
	if target and not ticker then
		ticker = ns.NewTicker(1, tickRefresh)
	elseif not target and ticker then
		ticker:Cancel()
		ticker = nil
	end
end

local function announce()
	pcall(ns.Fire, K.MSG_TARGET, target)
end

local function apply(shouldAnnounce)
	local new = override
	if not new and enabled and not dismissed then new = engineView end
	if not enabled then new = override end
	if new == target then return end
	-- The same area goal moving on to another of its spawn areas stays arrived
	-- while the player is near it (Nav.Sample); anything else re-arms.
	arrived = false
	if not new then chimed = nil end
	target = new
	resolve()
	updateTicker()
	notify("OnTarget", target)
	if shouldAnnounce then announce() end
end

local function pullEngine()
	local E = ns.Engine
	local wp
	if type(E) == "table" and type(E.GetWaypoint) == "function" then
		local ok, got = pcall(E.GetWaypoint)
		if ok then wp = got end
	end
	if wp == engineWp and engineView then
		-- The Engine may rewrite the same table in place: copy it over, keeping
		-- the view (and an arrival on it) the same table.
		for k in pairs(engineView) do
			if k ~= "roam" and wp[k] == nil then engineView[k] = nil end
		end
		for k, val in pairs(wp) do engineView[k] = val end
		engineView.kind = engineView.kind or engineView.t
		engineView.label = engineView.label or engineView.text
		if target == engineView then resolve() end
		return
	end
	if dismissed and not samePoint(wp, engineWp) then dismissed = false end
	engineWp = wp
	engineView = normalize(wp)
end

-- Point the arrow at `wp` (the contract's shape: map, x, y, r?, text?, ...)
-- until the step changes. Legacy positional form: SetTarget(map, x, y, label).
-- -> the target Nav now shows, or false for a bad point.
function Nav.SetTarget(wp, ...)
	if type(wp) ~= "table" then
		local x, y, label = ...
		wp = { map = wp, x = x, y = y, text = label }
	end
	local map, x, y = tonumber(wp.map), tonumber(wp.x), tonumber(wp.y)
	if not (map and x and y) then return false end
	local v = normalize(wp)
	v.map, v.x, v.y = map, x, y
	v.kind = v.kind or "manual"
	v.label = (v.label and v.label ~= "") and v.label or L["Waypoint"]
	v.r = number(v.r) and v.r > 0 and v.r or Nav.DEFAULT_RADIUS
	local E = ns.Engine
	if v.stepIndex == nil and type(E) == "table" and type(E.GetStepIndex) == "function" then
		local ok, idx = pcall(E.GetStepIndex)
		if ok then v.stepIndex = idx end
	end
	override = v
	apply(true)
	return override
end

-- Drops the picked point and hides the Engine's waypoint until the Engine
-- announces a different one or the step changes.
function Nav.Clear()
	override = nil
	dismissed = engineWp ~= nil
	apply(true)
end
Nav.ClearTarget = Nav.Clear

-- Drops the picked point only: the Engine's waypoint (if any) is guided to again.
function Nav.ReleaseTarget()
	if not override then return end
	override = nil
	apply(true)
end

function Nav.GetTarget()
	return target
end

local highlightToken = 0
function Nav.HighlightTarget()
	if not target or ns.Get("ui.waypointHighlight") == false then return false end
	highlightToken = highlightToken + 1
	notify("OnHighlight", target, highlightToken)
	return true
end

function Nav.GetOverride()
	return override
end

function Nav.IsOverride()
	return override ~= nil and target == override
end

function Nav.SetEnabled(on)
	on = on ~= false
	if on == enabled then return end
	enabled = on
	apply(true)
	notify("Refresh", "enabled")
end

function Nav.IsEnabled()
	return enabled
end

-- Situation may have changed. Called without a reason it also reads the
-- Engine's waypoint again (the pull of the contract).
function Nav.Refresh(reason)
	if reason == nil then
		pullEngine()
		apply(true)
	end
	notify("Refresh", reason)
end

-- World position of the target: continentID, wx, wy; nil if unresolved.
function Nav.GetTargetWorld()
	if target and not tC then resolve() end
	return tC, tX, tY
end

---------------------------------------------------------------------------
-- Situation sampling. Allocation-free: called from throttled OnUpdates.
--
-- Nav.Sample([ux, uy, uc, pf]) -> state, distance, relAngle, dNorth, dWest
--   state: "none" | "instance" | "taxi" | "unknown" | "far" | "travel"
--          | "arrived" | "search" (reached a spot of an area objective: look
--          around here) | "nopos" (the client gives no player position here)
--   `ux, uy, uc, pf`: the caller's own unit-source reading (world yards,
--   continent id, facing) when it has one this frame; else ns.Compat's.
--   An area target (`area`, yards: a spawn area) is reached anywhere inside it
--   plus its arrival radius `r`, and its distance is to the area's edge.
--   relAngle: radians relative to facing, counter-clockwise positive (nil when
--   the facing is unknown). "arrived" is for display only (5.3): the Engine
--   completes the goal.
---------------------------------------------------------------------------

local SAME_POINT = 1 -- yards: goals at one NPC or object are at the same point (chimed)

local function leaveRadius(r, search)
	return r + (search and 5 or max(5, r * 0.5))
end

local function playArrival(here, r)
	if here then
		if chimed and chimed.c == tC and (chimed.x - tX) ^ 2 + (chimed.y - tY) ^ 2 <= SAME_POINT * SAME_POINT then return end
		r = r or Nav.DEFAULT_RADIUS
		chimed = { c = tC, x = tX, y = tY, leave = leaveRadius(r, target.search) }
	end
	if not ns.Get("nav.arrivalSound") or not ns.Get("nav.arrow") then return end
	if Nav.HiddenWithGuide() or Nav.ArrowHidden() then return end
	local play, kit = rawget(_G, "PlaySound"), rawget(_G, "SOUNDKIT")
	if type(play) == "function" then
		pcall(play, (type(kit) == "table" and kit.MAP_PING) or 3175, "SFX")
	end
end

local function toward(C, px, py, ax, ay, pf)
	local dn, dw = ax - px, ay - py
	local angle
	local facing = pf
	if facing == nil and type(C.GetPlayerFacing) == "function" then
		local ok, f = pcall(C.GetPlayerFacing)
		if ok and number(f) then facing = f end
	end
	if facing then angle = wrap(atan2(dw, dn) - facing) end
	return sqrt(dn * dn + dw * dw), angle, dn, dw
end

local function sample(ux, uy, uc, pf)
	floorHint = nil
	if not target then return "none" end
	local C = ns.Compat
	if type(C) ~= "table" then return "unknown" end
	if C.IsInInstance and C.IsInInstance() then return "instance" end
	if Nav.IsBattlegroundMap(target.map) then return "instance" end
	if C.IsOnTaxi and C.IsOnTaxi() then return "taxi" end
	if not tC then
		resolve()
		if not tC then return "unknown" end
	end
	local ok, pc, px, py
	if number(uc) and number(ux) and number(uy) then
		ok, pc, px, py = true, uc, ux, uy
	elseif type(C.GetPlayerWorldPosition) == "function" then
		ok, pc, px, py = pcall(C.GetPlayerWorldPosition)
	end
	if not (ok and number(pc) and number(px) and number(py)) then return "nopos" end
	-- Left the point the arrival chimed at: the next arrival there chimes again.
	if chimed and (pc ~= chimed.c or (px - chimed.x) ^ 2 + (py - chimed.y) ^ 2 > chimed.leave * chimed.leave) then chimed = nil end

	-- A gathering area (the Engine's waypoint `areaCand`): arrived anywhere in
	-- it (Engine.InArea), and the arrow rests there (`roam`: no needle).
	local ac = target.areaCand
	local E = ns.Engine
	if ac and type(E) == "table" and type(E.InArea) == "function" then
		local read, inside = pcall(E.InArea, target, pc, px, py)
		if read and inside then
			target.roam = true
			if Nav.roamArea ~= ac then
				Nav.roamArea = ac
				playArrival()
			end
			arrived = true
			return "arrived", 0
		end
	end
	if target.roam or Nav.roamArea then
		target.roam, Nav.roamArea = nil, nil
		arrived = false
	end

	if pc ~= tC then arrived = false return "far" end
	local dist, angle, dn, dw = toward(C, px, py, tX, tY, pf)
	local area = tonumber(target.area)
	if area and area > 0 then dist = dist > area and dist - area or 0 end
	local r = number(target.r) and target.r or Nav.DEFAULT_RADIUS
	if target.via then
		-- A via is a place on the way, no arrival: the Engine moves on by itself.
		return "travel", dist, angle, dn, dw
	end
	if arrived then
		if dist > leaveRadius(r, target.search) then arrived = false end
	elseif dist <= r then
		arrived = true
		if area and area > 0 then playArrival() else playArrival(true, r) end
		pcall(ns.Fire, K.MSG_ARRIVED, target)
	end
	if target.search then
		if arrived then return "search", 0 end
		return "travel", max(0, dist - r), angle, dn, dw
	end
	if arrived then return "arrived", dist, angle, dn, dw end
	return "travel", dist, angle, dn, dw
end

function Nav.Sample(ux, uy, uc, pf)
	local state, dist, angle, dn, dw = sample(ux, uy, uc, pf)
	lastState = state
	return state, dist, angle, dn, dw
end

-- The state of the last Nav.Sample (display only), and whether it showed an arrival.
function Nav.LastState() return lastState end
function Nav.IsArrived() return arrived and target ~= nil end

-- "up" or "down" near a target on another floor: Retail gives no reliable
-- heights here (PORT_AUDIT 3.2), so Nav never has one.
function Nav.FloorHint() return floorHint end

-- States in which nothing is drawn at all.
function Nav.IsHiddenState(state)
	return state == "none" or state == "instance" or state == "taxi" or state == "unknown"
end

-- The target relative to the player: dNorth, dWest in yards (same continent
-- only, nil otherwise).
function Nav.TargetOffset()
	if not target then return nil end
	local C = ns.Compat
	if not (type(C) == "table" and type(C.GetPlayerWorldPosition) == "function") then return nil end
	if not tC then
		resolve()
		if not tC then return nil end
	end
	local ok, pc, px, py = pcall(C.GetPlayerWorldPosition)
	if not (ok and number(pc) and number(px) and number(py)) or pc ~= tC then return nil end
	return tX - px, tY - py
end

-- Straight-line yards to the target; to an area target's edge, 0 inside it.
function Nav.GetDistance()
	local state = Nav.Sample()
	if Nav.IsHiddenState(state) then return nil end
	local dn, dw = Nav.TargetOffset()
	if not dn then return nil end
	local d, area = sqrt(dn * dn + dw * dw), tonumber(target.area)
	if area and area > 0 then d = d > area and d - area or 0 end
	return d
end

-- An area objective's target (the Engine's waypoint with `spots`): ask the
-- Engine to move it on to the next spot, or to spot `index`. True if it did.
function Nav.NextSpot(index)
	local t, E = target, ns.Engine
	if not (t and t.spots and t == engineView and type(E) == "table" and type(E.CycleSpot) == "function") then return false end
	local ok, got = pcall(E.CycleSpot, t.stepIndex, t.goalIndex, index)
	return ok and got ~= nil
end

-- Display name of the target's zone (shown when it is on another continent).
function Nav.GetTargetZoneName()
	if not target then return nil end
	local C = ns.Compat
	local name = type(C) == "table" and type(C.GetMapName) == "function" and C.GetMapName(target.map)
	return name or target.zoneName
end

---------------------------------------------------------------------------
-- What hides the arrow and the pins
---------------------------------------------------------------------------

local function guideWindowOn()
	local UI = ns.UI
	if type(UI) == "table" and type(UI.IsShown) == "function" then
		local ok, shown = pcall(UI.IsShown)
		if ok then return shown and true or false end
	end
	return true
end

-- Whether hiding the guide window hides the arrow now: only with
-- nav.hideArrowWithGuide on.
function Nav.HiddenWithGuide()
	return not guideWindowOn() and ns.Get("nav.hideArrowWithGuide") and true or false
end

-- Polestar Retail hidden (ns.Hidden): the arrow goes with it unless kept.
function Nav.ArrowHidden()
	return ns.Hidden() and not ns.Get("nav.keepArrowWhenHidden")
end

-- The same for the guide's pins on the world map and the minimap.
function Nav.PinsHiddenWithGuide()
	return not guideWindowOn() and ns.Get("nav.hidePinsWithGuide") and true or false
end

-- A command that asked for the arrow while something hides it still takes
-- effect: says why nothing shows yet.
function Nav.SayGuideHidden()
	if Nav.ArrowHidden() then
		ns.Print(L["The arrow is hidden with the addon."])
	elseif Nav.HiddenWithGuide() then
		ns.Print(L["The guide is hidden and \"Hide the arrow with the guide\" is on, so the arrow is hidden too."])
	end
end

function Nav.ToggleArrow()
	ns.Set("nav.arrow", not ns.Get("nav.arrow"))
	if ns.Get("nav.arrow") then Nav.SayGuideHidden() end
end

---------------------------------------------------------------------------
-- Wiring
---------------------------------------------------------------------------

-- STEP_CHANGED / GUIDE_CHANGED drop a picked point or a dismissal. The Engine
-- fires them before it stores the new step's waypoint (WAYPOINT_CHANGED
-- follows, and only when the waypoint differs), so the new target is taken
-- from that WAYPOINT_CHANGED, or after the dispatch when none comes.
local pendingStep = false

local function settleStep()
	if not pendingStep then return end
	pendingStep = false
	pullEngine()
	apply(true)
end

ns.On(ns.MSG.WAYPOINT_CHANGED, function()
	pullEngine()
	if override then return end
	pendingStep = false
	apply(true)
end)

local function stepMoved()
	if override == nil and not dismissed then return end
	override, dismissed = nil, false
	if pendingStep then return end
	pendingStep = true
	ns.After(0, settleStep)
end
ns.On(ns.MSG.STEP_CHANGED, stepMoved)
ns.On(ns.MSG.GUIDE_CHANGED, stepMoved)

ns.On(ns.MSG.SETTING_CHANGED, function(path)
	if path == "" or path == "nav" or (type(path) == "string" and path:sub(1, 4) == "nav.") then
		notify("OnSettings")
	elseif path == "ui.reduceMotion" or path == "ui.waypointHighlight" then
		notify("OnSettings")
	elseif path == "ui.shown" or path == "ui" then
		notify("Refresh", "ui")
	end
end)
ns.On(ns.MSG.HIDDEN_CHANGED, function() notify("Refresh", "hidden") end)

local function situationChanged()
	if target and not tC then resolve() end
	notify("Refresh", "event")
end
for _, event in ipairs({
	"PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS",
	"PLAYER_CONTROL_LOST", "PLAYER_CONTROL_GAINED",
}) do
	ns.RegisterEvent(event, situationChanged)
end

ns.OnInit(function()
	Nav.ReadPalette()
	Nav.PaletteMoved()
	local T = ns.Theme
	if type(T) == "table" and type(T.OnChanged) == "function" then
		pcall(T.OnChanged, function()
			Nav.ReadPalette()
			-- A live repaint (a slider dragged) changes colours alone: when
			-- none of Nav's moved, nothing Nav shows changes either.
			if not Nav.PaletteMoved() and type(T.LiveChanged) == "function" and T.LiveChanged() then return end
			notify("OnTheme")
		end)
	end
	notify("OnTheme")
	notify("OnSettings")
end)

ns.OnLogin(function()
	pullEngine()
	apply(false)
end)

---------------------------------------------------------------------------
-- Commands: /llg arrow [show|hide|reset], /llg way x y [label]
---------------------------------------------------------------------------

ns.RegisterCommand(K.COMMAND_ARROW, function(rest)
	local arg = (rest or ""):lower()
	if arg == "reset" then
		ns.Set("nav.arrowPos", nil)
	elseif arg == "show" or arg == "hide" then
		ns.Set("nav.arrow", arg == "show")
		if arg == "show" then Nav.SayGuideHidden() end
	else
		Nav.ToggleArrow()
	end
end, L["Waypoint arrow: show, hide, reset"])

-- Two whitespace-separated coordinates take decimal points ("45.5 30.2") or a
-- decimal comma in both ("45,5 30,2"); otherwise a comma separates x and y
-- ("45,30", "45, 30 Camp"). A decimal comma in only one is refused: either
-- guess can point the arrow at a plausible wrong spot.
local function parseWay(s)
	local x, y, label = s:match("^%s*(%d+[,%.]?%d*)%s+(%d+[,%.]?%d*)(.*)$")
	if x and (label == "" or label:match("^%s")) then
		if (x:find("%d,%d") ~= nil) ~= (y:find("%d,%d") ~= nil) then return end
		x, y = x:gsub(",", "."), y:gsub(",", ".")
	else
		x, y, label = s:match("^%s*([%d%.]+)[%s,]+([%d%.]+)(.*)$")
	end
	return tonumber(x), tonumber(y), label and label:match("^%s*(.-)%s*$")
end
Nav.ParseWay = parseWay

ns.RegisterCommand(K.COMMAND_WAY, function(rest)
	local x, y, label = parseWay(rest or "")
	if x and y and (x > 100 or y > 100) then x = nil end
	if not (x and y) then
		if (rest or ""):match("^%s*$") then
			Nav.Clear()
		else
			ns.Print(L["Usage: /llg way <x> <y> [label]"])
		end
		return
	end
	local C = ns.Compat
	local map = type(C) == "table" and type(C.GetPlayerMapPosition) == "function" and C.GetPlayerMapPosition()
	if not map then
		ns.Print(L["No position here: the game gives none in instances and on some maps."])
		return
	end
	if Nav.SetTarget({ map = map, x = x, y = y, text = label ~= "" and label or nil }) then Nav.SayGuideHidden() end
end, L["Point the arrow at x y on your current map (no argument clears it)"])
