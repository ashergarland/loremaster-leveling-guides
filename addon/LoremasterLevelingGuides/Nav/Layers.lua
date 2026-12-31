-- Loremaster Leveling Guides Nav: Nav's own pins, drawn through ns.Pins.
-- Adapted from Polestar v0.5.0.3 (GPL-3.0-only), Nav/Layers.lua; see UPSTREAM.md.
--   nav.target  the point being guided to (world map + minimap, clamped to the rim); an
--               area target that is not a goal of spots also shows its area as a soft disc
--   nav.spots   the target's other spawn places (wp.spots), small marks; click one to
--               search there next (Nav.NextSpot -> Engine.CycleSpot); nav.spawnSpots off hides them
--   nav.areas   the regions the target's spots group into (ns.Regions), in the arrow's colour
--   the trail   (Pins.SetTrail) dots straight from the player to the target on one continent
-- nav.worldPins / nav.minimapPins switch the layers on each surface; nav.trailDots the trail.
-- With nav.hidePinsWithGuide on, hiding the guide window takes them off both surfaces.
--
-- Read only from the waypoint the Engine gave (PACK_CONTRACT 7.2): no step view,
-- no Along-the-way / While-you're-here lists, no route (Travel is not in Retail).
-- Engine members are read at call time, nil-guarded.

local _, ns = ...
local Nav = ns.Nav
local Pins = ns.Pins
if not Pins then return end
local L = ns.L

local format = string.format

local Layers = {}
Nav.layers = Layers

local TARGET, SPOTS, AREAS = "nav.target", "nav.spots", "nav.areas"

local function color(name)
	local r, g, b = Nav.RGB(name)
	return { r, g, b, 1 }
end

local function targetTooltip(tip)
	local target = Nav.GetTarget()
	if not target then return end
	tip:SetText(target.label or "")
	local dist = Nav.GetDistance()
	if dist then tip:AddLine(Nav.FormatDistance(dist), 1, 1, 1) end
end

-- The compiled guide goal the target was picked from, if any.
local function goalOf(target)
	local Engine = ns.Engine
	if type(Engine) ~= "table" or type(Engine.GetGuide) ~= "function" then return nil end
	local guide = target and target.stepIndex and Engine.GetGuide()
	local step = type(guide) == "table" and guide.steps and guide.steps[target.stepIndex]
	return step and step.goals and step.goals[target.goalIndex] or nil
end

-- The target's look (Options > Map pins): nav.targetPinSize scales it (its
-- cap on screen with it), nav.targetGlow its halo, nav.targetPulse makes the
-- halo breathe (Pins' `pulse`).
ns.RegisterDefaults("nav", { targetPinSize = 1, targetGlow = true, targetPulse = false, spawnSpots = true })
Layers.TARGET_SCALE = 1.4

function Layers.TargetLook()
	local k = tonumber(ns.Get("nav.targetPinSize")) or 1
	local glow = ns.Get("nav.targetGlow") ~= false
	return glow, glow and ns.Get("nav.targetPulse") and true or nil, k, Layers.TARGET_SCALE * k
end

local function updateTarget(world, minimap)
	local target = Nav.GetTarget()
	if not target then
		Pins.ClearLayer(TARGET)
		return
	end
	-- A goal's spawn areas are its regions (nav.areas), which cover the spot
	-- the target sits in; a gathering area's arrow leads into a subzone (no
	-- disc); any other area target shows its own disc.
	local goal = target.area and goalOf(target)
	local area = not (goal and goal.spots) and not target.areaCand and target.area or nil
	local glow, pulse, grow, scale = Layers.TargetLook()
	Pins.SetLayer(TARGET, {
		{ map = target.map, x = target.x, y = target.y, color = color("arrow"), glow = glow, icon = "map:target",
			pulse = pulse, grow = grow, area = area, tooltip = targetTooltip, priority = 100 },
	}, { world = world, minimap = minimap, edge = true, scale = scale, minimapAreas = true })
end

-- Every other spot of the target's spawn places, so the player sees where
-- else it may be and can pick where to look next; the other places it spawns
-- (`alt`) are marked fainter.
local function updateSpots(world, target, exact)
	local spots = target and target.spots
	if not (type(spots) == "table" and world) or ns.Get("nav.spawnSpots") == false then
		Pins.ClearLayer(SPOTS)
		return
	end
	local pins, n, label = {}, #spots, target.label
	local r, g, b = Nav.RGB("arrow")
	for i, s in ipairs(spots) do
		if i ~= target.spot and not (exact and s.x == target.x and s.y == target.y) then
			local alt = s.alt
			pins[#pins + 1] = {
				map = target.map, x = s.x, y = s.y, color = { r, g, b, alt and 0.5 or 0.8 },
				icon = "map:pin-small", medal = false, size = alt and 7 or exact and 12 or 9, priority = alt and 15 or 20,
				tooltip = function(tip)
					tip:SetText(label or "")
					tip:AddLine(format(L["Spot %d of %d"], i, n), 0.7, 0.7, 0.7)
					if alt then tip:AddLine(L["It also spawns here"], 0.7, 0.7, 0.7) end
					tip:AddLine(L["Click to search here next"], 0.7, 0.7, 0.7)
				end,
				onClick = function(button)
					if button == "LeftButton" then Nav.NextSpot(i) end
				end,
			}
		end
	end
	Pins.SetLayer(SPOTS, pins, { world = world, minimap = false, dense = true })
end

-- Spawn regions: the target's spots (centres with the radius that covers
-- their spawns) grouped by ns.Regions (Nav/Regions.lua), cached per spots
-- table (a new target brings a new one):
-- regions = { { c, wx, wy (its centre), hull = { wx1, wy1, ... }, members, n, alt }, ... }
local regionCache = setmetatable({}, { __mode = "k" })

local function regionsOf(map, spots)
	local cached = regionCache[spots]
	if cached ~= nil then return cached or nil end
	local C = ns.Compat
	if not (C and C.MapToWorld and ns.Regions and type(spots) == "table" and map) then return nil end
	local cs, xs, ys, rs = {}, {}, {}, {}
	for i, s in ipairs(spots) do
		local c, wx, wy = C.MapToWorld(map, s.x, s.y)
		if not c then return nil end -- not resolvable yet: try again later
		cs[i], xs[i], ys[i], rs[i] = c, wx, wy, tonumber(s.r) or 0
	end
	local regions = ns.Regions.Of(cs, xs, ys, rs)
	if not regions then
		regionCache[spots] = false
		ns.Debug("spawn regions: a target's", #spots, "spots are too many to group; no regions drawn")
		return nil
	end
	for _, rg in ipairs(regions) do
		local n, alt = 0, true
		for _, i in ipairs(rg.members) do
			n = n + (tonumber(spots[i].n) or 0)
			if not spots[i].alt then alt = false end
		end
		rg.n, rg.alt = n, alt
	end
	regionCache[spots] = regions
	return regions
end
Layers.Regions = regionsOf

local function updateAreas(world, minimap, target, exact)
	local regions = target and not exact and (world or minimap) and target.spots and regionsOf(target.map, target.spots)
	if not regions or #regions == 0 then
		Pins.ClearLayer(AREAS)
		return
	end
	local ar, ag, ab = Nav.RGB("arrow")
	local list = {}
	for _, rg in ipairs(regions) do
		list[#list + 1] = { c = rg.c, wx = rg.wx, wy = rg.wy, hull = rg.hull, areaOnly = true, color = { ar, ag, ab, rg.alt and 0.6 or 1 } }
	end
	Pins.SetLayer(AREAS, list, { world = world, minimap = minimap, minimapAreas = true })
end

-- The trail: dots straight from the player to the target, on one continent.
local function updateTrail(world, minimap)
	local target = Nav.GetTarget()
	if not (target and ns.Get("nav.trailDots") and (world or minimap)) then
		Pins.ClearTrail()
		return
	end
	local C = ns.Compat
	local pc = C and C.GetPlayerWorldPosition and C.GetPlayerWorldPosition()
	local c, wx, wy = Nav.GetTargetWorld()
	if not c or pc ~= c then
		Pins.ClearTrail()
		return
	end
	Pins.SetTrail({ { live = true, { c = c, wx = wx, wy = wy } } }, { world = world, minimap = minimap, color = color("arrow") })
end

local function surfaces()
	if Nav.PinsHiddenWithGuide() then return false, false end
	return ns.Get("nav.worldPins") and true or false, ns.Get("nav.minimapPins") and true or false
end

local highlightLayer = "nav.highlight"
local previousHighlight
function Layers:OnHighlight(target, token)
	local world, minimap = surfaces()
	if not (world or minimap) then return end
	previousHighlight = token
	Pins.SetLayer(highlightLayer, {
		{ map = target.map, x = target.x, y = target.y, color = color("arrowNear"), glow = true,
			pulse = not ns.Get("ui.reduceMotion"), icon = "map:target", priority = 101 },
	}, { world = world, minimap = minimap, edge = true, scale = 2 })
	ns.After(1, function()
		if previousHighlight == token then Pins.ClearLayer(highlightLayer) end
	end)
end

function Layers.Update()
	Pins.ClearLayer(highlightLayer)
	local world, minimap = surfaces()
	local target, engine = Nav.GetTarget(), ns.Engine
	local exact = target and engine and engine.SpotsExact and engine.SpotsExact(target)
	updateTarget(world, minimap)
	updateSpots(world, target, exact)
	updateAreas(world, minimap, target, exact)
	updateTrail(world, minimap)
end

Layers.OnTheme = Layers.Update

local function auditDisplay()
	if not ns.PlaytestRecording or not ns.PlaytestRecording() or not ns.Engine.GetGuide() then return end
	local target = Nav.GetTarget()
	local arrowShown, arrowState
	if Nav.PlaytestArrowState then arrowShown, arrowState = Nav.PlaytestArrowState() end
	local world, mini, mapOpen = Pins.PlaytestTargetState()
	local function missing(isWorld)
		if not target then return "no-destination" end
		if Nav.PinsHiddenWithGuide() then return "guide-hidden" end
		if not ns.Get(isWorld and "nav.worldPins" or "nav.minimapPins") then return "disabled" end
		if isWorld and not mapOpen then return "map-closed" end
		return "not-rendered"
	end
	ns.Fire(ns.MSG.PLAYTEST_DIAGNOSTIC, "display", {
		step = target and target.stepKey, guide = ns.Engine.GetGuideId(), uiMapId = ns.Compat.GetPlayerMapId(),
		arrowShown = arrowShown, arrowState = arrowState, worldShown = world, minimapShown = mini,
		worldReason = not world and missing(true) or nil, minimapReason = not mini and missing(false) or nil,
	})
end

function Layers.Refresh(reason)
	if reason ~= "tick" then Layers.Update() end
	auditDisplay()
end

function Layers.OnTarget()
	Layers.Update()
	auditDisplay()
end

Layers.OnSettings = Layers.OnTarget

Nav.RegisterModule(Layers)
