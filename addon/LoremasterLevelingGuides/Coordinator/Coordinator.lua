-- Loremaster Leveling Guides coordinator: mode policy, route advance and guide selection (PACK_CONTRACT
-- 4.9.1, 6.2.1, 7.2). The Coordinator is the SOLE route-advance authority: the Engine only
-- emits GUIDE_FINISHED(guideId, runId). Gameplay stays under player control: starting a
-- guide never accepts, turns in or moves anything, a manual skip is never credit, and Chromie
-- Time is never changed here. State is per character (ns.CharState().coordinator, no names or
-- GUIDs); the mode is an account preference. Packs/Guides/Engine/Catalog data are read at
-- call time (PACK_CONTRACT 7.1).
--
--   GetMode() SetMode(mode)           Start(guideId, opts) -> ok, err      StartRoute(routeId, opts)
--   Resume() -> ok, err               Next() -> ok, err                    Revisit() -> ok, err
--   /llg start route:live-starter     Current().starter -> live quest/waypoint or waiting text, never guide credit
--   SetOptionalGroup(guideId, groupId, enabled)  GetOptionalGroups(guideId) -> { [groupId] = bool }  IsOptionalGroupEnabled
--   SetRouteOptional(routeId, groupId, enabled)  IsDone(guideId)  Pick(routeId)  Offer(guideId)

local _, ns = ...

local Coordinator = ns.NewModule("Coordinator")
ns.Coordinator = Coordinator

Coordinator.CONSTANTS = {
	DEFAULT_MODE = "leveling",
	MODES = { leveling = true, loremaster = true },
	PREF_GROUP = "coordinator",
	PREF_MODE = "coordinator.mode",
	COMMANDS = { mode = "mode", start = "start", resume = "resume", next = "next", revisit = "revisit" },
	WALK_LIMIT = 64,
	PREREQ_DEPTH = 8,
	STORY_LEVEL = 30,
	HYJAL_OPENING = "llg-official-guides/ach-4870-crit-39566",
	STORIES = {
		{ id = "old-world", title = "Cataclysm: Old World Stories" },
		{ id = "five-zones", title = "Cataclysm: The Five Zones" },
	},
	WORLD_ROUTES = { Horde = "route:kalimdor-horde-leveling", Alliance = "route:eastern-kingdoms-alliance-leveling" },
	FIVE_ROUTES = { Horde = "route:cataclysm-horde-five-zones", Alliance = "route:cataclysm-alliance-five-zones" },
	TEXT = {
		complete = "Personal story complete. Check Warband credit in Browse Loremaster.",
		skipped = "Only skipped quests remain.",
		required = "Finish the required steps in this chapter first.",
		noSkips = "No skipped quests to revisit.",
		unresolved = "Personal progress unverified; /llg resume to recheck",
		wrongMode = "Select the matching mode first",
		offer = "Next: %s (/llg next)",
		noEngine = "engine unavailable",
		noGuide = "unknown guide",
		noRoute = "unknown route",
		startFailed = "Cannot start %s: %s",
		noPick = "no applicable guide",
		noNext = "No eligible next chapter; current chapter kept",
		nothing = "nothing to resume",
		badMode = "mode must be leveling or loremaster",
		badGroup = "unknown optional group",
		usageStart = "usage: /llg start <guide id|route id>",
	},
}
local K = Coordinator.CONSTANTS

local sessionState = { optionalGroups = {}, routeOptional = {} }
local sessionMode
local liveStatus -- never persist client text, points or a synthetic Engine guide
local nearbyScope, skipScope
local handled = {} -- "guideId#runId" handled this session (Engine run counters may reset on reload)

------------------------------------------------------------------------------
-- State
------------------------------------------------------------------------------

local function state()
	local ok, progress = pcall(function() return ns.CharState and ns.CharState() end)
	if not ok or type(progress) ~= "table" then return sessionState end
	local s = progress.coordinator
	if type(s) ~= "table" then s = {} progress.coordinator = s end
	if type(s.optionalGroups) ~= "table" then s.optionalGroups = {} end
	if type(s.routeOptional) ~= "table" then s.routeOptional = {} end
	return s
end

local function catalog() return ns.Catalog end

local function guideDef(id)
	local guides = ns.Guides
	if guides and guides.Get then
		local ok, def = pcall(guides.Get, id)
		if ok and type(def) == "table" then return def end
	end
	return nil
end

local function guideExists(id)
	if type(id) ~= "string" then return false end
	if guideDef(id) then return true end
	local c = catalog()
	return c ~= nil and c.Get("guide", id) ~= nil
end

local function contains(list, value)
	for _, item in ipairs(list or {}) do if item == value then return true end end
	return false
end

------------------------------------------------------------------------------
-- Mode
------------------------------------------------------------------------------

function Coordinator.GetMode()
	if sessionMode then return sessionMode end
	local mode
	local ok, v = pcall(ns.Get, K.PREF_MODE, nil)
	if ok then mode = v end
	if not K.MODES[mode or ""] then mode = K.DEFAULT_MODE end
	return mode
end

local function syncEngine(mode)
	local engine = ns.Engine
	if engine and engine.SetMode then
		local current = engine.GetMode and engine.GetMode()
		if current ~= mode then pcall(engine.SetMode, mode) end
	end
end

function Coordinator.SetMode(mode)
	if not K.MODES[mode or ""] then return false, K.TEXT.badMode end
	local previous = Coordinator.GetMode()
	sessionMode = mode
	pcall(ns.Set, K.PREF_MODE, mode)
	syncEngine(mode)
	if state().starter and ns.Engine and ns.Engine.RefreshStarter then ns.Engine.RefreshStarter() end
	if previous ~= mode then ns.Fire(ns.MSG.MODE_CHANGED, mode, previous) end
	return true
end

------------------------------------------------------------------------------
-- Optional groups
------------------------------------------------------------------------------

local function declaredGroups(guideId)
	local def = guideDef(guideId)
	return def and type(def.optionalGroups) == "table" and def.optionalGroups or nil
end

function Coordinator.IsOptionalGroupEnabled(guideId, groupId)
	local per = state().optionalGroups[guideId]
	return per ~= nil and per[groupId] == true
end

-- Map { [groupId] = boolean } over the groups the guide declares (PACK_CONTRACT 7.2).
function Coordinator.GetOptionalGroups(guideId)
	local out = {}
	for _, g in ipairs(declaredGroups(guideId) or {}) do
		if type(g) == "table" and g.id then out[g.id] = Coordinator.IsOptionalGroupEnabled(guideId, g.id) end
	end
	return out
end

local function refreshEngine()
	local engine = ns.Engine
	if engine and engine.Refresh then pcall(engine.Refresh) end
end
function Coordinator.SetOptionalGroup(guideId, groupId, enabled)
	local known = false
	for _, g in ipairs(declaredGroups(guideId) or {}) do if g.id == groupId then known = true end end
	if not known then return false, K.TEXT.badGroup end
	local s = state()
	s.optionalGroups[guideId] = s.optionalGroups[guideId] or {}
	s.optionalGroups[guideId][groupId] = enabled == true or nil
	refreshEngine()
	return true
end

function Coordinator.SetRouteOptional(routeId, groupId, enabled)
	local c = catalog()
	local route = c and c.Get("route", routeId)
	if not route then return false, K.TEXT.noRoute end
	local known = false
	for _, g in ipairs(route.optionalGroups or {}) do if g.id == groupId then known = true end end
	if not known then return false, K.TEXT.badGroup end
	local s = state()
	s.routeOptional[routeId] = s.routeOptional[routeId] or {}
	s.routeOptional[routeId][groupId] = enabled == true or nil
	refreshEngine()
	return true
end

local function routeGroupEnabled(routeId, groupId)
	local per = state().routeOptional[routeId]
	return per ~= nil and per[groupId] == true
end

------------------------------------------------------------------------------
-- Selection
------------------------------------------------------------------------------

-- Old `done` entries include credit skips and manual Next. Never trust them.
-- Only non-quest actions need receipts: persist confirmed stable step keys,
-- never a guide-wide success flag or an index into a previous pack.
local function satisfied(id, work)
	if work.unverified then return false end
	if work.completion.total > 0 and work.completion.state ~= "complete" then return false end
	local receipts = state().actions
	for key in pairs(work.actions) do
		if not (receipts and receipts[id] and receipts[id][key]) then return false end
	end
	return work.completion.total > 0 or next(work.actions) ~= nil
end

function Coordinator.SkipScope(id)
	if skipScope and skipScope.guideId == id then return skipScope end
end

local function currentSkips()
	local engine = ns.Engine
	if not engine or not skipScope then return end
	if state().parked and engine.SkipPlan then return engine.SkipPlan(skipScope) end
	if engine.CurrentSkips then return engine.CurrentSkips() end
end

function Coordinator.SkippedChapter()
	local skips = currentSkips()
	return skips and skips.first
end

function Coordinator.PreviewSteps(id)
	local engine, receipts = ns.Engine, state().actions
	if engine and engine.PreviewSteps then
		local skips = skipScope and id == state().guideId and currentSkips()
		if skipScope and not skips then
			for _, guideId in ipairs(skipScope.ids) do
				if id == guideId then skips = currentSkips() break end
			end
		end
		return engine.PreviewSteps(id, skips, receipts and receipts[id])
	end
end

function Coordinator.IsDone(id)
	local s, c = state(), catalog()
	local work = c and c.Personal(id, currentSkips())
	if work and satisfied(id, work) then return "finished" end
	if work and work.deferred then return "skipped" end
	if s.skipped and s.skipped[id] then return "skipped" end
end

local function access(record, expansion, continuing, campaign)
	local c = catalog()
	local ok, why = c.Startable(record.expansion or expansion, record.coverage)
	if not ok then return false, why end
	if record.entry and record.entry.expansion and not c.Startable(record.entry.expansion, record.coverage) then
		return false, "not available yet"
	end
	local eligibility, reasons = c.Eligibility(record, continuing, campaign)
	if eligibility ~= "met" then
		local gate = c.ChromieGateOf(record)
		return false, gate and gate.text or reasons[1] or K.TEXT.unresolved
	end
	return true
end

-- A direct route ID must have a legal entry too. Once selected, revalidate
-- that same entrance, never silently switch to another starter on reload.
local function routeAccess(route, mode, entryId, continuing, campaign)
	if not route then return false, K.TEXT.noRoute end
	if route.mode ~= mode then return false, K.TEXT.wrongMode end
	local ok, why = access(route, nil, continuing)
	if not ok then return false, why end
	local kind = route.entry and route.entry.kind
	local linked
	for _, entry in ipairs(catalog().Entries(nil, true)) do
		if contains(entry.routes, route.id) then
			linked = true
			if (not entryId or entry.id == entryId) and (kind ~= "start" and kind ~= "chromie" or kind == entry.kind) then
				ok, why = access(entry, route.expansion, continuing, campaign)
				if ok then return true, nil, entry.id end
			end
		end
	end
	if linked or entryId then return false, why or "no eligible entry" end
	return true
end

local function guideAccess(id, mode, route, campaign, alternate)
	local c, def = catalog(), guideDef(id)
	if not (c and def) then return false, K.TEXT.noGuide end
	local rec = c.Get("guide", id) or def
	local zone = rec.zoneId and c.Get("zone", rec.zoneId)
	-- A Classic chapter may have no expansion. Inherit only while walking
	-- an actual reference of this route, never from another guide on its map.
	local expansion = rec.expansion or def.expansion or (zone and zone.expansion) or (route and route.expansion)
	local ok, why = c.Startable(expansion, rec.coverage or def.coverage)
	if not ok then return false, why end
	if expansion ~= "cataclysm" then
		local path = c.Campaign(expansion, c.Player().faction)
		local lore = path and mode == "loremaster" and route and
			route.id == path.routeId:gsub("%-leveling$", "-loremaster") and route.expansion == expansion
		if not path or (mode == "leveling" and path ~= campaign)
			or not alternate and not lore and not path.guides[id] and not (path == campaign and (id == path.travel or id == path.chromie or path.intro and path.intro[id])) then
			return false, "Choose a matching leveling guide"
		end
	end
	if def.expansion and def.expansion ~= expansion or zone and zone.expansion and zone.expansion ~= expansion
		or def.entry and def.entry.expansion and def.entry.expansion ~= expansion then return false, "check expansion" end
	if rec.faction and rec.faction ~= "both" and rec.faction ~= c.Player().faction then return false, "check faction" end
	if (def.modes and not contains(def.modes, mode)) or (def.mode and def.mode ~= mode)
		or (rec.modes and not contains(rec.modes, mode)) then return false, K.TEXT.wrongMode end
	if c.Matches(id) ~= true then return false, "check faction, race or class" end
	return true
end

local function blocked(why)
	return { blockers = { { why = "unavailable", reasons = { why } } }, reason = why }
end

local function fromCapital(route)
	return route and route.mode == "leveling" and route.faction and route.id == "route:chromie-" .. route.faction:lower()
end

local function cataclysmEntry(route, entry)
	local spec = entry and entry.eligibility and entry.eligibility.chromie
	return spec and spec.optionId == catalog().CONSTANTS.CHROMIE_OPTION_IDS.cataclysm and spec.expansion == "cataclysm"
		and entry.kind == "chromie" and entry.expansion == "cataclysm" and entry.faction == route.faction
		and route.expansion == "cataclysm" and route.entry and route.entry.kind == "chromie"
end

local function hyjalPickup(guide, quest, detail, board)
	for _, step in ipairs(guide and guide.steps or {}) do
		for _, goal in ipairs(step.goals) do
			if goal.t == "accept" and goal.quest == quest and goal.map and goal.x and goal.y then
				local point = board and goal.wp == board.legacy and board or goal
				local action = board and board.action or ns.L("Accept: %s", goal.title or step.title)
				return { title = "Mount Hyjal", text = action .. "\n" .. detail,
					instruction = action, detail = detail, travel = step.key, pickup = quest,
					destination = board and board.name or "Emissary Windsong",
					waypoint = { map = point.map, x = point.x, y = point.y } }
			end
		end
	end
end

local function checkFiveEntry(pick)
	if pick.guideId ~= K.HYJAL_OPENING then return pick end
	local c = catalog()
	local allowed, why, quest, board = c.HyjalEntry()
	if allowed then return pick end
	local guide = quest and guideDef(pick.guideId)
	local approach = hyjalPickup(guide, quest, why, board)
	if not approach then return blocked(why) end
	local hold = blocked(approach.text)
	hold.approach = approach
	return hold
end

-- A target limits a chapter selection to that guide and its actual providers.
-- A flat route without a target owns the entire ordered scope. Previewing
-- either kind of selection does not change the current journey or engine.
local function plan(routeId, mode, entryId, target, skipped, previousOption, campaign)
	local c = catalog()
	if not c then return blocked(K.TEXT.noRoute) end
	local route = routeId and c.Get("route", routeId)
	if route and routeId == K.FIVE_ROUTES[route.faction] then
		local level = c.Player().level
		if not level or level < K.STORY_LEVEL then return blocked("Reach level 30 to start the five zones") end
	end
	local list, work, nearbyRefs = {}, {}, {}
	local capital = fromCapital(route)
	local resume = route and route.faction and routeId == "route:chromie-" .. route.faction:lower() .. "-resume"
	local option = c.CONSTANTS.CHROMIE_OPTION_IDS.cataclysm
	local continuing = (capital or resume) and mode == "leveling" and not target and previousOption == option
		and entryId == "entry:chromie-cataclysm-" .. route.faction:lower() and route.expansion == "cataclysm"
	local entered = campaign and previousOption == campaign.optionId
	local alternate = campaign and campaign.port and routeId ~= campaign.routeId and routeId == c.DragonEntry(campaign, c.Player())
	if entered then continuing = "entered" end
	if capital or resume then
		local journey = state().journey
		if journey and journey.routeId == c.LiveRoute.id then
			local live, why = c.LiveStarter(journey.starter)
			if not live or not live.exit or live.faction ~= route.faction then
				return blocked(why or (live and live.text) or "Check starter exit")
			end
		end
		if c.ExilesReachInProgress() == true then return blocked(c.CONSTANTS.CHROMIE_TEXT.campaign) end
	end
	if routeId then
		local selectedTimeline = campaign and campaign.chromie and c.ChromieGate(campaign).active
		local visiting = campaign and not alternate and campaign.activeOpener and not entered and not selectedTimeline
		local ok, why, selected = routeAccess(route, mode, entryId, visiting and "visit" or continuing, campaign)
		if not ok then return blocked(why) end
		entryId = selected
		local approach = campaign and campaign.approach
		local qs = ns.QuestState
		local pastApproach = approach and qs and (qs.IsOnQuest(campaign.firstQuest) == true or qs.IsCompleted(campaign.firstQuest) == true)
		local port = campaign and campaign.port
		local pastPort = port and qs and (qs.IsOnQuest(campaign.portQuest) == true or qs.IsCompleted(campaign.portQuest) == true)
		for n, ref in ipairs(route.guides or {}) do
			if visiting and n > 1 then break end
			if campaign and not alternate and n > (entered and campaign.last or campaign.tripIndex) then break end
			local passed = not alternate and entered and n <= campaign.tripIndex or pastApproach and ref.guide == approach
				or pastPort and ref.guide == port
				or selectedTimeline and ref.guide == campaign.chromie
			if not passed then
				nearbyRefs[#nearbyRefs + 1] = ref
				if not ref.optionalGroup or routeGroupEnabled(routeId, ref.optionalGroup) then
					if not ref.guide or work[ref.guide] then return blocked(K.TEXT.noGuide) end
					list[#list + 1] = ref.guide
					work[ref.guide] = true
				end
			end
		end
		if target and not work[target] then return blocked(K.TEXT.noGuide) end
	elseif target then list[1] = target end
	if #list == 0 then return blocked(K.TEXT.noPick) end
	local pick = { mode = mode, entryId = entryId, routeId = routeId, targetId = target, skipped = skipped,
		blockers = {}, done = 0, total = 0 }
	pick.skipScope = { ids = list, skipped = skipped }
	local engine = ns.Engine
	local skips = engine and engine.SkipPlan and engine.SkipPlan(pick.skipScope)
	local start, segment = c.ExilesStart(route)
	local open = {}
	for _, id in ipairs(list) do
		local ok, why = guideAccess(id, mode, route, campaign, alternate)
		if not ok then return blocked(why) end
		local w = c.Personal(id, skips)
		work[id] = w
		if not target or id == target then
			pick.total = pick.total + 1
			-- A prior run's travel receipt cannot substitute for landing on
			-- this trip; beginCampaign checks arrival before entering the route.
			if not (campaign and not alternate and id == campaign.travel) and satisfied(id, w) then
				pick.done = pick.done + 1
				if #open == 0 then pick.lastFinished = id end
			else open[#open + 1] = id end
		end
	end
	if start then
		local entry = c.Get("entry", entryId)
		if not entry or entry.kind ~= "start" or entry.faction ~= route.faction
			or entryId ~= routeId:gsub("^route:", "entry:") then return blocked("Check starter entry") end
		if segment == "island" and (not work[list[1]].accepts[start.first] or not work[list[#list]].turnins[start.departure]) then
			return blocked("Check Exile's Reach route")
		end
		if segment == "welcome" and not work[list[1]].turnins[start.welcome] then return blocked("Check capital visit") end
	elseif (capital or resume) and open[1] then
		local gate = c.ChromieGateOf(route)
		local visit = capital and open[1] == list[1] and next(work[list[1]].actions)
		if not gate or gate.reason == "wrong" then return blocked(c.CONSTANTS.CHROMIE_TEXT.wrong) end
		-- Only a story already entered on this character may outlast scaling.
		-- Permission to visit Chromie or having opened the travel guide is not enough.
		if not visit then
			if not gate.active and not (continuing and gate.outside) then
				return blocked("Choose Cataclysm at Chromie, then /llg resume")
			end
			pick.storyOption = option
		end
	end
	if #open == 0 then
		pick.complete, pick.reason = true, K.TEXT.complete
		return pick
	end
	local visited = {}
	local function deferred(id)
		return work[id].deferred or skipped and skipped[id] and not (engine and engine.SkipPlan)
	end
	local function selectGuide(id, depth)
		if visited[id] or depth > K.PREREQ_DEPTH or deferred(id) then return nil end
		visited[id] = true
		local w = work[id]
		local why, reasons = w.eligibility, w.reasons
		if why == "met" then return id end
		pick.blockers[#pick.blockers + 1] = { guide = id, why = why, reasons = reasons }
		if mode ~= "loremaster" then return nil end
		for _, req in ipairs(w.missing) do
			for _, candidate in ipairs(list) do
				local provider = work[candidate]
				local offers = req.state == "active" and provider.accepts[req.quest]
					or req.state ~= "active" and provider.turnins[req.quest]
				if offers and not satisfied(candidate, provider) then
					local found = selectGuide(candidate, depth + 1)
					if found then return found end
				end
			end
		end
	end
	for _, id in ipairs(open) do
		pick.guideId = selectGuide(id, 1)
		if pick.guideId or start or route and route.entry and route.entry.kind == "start"
			or (capital and id == list[1]) then break end
		if mode == "leveling" and not deferred(id) then break end
	end
	pick.skipScope.guideId = pick.guideId
	if pick.guideId and not target and mode == "leveling" then
		local found
		for _, id in ipairs(open) do
			if found and not deferred(id) then pick.nextGuideId = id break end
			if id == pick.guideId then found = true end
		end
	end
	if not pick.guideId then
		-- Retain the actual gate when the next chapter is not playable yet.
		if skips then
			pick.parked, pick.waiting = true, true
			if not pick.blockers[1] then
				pick.blockers[1] = { guide = skips.first, why = "skipped", reasons = { K.TEXT.skipped } }
			end
		end
		pick.reason = pick.blockers[1] and pick.blockers[1].reasons[1] or K.TEXT.noPick
	end
	if route and not target and pick.guideId then
		pick.nearby = { guideId = pick.guideId, mode = mode, refs = nearbyRefs,
			route = route, expansion = campaign and campaign.expansion, alternate = alternate, skipped = skipped }
	end
	return pick
end

function Coordinator.NearbyScope(guideId, mode)
	local scope = nearbyScope
	if scope and scope.guideId == guideId and scope.mode == mode then return scope end
end

function Coordinator.NearbyGuide(scope, ref)
	local id, c = ref.guide, catalog()
	if id and id ~= scope.guideId and not (scope.skipped and scope.skipped[id])
		and (not ref.optionalGroup or routeGroupEnabled(scope.route.id, ref.optionalGroup)) then
		local campaign = scope.expansion and c.Campaign(scope.expansion, c.Player().faction)
		if guideAccess(id, scope.mode, scope.route, campaign, scope.alternate) then return guideDef(id) end
	end
end

local storyPlan
local function starterSegment(id)
	local kind = id and id:match("^route:start%-(%a+)%-")
	if kind == "core" or kind == "nearby" or kind == "shores" or kind == "special" or kind == "allied" then return kind end
end

function Coordinator.Pick(routeId, entryId, mode)
	mode = mode or Coordinator.GetMode()
	if starterSegment(routeId) then return blocked("Choose a leveling guide to continue your introduction") end
	local c = catalog()
	if c and routeId == c.LiveRoute.id then
		if mode ~= "leveling" then return blocked(K.TEXT.wrongMode) end
		if entryId and entryId ~= c.LiveEntry.id then return blocked("Check starter entry") end
		local live, why = c.LiveStarter()
		if not live then return blocked(why) end
		-- RouteChoice uses guideId as its selectable-row key. This preview
		-- handle is never sent to SetGuide or stored as guide progress.
		return { guideId = "live:starter", starter = live, routeId = routeId, entryId = c.LiveEntry.id, mode = "leveling" }
	end
	local route = c and c.Get("route", routeId)
	if route and route.mode == "leveling" and route.expansion ~= "cataclysm" then
		local path = c.Campaign(route.expansion, c.Player().faction)
		if not path or path.routeId ~= routeId or entryId and entryId ~= path.entryId then return blocked("not available yet") end
		if mode ~= "leveling" then return blocked(K.TEXT.wrongMode) end
		return storyPlan({ story = route.expansion }, nil, true)
	end
	local pick = plan(routeId, mode, entryId)
	if route and routeId == K.FIVE_ROUTES[route.faction] then pick = checkFiveEntry(pick) end
	-- Previewing a spent segment must not select a different route or
	-- announce completion of the journey while the external gate is closed.
	if pick.complete then
		local c = catalog()
		local start = c.ExilesStart(c.Get("route", routeId))
		if start then
			local destination, why = c.ExilesExit(start)
			return blocked(why or (destination == "welcome" and "Resume the active capital visit" or "Check Chromie access"))
		end
	end
	return pick
end

function Coordinator.PickGuide(id, mode)
	mode = mode or Coordinator.GetMode()
	local c = catalog()
	local slug = id and id:match("/connector/(start%-%a+%-.+)$")
	if slug and starterSegment("route:" .. slug) then
		return blocked("Choose a leveling guide to continue your introduction")
	end
	local direct = plan(nil, mode, nil, id)
	if mode ~= "loremaster" or direct.guideId or direct.complete or direct.parked or not c then return direct end
	for _, route in ipairs(c.Routes({ mode = mode, faction = c.Player().faction })) do
		for _, ref in ipairs(route.guides or {}) do
			if ref.guide == id then
				local pick = plan(route.id, mode, nil, id)
				if pick.guideId then return pick end
			end
		end
	end
	return direct
end

-- The guide offered after `guideId` by its exit chain (visited-set walk).
function Coordinator.Offer(guideId)
	local visited = { [guideId] = true }
	local current = guideId
	for _ = 1, K.WALK_LIMIT do
		local def = guideDef(current)
		local exit = def and def.exit
		local nextId = type(exit) == "table" and exit.kind == "guide" and exit.guide or nil
		if not nextId or visited[nextId] then return nil end
		visited[nextId] = true
		if guideExists(nextId) and Coordinator.IsDone(nextId) ~= "finished" then return nextId end
		current = nextId
	end
	return nil
end

------------------------------------------------------------------------------
-- Start / advance
------------------------------------------------------------------------------

local function savedMode(s)
	if K.MODES[s.mode] then return s.mode end
	local route = s.routeId and catalog() and catalog().Get("route", s.routeId)
	return (route and route.mode) or Coordinator.GetMode()
end

local function storyTitle(id)
	if not id then return end
	for _, story in ipairs(K.STORIES) do if story.id == id then return story.title end end
	local c = catalog()
	if c then
		for _, story in ipairs(c.CONSTANTS.CARDS) do if story.id == id then return story.title end end
	end
end

local function campaignChoice(c, id, faction)
	if not c.CONSTANTS.CAMPAIGNS[id] then return end
	if faction == "Neutral" then
		local a, h = c.Campaign(id, "Alliance"), c.Campaign(id, "Horde")
		if not a or not h or (a.preview == nil) ~= (h.preview == nil) then return end
		if a.preview ~= h.preview then
			return { preview = "Alliance: " .. a.preview .. "\nHorde: " .. h.preview }
		end
		return a
	end
	return c.Campaign(id, faction)
end

function Coordinator.StoryChoices()
	local c = catalog()
	if not c then return {} end
	local p = c.Player()
	local faction = p.faction
	local function available(f)
		return K.WORLD_ROUTES[f] and c.Get("route", K.WORLD_ROUTES[f]) and c.Get("route", K.FIVE_ROUTES[f])
	end
	local choices = {}
	if available(faction) or faction == "Neutral" and available("Alliance") and available("Horde") then
		choices[1] = { id = "old-world", title = storyTitle("old-world"),
			hint = faction == "Horde" and "Finish Kalimdor's story." or faction == "Alliance" and
				"Finish the Eastern Kingdoms story." or "Finish your faction's continent." }
		choices[2] = { id = "five-zones", title = storyTitle("five-zones"), hint = "Start the five zones at level 30. Follow Old World stories until then." }
	end
	for _, card in ipairs(c.CONSTANTS.CARDS) do
		local path = campaignChoice(c, card.id, faction)
		if path then
			choices[#choices + 1] = { id = card.id, title = card.title, hint = card.description, preview = path.preview }
		end
	end
	return choices
end

-- The story's own itinerary, even while a Five Zones journey follows Old World below level 30.
function Coordinator.StoryRoute(id)
	local c = catalog()
	if not c or type(id) ~= "string" then return end
	local faction = c.Player().faction
	if id == "old-world" then return K.WORLD_ROUTES[faction] end
	if id == "five-zones" then return K.FIVE_ROUTES[faction] end
	local path = campaignChoice(c, id, faction)
	return path and path.routeId
end

local function starterRoute(stage, faction)
	local start = catalog().CONSTANTS.EXILES_REACH[faction]
	if not start then return end
	if stage == "shores" then
		local slug = "start-shores-" .. faction:lower()
		return "route:" .. slug, "entry:" .. slug
	end
	local slug = "start-exiles-reach-" .. (stage == "welcome" and start.capital:lower() or faction:lower())
	return "route:" .. slug, "entry:" .. slug
end

local function needsBridgeQuest(s)
	local quest, qs = s.bridgeQuest, ns.QuestState
	return quest and (not qs or qs.IsCompleted(quest) ~= true and qs.IsOnQuest(quest) ~= false)
end

-- A dialog can offer later quests while the last local turn-in is still open.
function Coordinator.PickupsPaused(guideId)
	local s = state()
	if s.guideId ~= guideId or not s.story or starterSegment(s.routeId) ~= "nearby" then return false end
	local level = ns.QuestState.Level()
	return not level or level >= 10
end

-- Use the plan's playable references, not the whole pack, the bookmark of
-- a different run, or the subset currently close enough for a nearby row.
function Coordinator.DialogGuides(guideId, kind, listed)
	local s, c, guides = state(), catalog(), ns.Guides
	if not s.story or s.mode ~= "leveling" or not s.routeId or s.guideId ~= guideId
		or s.targetId or s.waiting or not c or not guides or not guides.QuestIndex then return end
	local scope = Coordinator.NearbyScope(guideId, "leveling")
	-- A story can deliberately select just a class opening or travel guide.
	-- Its displayed view is still authoritative, with no extra chapters.
	if not scope then return {} end
	if s.routeId ~= scope.route.id then return end
	local hits, chapters = {}, {}
	for quest in pairs(listed) do
		for _, hit in ipairs(guides.QuestIndex(quest)) do
			if hit.t == kind then
				hits[hit.guide] = hits[hit.guide] or {}
				hits[hit.guide][quest] = true
			end
		end
	end
	local here, starter = hits[guideId] or {}, starterSegment(s.routeId) == "core"
	for i, ref in ipairs(scope.refs) do
		if ref.guide == guideId then
			if ref.optionalGroup then starter = false end
		elseif hits[ref.guide] then
			-- A copy cannot bypass a skip, prerequisite or branch projection
			-- in the active chapter. The index never grants access by itself.
			local wanted = hits[ref.guide]
			for quest in pairs(here) do wanted[quest] = nil end
			local def = next(wanted) and Coordinator.NearbyGuide(scope, ref)
			local guide = def and c.PlayableGuide(def)
			if guide then
				local previous = scope.refs[i - 1]
				chapters[#chapters + 1] = { guide = guide, wanted = wanted,
					reason = previous and previous.guide == guideId and "next-chapter" or "route" }
			end
		end
	end
	return chapters, starter
end

-- Only an adjacent required chapter on the selected leveling itinerary.
-- Never preview a branch, cross a zone boundary, or move the route cursor.
function Coordinator.PickupChapter(guideId)
	local s, c = state(), catalog()
	if not c or not guideId or s.guideId ~= guideId or s.mode ~= "leveling" or not s.story
		or s.targetId or not s.routeId or s.waiting or starterSegment(s.routeId) then return end
	local route = c.Get("route", s.routeId)
	local here = c.Get("guide", guideId)
	if not route or not here or not here.zoneId or not here.chapterKey then return end
	local campaign = campaignChoice(c, s.story, c.Player().faction)
	if campaign and campaign.routeId ~= s.routeId then return end
	for i, ref in ipairs(route.guides or {}) do
		if ref.guide == guideId then
			local after = route.guides[i + 1]
			if not after or after.optionalGroup or not after.guide or s.skipped and s.skipped[after.guide]
				or campaign and i + 1 > campaign.last then return end
			local nextGuide = c.Get("guide", after.guide)
			if nextGuide and nextGuide.chapterKey and nextGuide.zoneId == here.zoneId
				and guideAccess(after.guide, s.mode, route, campaign) then return guideDef(after.guide) end
			return
		end
	end
end

-- The ride is an on-quest connector. Its offer is actionable before the
-- opening guide reopens, but only after a personal referral turn-in.
function Coordinator.RidePickup()
	local s, c = state(), catalog()
	if not c or s.story ~= "five-zones" or s.mode ~= "leveling"
		or s.routeId ~= K.FIVE_ROUTES[c.Player().faction] then return end
	local ride = c.CONSTANTS.HYJAL_START.ride
	if s.guideId ~= K.HYJAL_OPENING and not (s.waiting and liveStatus and liveStatus.pickup == ride) then return end
	local _, _, pickup = c.HyjalEntry()
	if pickup == ride then return guideDef(K.HYJAL_OPENING), ride end
end

-- A journey is the player's destination; routeId is the currently playing segment.
-- Only the new explicit selections set story. Legacy routes retain their policy.
storyPlan = function(s, skipped, fresh)
	local c = catalog()
	local title = storyTitle(s.story)
	if not (title and c) then return blocked(K.TEXT.noRoute) end
	local p = c.Player()
	local old, five = K.WORLD_ROUTES[p.faction], K.FIVE_ROUTES[p.faction]
	local campaign = s.story ~= "old-world" and s.story ~= "five-zones"
	local path = campaign and campaignChoice(c, s.story, p.faction)
	if campaign and not path then return blocked("Install the matching campaign and travel guide") end
	local function waiting(why, routeId, approach)
		local pick = blocked(why)
		pick.waiting, pick.mode, pick.story = true, "leveling", s.story
		pick.approach = approach
		pick.routeId = routeId or s.routeId
		if pick.routeId == s.routeId then pick.skipped = skipped end
		return pick
	end
	local function segment(id, entry, target)
		local pick = plan(id, "leveling", entry, target, id == s.routeId and skipped or nil)
		if id == five then pick = checkFiveEntry(pick) end
		pick.story, pick.targetId = s.story, nil
		if pick.guideId and id == old then pick.bridgeQuest = s.bridgeQuest end
		if pick.guideId and s.routeId and s.routeId ~= id then pick.transition = title end
		return pick
	end
	local function beginCampaign()
		if not old then return waiting("Finish the introduction and choose your faction in game") end
		local id = path.routeId
		if s.routeId == id and (s.entryId ~= path.entryId or s.storyOption and s.storyOption ~= path.optionId) then
			return blocked("Check the saved campaign entrance")
		end
		local confirmedEntry = s.routeId == id and s.storyOption == path.optionId
		local function pause(reason)
			local pick = waiting(reason, id)
			pick.entryId, pick.storyOption = path.entryId, confirmedEntry and path.optionId or nil
			return pick
		end
		if not p.level or p.level < 10 then return pause("Finish the starter experience and reach level 10") end
		local campaignActive = c.ExilesReachInProgress()
		if campaignActive ~= false then
			return pause(campaignActive and c.CONSTANTS.CHROMIE_TEXT.campaign or "Check your active introduction")
		end
		local gate = c.ChromieGate(path)
		if path.port then
			local alternate, entry = c.DragonEntry(path, p)
			if alternate then
				local pick = plan(alternate, "leveling", entry, nil, s.routeId == alternate and skipped or nil, nil, path)
				if not pick.guideId and not pick.complete and not pick.parked then return pause(pick.reason) end
				if pick.complete and ns.QuestState.IsCompleted(path.stopQuest) ~= true then return pause("Check your Dragon Isles campaign.") end
				pick.story, pick.storyOption = s.story, path.optionId
				return pick
			end
		end
		local entered = confirmedEntry or c.Entered(path, p.mapId)
		if path.port then
			local hold = c.PassageHold(path, p, gate, entered)
			if hold then return pause(hold) end
		end
		if gate.reason == "wrong" then return pause("Speak to Chromie and choose " .. path.label .. ".") end
		if not gate.active and not gate.outside and not gate.inactive then return pause(c.CONSTANTS.CHROMIE_TEXT.unchecked) end
		if not entered and not gate.state then
			return pause("Check Chromie Time access for " .. path.label .. " at Chromie.")
		end
		-- A quest-first route has no Chromie waypoint. Permission to visit
		-- the menu is not permission to start its capital quests.
		if path.intro and not path.chromie and not entered and not gate.active then
			return pause("Speak to Chromie and choose " .. path.label .. ".")
		end
		if path.expansion == "shadowlands" and not path.chromie and path.firstQuest and not entered then
			if p.level < 50 then return pause("Reach level 50 for the Shadowlands summons.") end
			if not ns.QuestState.IsOnQuest(path.firstQuest) and not ns.QuestState.IsCompleted(path.firstQuest) then
				return pause("Accept A Chilling Summons in your capital, then meet Darion Mograine.")
			end
		end
		if path.activeOpener and gate.active and not entered then
			local qs = ns.QuestState
			if not qs or qs.IsOnQuest(path.activeOpener) ~= true and qs.IsCompleted(path.activeOpener) ~= true then
				if path.handoff then
					return pause("Follow the Legion introduction to Dalaran. Complete your class hall introduction, then choose Azsuna at the scouting map.")
				end
				return pause("Check for " .. (path.firstTitle or "the opening quest") .. " in your capital.")
			end
		end
		local pick = plan(id, "leveling", path.entryId, nil, entered and id == s.routeId and skipped or nil,
			entered and path.optionId or nil, path)
		if entered and (pick.guideId or pick.complete) then confirmedEntry = true end
		if pick.complete and (not ns.QuestState or ns.QuestState.IsCompleted(path.stopQuest) ~= true) then
			return pause("Check the last quest of " .. title .. ".")
		end
		if pick.complete and path.preview then
			local stop = pause("End of preview. Bookmark saved for the next guide update.")
			stop.previewEnd = true
			return stop
		end
		if not pick.guideId and not pick.complete and not pick.parked then return pause(pick.reason) end
		pick.story, pick.targetId, pick.storyOption = s.story, nil, entered and path.optionId or nil
		if pick.guideId and s.routeId and s.routeId ~= id then pick.transition = title end
		return pick
	end
	local function beginWorld()
		if campaign then return beginCampaign() end
		if not old then return waiting("Finish the introduction and choose your faction in game") end
		if not p.level then return waiting("Check your level") end
		if p.level < 10 then return waiting("Finish the starter experience and reach level 10") end
		if s.story == "five-zones" and p.level >= K.STORY_LEVEL then
			local pick = segment(five)
			if pick.guideId or pick.complete or pick.parked then return pick end
			return waiting(pick.reason, five, pick.approach)
		end
		local pick = segment(old)
		if pick.complete and s.story == "five-zones" then
			return waiting("Old World bridge complete. Reach level 30 to continue.", old)
		end
		if pick.guideId or pick.complete or pick.parked or not fresh and s.guideId and s.routeId == old then return pick end
		return waiting(pick.reason, old)
	end
	if campaign and s.routeId then
		if s.routeId == path.routeId then return beginCampaign() end
		if path.port and s.routeId == c.DragonEntry(path, p) then return beginCampaign() end
		local previous = c.Get("route", s.routeId)
		if previous and previous.mode == "leveling" and previous.expansion == s.story
			and previous.faction == p.faction and s.storyOption == path.optionId
			and (s.story == "battle-for-azeroth" or s.story == "legion") then
			return beginCampaign()
		end
	end
	if not campaign and old and not (c.Get("route", old) and c.Get("route", five)) then return blocked("Install the matching guide pack") end
	-- Both cards use Cataclysm scaling. Borrow only the two travel stops
	-- from the older combined route, never its choice of subsequent stories.
	local tripId = not campaign and old and "route:chromie-" .. p.faction:lower()
	local function leaveStarter()
		if campaign then return beginCampaign() end
		if not old then return waiting("Finish the introduction and choose your faction in game") end
		if not p.level or p.level < 10 then return waiting("Finish the starter experience and reach level 10") end
		if c.ExilesReachInProgress() ~= false then return waiting("Check your active introduction", tripId) end
		local gate = c.ChromieGate({ expansion = "cataclysm" })
		if gate.active and s.routeId ~= tripId then return beginWorld() end
		if gate.reason == "wrong" then return waiting("Speak to Chromie and choose Cataclysm.", tripId) end
		if not gate.state then return waiting(gate.text, tripId) end
		local trip = c.Get("route", tripId)
		local entryId = "entry:chromie-cataclysm-" .. p.faction:lower()
		local first = trip and trip.guides and trip.guides[1]
		local def = first and guideDef(first.guide)
		if not fromCapital(trip) or not cataclysmEntry(trip, c.Get("entry", entryId))
			or not c.IsChromieTrip(def) or def.faction ~= p.faction then
			if gate.active then return beginWorld() end
			return waiting("Install the matching Chromie travel guide", tripId)
		end
		local pick = segment(tripId, entryId, first.guide)
		if pick.guideId then return pick end
		if pick.complete and gate.active then return beginWorld() end
		return waiting(pick.complete and "Speak to Chromie and choose Cataclysm." or pick.reason, tripId)
	end
	if tripId and s.routeId == tripId then return leaveStarter() end
	local function livePick(live)
		return { starter = live, mode = "leveling", story = s.story, routeId = c.LiveRoute.id, entryId = c.LiveEntry.id }
	end
	local function choices(profile)
		local last = profile.id
		for i, variants in ipairs(profile.stages) do
			local selected, entry
			for _, slug in ipairs(variants) do
				local route, key = c.StarterSegment("start-special-" .. slug)
				local entrance = route and c.Get("entry", key)
				if entrance and entrance.eligibility and entrance.eligibility.requires and c.Eligibility(entrance) == "met" then
					if selected then return waiting("Check your active introduction quest", last) end
					selected, entry = route, key
				end
			end
			if not selected then
				if profile.island and i == 2 then
					local live = c.LiveStarter(nil, true)
					if live and live.quest == 31450 then return livePick(live) end
					return waiting(old and "Finish A New Fate and take your capital introduction."
						or "Take A New Fate and choose your faction in game.", last)
				end
				return waiting("Accept the next introduction quest offered in game.", last)
			end
			last = selected.id
			local pick = segment(last, entry)
			if pick.guideId then return pick end
			if not pick.complete then return waiting(pick.reason, last) end
		end
		if not old or p.mapId ~= c.CONSTANTS.CAPITAL_MAPS[p.faction] then
			return waiting("Finish the trip to your capital.", last)
		end
		return leaveStarter()
	end
	local function introduction(profile)
		if c.ExilesReachInProgress() ~= false then return waiting("Check your active introduction", profile.id) end
		if profile.stages then return choices(profile) end
		local core = segment(profile.id, profile.entry, profile.opening)
		if core.guideId then return core end
		if not core.complete then return waiting(core.reason, profile.id) end
		if not profile.exited then return waiting("Finish your starting story", profile.id) end
		if profile.arrival and p.mapId ~= profile.arrival then
			return waiting("Finish your introduction in " .. c.CONSTANTS.EXILES_REACH[p.faction].capital, profile.id)
		end
		if not p.level then return waiting("Check your level", profile.id) end
		if p.level >= 10 and not (starterSegment(s.routeId) == "nearby" and needsBridgeQuest(s)) then return leaveStarter() end
		if profile.nearby then
			local nearby = segment(profile.nearby, profile.nearbyEntry)
			if nearby.guideId then
				nearby.bridgeQuest = s.bridgeQuest
				return nearby
			end
			if not nearby.complete then return waiting(nearby.reason, profile.nearby) end
		end
		return waiting("Reach level 10 with nearby quests to continue", profile.id)
	end
	local kind = starterSegment(s.routeId)
	local function shoresPlan(start)
		local id, entry = starterRoute("shores", p.faction)
		if not start or kind == "shores" and s.routeId ~= id then
			return blocked("Check your starter faction")
		end
		if not c.StarterSegment("start-shores-" .. p.faction:lower()) then return waiting("Follow the Waking Shores introduction", id) end
		local pick = segment(id, entry)
		if pick.guideId then return pick end
		if not pick.complete then
			if c.ShoresIntro(start) and p.mapId == 2022 then
				return waiting("Check Kalecgos for What's Your Specialty?", id)
			end
			return waiting(pick.reason, id)
		end
		local nextStep, why = c.ExilesExit(start)
		if nextStep ~= "chromie" then return waiting(why or "Finish your introduction", id) end
		return leaveStarter()
	end
	if kind == "core" or kind == "nearby" or kind == "special" or kind == "allied" then
		local profile = c.SpecialStarter(s.routeId) or c.RacialStarter(s.routeId)
		if not profile and c.RacialFallback and c.RacialFallback(p, s.routeId) then
			local live, why = c.LiveStarter(nil, true)
			if live and not live.exit then return livePick(live) end
			return waiting(why or "Check your starter quest log.")
		end
		if not profile then return waiting("Check your starter guide and faction") end
		return introduction(profile)
	end
	if kind == "shores" then
		return shoresPlan(c.CONSTANTS.EXILES_REACH[p.faction])
	end
	if s.starter then
		local profile = c.SpecialStarter() or c.RacialStarter(nil, s.starter)
		if profile then return introduction(profile) end
		if p.race == "Pandaren" and p.class ~= "DEATHKNIGHT" and old and ns.QuestState.IsCompleted(31450) == true then
			local island = c.SpecialStarter("route:start-special-pandaren-neutral")
			if island then return introduction(island) end
		end
		local live, why = c.LiveStarter(s.starter, true)
		if not live then return blocked(why) end
		if not live.exit then return livePick(live) end
		return leaveStarter()
	end
	local start = c.ExilesStart(c.Get("route", s.routeId))
	if start then
		local pick = segment(s.routeId, s.entryId)
		if not pick.complete then return pick end
		if c.ShoresIntro(start) then
			if c.StarterStage() ~= "shores" then return blocked("Check your active introduction") end
			return shoresPlan(start)
		end
		local nextStep, why = c.ExilesExit(start)
		if not nextStep then return blocked(why) end
		local _, stage = c.ExilesStart(c.Get("route", s.routeId))
		if nextStep == "welcome" and stage == "island" then return segment(starterRoute("welcome", p.faction)) end
		if nextStep == "welcome" then return blocked("Finish the capital welcome") end
		return leaveStarter()
	end
	if not campaign and s.routeId and s.routeId == five then
		local pick = segment(five)
		if pick.guideId or pick.complete or pick.parked or s.guideId and not pick.approach then return pick end
		return waiting(pick.reason, five, pick.approach)
	end
	if not campaign and s.routeId and s.routeId == old then
		if s.story == "five-zones" and p.level and p.level >= K.STORY_LEVEL and needsBridgeQuest(s) then
			return segment(old, s.entryId, s.guideId)
		end
		return beginWorld()
	end
	if s.routeId then return blocked("Check the saved journey and faction") end
	local stage, why = c.StarterStage()
	if why then return waiting(why) end
	if stage == "shores" then return shoresPlan(c.CONSTANTS.EXILES_REACH[p.faction]) end
	if stage then
		local id, entryId = starterRoute(stage, p.faction)
		local pick = segment(id, entryId)
		if pick.guideId then return pick end
		return waiting(pick.complete and c.CONSTANTS.CHROMIE_TEXT.campaign or pick.reason)
	end
	if campaign and path.port and c.DragonEntry(path, p) then return beginCampaign() end
	local profile = c.SpecialStarter() or c.RacialStarter()
	if profile then return introduction(profile) end
	local live = c.LiveStarter(nil, true)
	if live and not live.exit then return livePick(live) end
	return beginWorld()
end

local function destination(sourceId, faction, nextStep)
	local c = catalog()
	local capital = c.CONSTANTS.EXILES_REACH[faction].capital
	local slug = "start-exiles-reach-" .. capital:lower()
	local entryId = "entry:" .. slug
	if nextStep == "chromie" then
		-- The same entry also lists direct resume, often first. Never infer
		-- arrival from a quest flag or skip the capital connector by order.
		slug = "chromie-" .. faction:lower()
		entryId = "entry:chromie-cataclysm-" .. faction:lower()
	end
	local dest, entry = c.Get("route", "route:" .. slug), c.Get("entry", entryId)
	if not dest or not entry or dest.id == sourceId or dest.faction ~= faction or entry.faction ~= faction
		or dest.expansion ~= "cataclysm" or entry.kind ~= (nextStep == "chromie" and "chromie" or "start") then
		return blocked("Check the " .. capital .. " journey")
	end
	if nextStep == "chromie" then
		if not cataclysmEntry(dest, entry) then return blocked("Check Cataclysm entry") end
		local gate = c.ChromieGateOf(entry)
		if not gate.state or gate.reason == "wrong" then return blocked(gate.text .. "; /llg resume") end
	end
	local pick = plan(dest.id, "leveling", entryId)
	if pick.guideId then pick.transition = dest.title or dest.id end
	return pick
end

local function livePlan(s)
	local c = catalog()
	if s.entryId ~= c.LiveEntry.id or s.mode ~= "leveling" or type(s.starter) ~= "string" then
		return blocked("Check starter entry")
	end
	local live, why = c.LiveStarter(s.starter)
	if not live then return blocked(why) end
	if live.exit then
		local pick = destination(s.routeId, live.faction, "chromie")
		if pick.guideId then return pick end
		live.text = pick.complete and K.TEXT.unresolved or pick.reason or K.TEXT.noPick
	end
	return { starter = live, mode = "leveling", routeId = s.routeId, entryId = s.entryId }
end

local function recheck(s, skipped)
	if s.story then return storyPlan(s, skipped) end
	if not s.routeId and not s.guideId and not s.targetId then return blocked(K.TEXT.nothing) end
	if catalog() and s.routeId == catalog().LiveRoute.id then return livePlan(s) end
	local target = s.targetId
	if not s.routeId then target = target or s.guideId end
	local pick = plan(s.routeId, savedMode(s), s.entryId, target, skipped, s.storyOption)
	if pick.complete and not target then
		local route = catalog().Get("route", s.routeId)
		local start = catalog().ExilesStart(route)
		if start then
			local nextStep, why = catalog().ExilesExit(start)
			if not nextStep then return blocked(why .. "; /llg resume") end
			return destination(route.id, route.faction, nextStep)
		end
	end
	return pick
end

local function remember(s)
	if (s.routeId or s.story) and savedMode(s) == "leveling" then
		-- Presentation only: a direct expansion start has no inferred starter credit.
		local started = s.story and (s.starter or s.routeId and s.routeId:match("^route:start%-")
			or s.journey and s.journey.story == s.story and s.journey.includedStarter)
		s.journey = { routeId = s.routeId, entryId = s.entryId, guideId = s.guideId, mode = "leveling",
			includedStarter = started and true or nil,
			storyOption = s.storyOption, starter = s.starter, story = s.story,
			bridgeQuest = s.bridgeQuest, waiting = s.waiting, previewEnd = s.previewEnd,
			skipped = s.skipped, parked = s.parked }
	end
end

local function follow(pick)
	local s, engine = state(), ns.Engine
	if not engine then return false, K.TEXT.noEngine end
	local id = engine.GetGuideId and engine.GetGuideId()
	if id and (not engine.CloseTab or not engine.CloseTab(id)) then return false, "Close the current guide first" end
	remember(s)
	s.routeId, s.entryId, s.mode = pick.routeId, pick.entryId, "leveling"
	s.guideId, s.targetId, s.offer, s.storyOption, s.skipped = nil, nil, nil, nil, nil
	s.parked, nearbyScope, skipScope = nil, nil, nil
	s.starter, s.story, s.bridgeQuest, s.waiting = pick.starter.key, pick.story, nil, nil
	s.previewEnd = nil
	s.blockers = blocked("Live starter; /llg resume to recheck").blockers
	remember(s)
	local changed = not liveStatus or liveStatus.text ~= pick.starter.text
	liveStatus = pick.starter
	if engine.RefreshStarter then engine.RefreshStarter() end
	if changed and not ns.UI then ns.Print(liveStatus.text) end
	return true
end

local function waitForWork(pick)
	local s, engine = state(), ns.Engine
	if not engine then return false, K.TEXT.noEngine end
	local id = engine.GetGuideId and engine.GetGuideId()
	if id and (not engine.CloseTab or not engine.CloseTab(id)) then return false, "Close the current guide first" end
	remember(s)
	s.story, s.routeId, s.mode, s.waiting = pick.story, pick.routeId, pick.mode, true
	s.guideId, s.entryId, s.targetId, s.skipped = nil, pick.entryId, pick.targetId, pick.skipped
	s.parked, nearbyScope, skipScope = pick.parked, nil, pick.skipScope
	s.offer, s.starter, s.storyOption, s.bridgeQuest = nil, nil, pick.storyOption, nil
	if pick.previewEnd and not s.previewEnd then ns.Print(pick.reason) end
	s.previewEnd = pick.previewEnd
	s.blockers, liveStatus = pick.blockers, pick.approach
	remember(s)
	syncEngine(pick.mode)
	if engine.RefreshStarter then engine.RefreshStarter() end
	return true
end

local function trackBridgeQuest(index)
	local s, c, engine = state(), catalog(), ns.Engine
	if not c or not engine or not s.story or not s.guideId or engine.GetGuideId() ~= s.guideId then return end
	local nearby = starterSegment(s.routeId) == "nearby"
	if not nearby and (s.story ~= "five-zones" or s.routeId ~= K.WORLD_ROUTES[c.Player().faction]) then return end
	local level = c.Player().level
	if not level or level >= (nearby and 10 or K.STORY_LEVEL) then return end
	local def = guideDef(s.guideId)
	local step = def and def.steps[index or (engine.GetLiveStep and engine.GetLiveStep()) or 0]
	local quest
	for _, goal in ipairs(step and step.goals or {}) do
		if goal.quest and (goal.t == "accept" or goal.t == "complete" or goal.t == "turnin") then
			quest = goal.quest
			break
		end
	end
	if quest ~= s.bridgeQuest then
		s.bridgeQuest = quest
		remember(s)
	end
end

-- SetGuide may finish synchronously. Hold the event until SetGuide succeeds:
-- neither a refused start nor a mode refresh of the old guide owns the new run.
local pending, onFinished, pickupHandoff, offerHandoff
function Coordinator.IsOfferHandoff(previous, current)
	return offerHandoff and offerHandoff.from == previous and offerHandoff.to == current
end
function Coordinator.IsPickupHandoff(previous)
	return previous ~= nil and pickupHandoff == previous
end

local function start(pick, opts)
	if pick.waiting then return waitForWork(pick) end
	if pick.starter then return follow(pick) end
	if not pick.guideId then return false, pick.reason or K.TEXT.noPick end
	local engine = ns.Engine
	if not (engine and engine.SetGuide) then return false, K.TEXT.noEngine end
	local oldMode = engine.GetMode and engine.GetMode()
	pending = {}
	syncEngine(pick.mode)
	pending.id = pick.guideId
	local previousScope, previousSkips = nearbyScope, skipScope
	nearbyScope, skipScope = pick.nearby, pick.skipScope
	local called, ok, err = pcall(engine.SetGuide, pick.guideId, opts)
	if not called or not ok then
		nearbyScope, skipScope = previousScope, previousSkips
		if oldMode then syncEngine(oldMode) end
		pending = nil
		return false, called and (err or "refused") or "engine error"
	end
	local s, event = state(), pending
	pending = nil
	remember(s)
	s.starter, liveStatus, s.parked = nil, nil, nil
	s.routeId, s.guideId, s.entryId = pick.routeId, pick.guideId, pick.entryId
	s.targetId, s.mode, s.offer = pick.targetId, pick.mode, nil
	s.storyOption = pick.storyOption
	s.story, s.bridgeQuest, s.waiting = pick.story, pick.bridgeQuest, nil
	s.previewEnd = nil
	s.blockers, s.skipped = pick.blockers, pick.skipped
	remember(s)
	trackBridgeQuest()
	if pick.transition then ns.Print("Continuing: " .. pick.transition) end
	if event.finished then onFinished(event.id, event.runId) end
	return true
end

-- Only automatic progress may keep an open offer across GUIDE_CHANGED.
local function advance(s, pick, finished)
	-- A completed route segment may lead straight to an open offer even
	-- when the next guide is not a chapter eligible for advance pickups.
	if finished and s.routeId and s.routeId == pick.routeId and s.mode == pick.mode
		and s.story == pick.story and pick.guideId and not pick.waiting and not pick.approach then
		offerHandoff = { from = s.guideId, to = pick.guideId }
	end
	if s.story and s.story == pick.story and s.routeId == pick.routeId and s.guideId then
		local chapter = Coordinator.PickupChapter(s.guideId)
		local _, ride = Coordinator.RidePickup()
		if chapter and pick.guideId == chapter.id or ride and pick.approach and pick.approach.pickup == ride then
			pickupHandoff = s.guideId
		end
	end
	local ok, why = start(pick)
	pickupHandoff, offerHandoff = nil, nil
	return ok, why
end

-- Browser previews never switch the running guide's policy. Commit the new
-- policy only after the Engine accepts the freshly checked selection.
local function startSelection(pick, opts)
	local ok, err = start(pick, opts.engine)
	if ok and opts.mode and Coordinator.GetMode() ~= opts.mode then Coordinator.SetMode(opts.mode) end
	return ok, err
end

function Coordinator.Start(guideId, opts)
	opts = type(opts) == "table" and opts or {}
	if opts.mode and not K.MODES[opts.mode] then return false, K.TEXT.badMode end
	if opts.routeId then
		local pick = Coordinator.Pick(opts.routeId, opts.entryId, opts.mode)
		if pick.guideId ~= guideId then return false, pick.reason or K.TEXT.noPick end
		return startSelection(pick, opts)
	end
	return startSelection(Coordinator.PickGuide(guideId, opts.mode), opts)
end

function Coordinator.StartRoute(routeId, opts)
	opts = type(opts) == "table" and opts or {}
	return startSelection(Coordinator.Pick(routeId, opts.entryId, opts.mode), opts)
end

function Coordinator.StartStory(id)
	for _, story in ipairs(Coordinator.StoryChoices()) do
		if story.id == id then return startSelection(storyPlan({ story = id }, nil, true), { mode = "leveling" }) end
	end
	return false, K.TEXT.noRoute
end

local function completed(s)
	local parked = s.parked
	nearbyScope, skipScope, s.parked = nil, nil, nil
	if (s.routeId or s.story) and savedMode(s) == "leveling" then s.journey = nil end
	s.routeId, s.guideId, s.entryId, s.targetId, s.mode = nil, nil, nil, nil, nil
	s.offer, s.blockers, s.skipped, s.storyOption = nil, nil, nil, nil
	s.story, s.bridgeQuest, s.waiting = nil, nil, nil
	s.previewEnd = nil
	ns.Print(K.TEXT.complete)
	if parked and ns.Engine and ns.Engine.RefreshStarter then ns.Engine.RefreshStarter() end
end

local function resumePosition(s, which)
	if s.parked and which ~= "leveling" then return s end
	if which == "leveling" or (which == "current" and not s.guideId and not s.routeId and not s.story)
		or (which == nil and not s.story and (not s.guideId or (Coordinator.GetMode() == "leveling" and s.mode == "loremaster"))) then
		if s.journey then return s.journey end
		if which == "leveling" and savedMode(s) ~= "leveling" then return nil end
	end
	return s
end

function Coordinator.PreviewResume(which)
	local pos = resumePosition(state(), which)
	return pos and recheck(pos, pos.skipped) or blocked(K.TEXT.nothing)
end

function Coordinator.Resume(which)
	local s = state()
	local pos = resumePosition(s, which)
	if not pos then return false, K.TEXT.nothing end
	local pick = recheck(pos, pos.skipped)
	if pick.starter then liveStatus = nil end
	if pick.complete then
		if pos == s then completed(s) else s.journey = nil end
		return false, pick.reason
	end
	if not pick.guideId and pos == s and (s.story or catalog() and catalog().ExilesStart(catalog().Get("route", s.routeId))) then
		s.blockers = pick.blockers
	end
	local ok, err = start(pick)
	if ok then
		Coordinator.SetMode(pick.mode)
		-- Only legacy, non-chapter deferrals reopen on ordinary Resume.
		local e, def = ns.Engine, pick.guideId and guideDef(pick.guideId)
		if def and not def.chapterKey and e.SkippedSteps and e.Unskip
			and e.GetGuideId and e.GetGuideId() == pick.guideId then
			for _, index in ipairs(e.SkippedSteps()) do
				if e.GetGuideId() ~= pick.guideId then break end
				e.Unskip(index)
			end
		end
	end
	return ok, err
end

local function nextOffer(s)
	if savedMode(s) == "leveling" then return s.offer or Coordinator.Offer(s.guideId) end
end

function Coordinator.FinishAction(guideId)
	local s = state()
	if s.guideId and s.guideId == guideId then
		if s.routeId or nextOffer(s) then return "next" end
	elseif s.guideId or s.routeId or s.story then
		return
	end
	if s.journey then return "resume" end
end

local function skipAllowed(s)
	local c = catalog()
	if s.story and c and c.IsChromieTrip(guideDef(s.guideId)) then return false, "Finish the trip in game." end
	if s.story and c and c.CONSTANTS.CAMPAIGNS[s.story] then
		local path = c.Campaign(s.story, c.Player().faction)
		if path and path.intro and path.intro[s.guideId] then return false, "Finish the capital introduction in game." end
	end
	if s.story == "five-zones" and c then
		local p = c.Player()
		if s.routeId and s.routeId == K.WORLD_ROUTES[p.faction] and p.level and p.level >= K.STORY_LEVEL then
			return false, "Finish the current quest or use /llg resume."
		end
	end
	if s.starter then return false, "Finish the starter in game; /llg resume to recheck" end
	if not s.guideId then return false, K.TEXT.nothing end
	return true
end

function Coordinator.CanSkipChapter()
	local s, engine = state(), ns.Engine
	return skipAllowed(s) and engine and engine.CanSkipChapter and engine.GetGuideId and engine.GetGuideId() == s.guideId
		and engine.CanSkipChapter()
end

local function chapterChoices(s, clear)
	local skipped = {}
	for id, value in pairs(s.skipped or {}) do
		if value and id ~= clear then skipped[id] = true end
	end
	return skipped
end

function Coordinator.Next()
	local s, engine = state(), ns.Engine
	local allowed, why = skipAllowed(s)
	if not allowed then return false, why end
	local skipping = Coordinator.IsDone(s.guideId) ~= "finished"
	if skipping and engine and engine.CanSkipChapter and not Coordinator.CanSkipChapter() then
		return false, K.TEXT.required
	end
	if not s.routeId and not (skipping and s.targetId) then
		local nextId = nextOffer(s)
		if not nextId then return false, K.TEXT.nothing end
		return Coordinator.Start(nextId)
	end
	local skipped = chapterChoices(s)
	if skipping then skipped[s.guideId] = true end
	local pick = recheck(s, skipped)
	if pick.parked then return start(pick) end
	if not pick.guideId then
		if not skipping then
			if pick.starter then return start(pick) end
			s.blockers = pick.blockers
			return false, pick.reason
		end
		for _, blocker in ipairs(pick.blockers or {}) do
			if blocker.why ~= "skipped" then return false, blocker.reasons[1] end
		end
		return false, K.TEXT.noNext
	end
	return start(pick)
end

function Coordinator.Revisit()
	local s, engine = state(), ns.Engine
	local id = Coordinator.SkippedChapter()
	if not id then return false, K.TEXT.noSkips end
	if not engine or not engine.ReopenSkips then return false, K.TEXT.noEngine end
	local undo = engine.ReopenSkips(id)
	local pick = recheck(s, chapterChoices(s, id))
	local ok, why
	if pick.guideId then ok, why = start(pick) end
	if not ok then
		if undo then undo() end
		return false, why or pick.reason or K.TEXT.noPick
	end
	return true
end

function Coordinator.Current()
	local s = state()
	local wait = s.waiting and s.blockers and s.blockers[1]
	local saved = s.journey
	local c = catalog()
	local function preview(id)
		if not c or not c.CONSTANTS.CAMPAIGNS[id] then return end
		local path = campaignChoice(c, id, c.Player().faction)
		return path and path.preview
	end
	return { mode = Coordinator.GetMode(), activeMode = s.mode, entryId = s.entryId, routeId = s.routeId,
		guideId = s.guideId, targetId = s.targetId, offer = s.offer, journey = saved,
		story = s.story, preview = preview(s.story), previewEnd = s.previewEnd, journeyPreview = saved and preview(saved.story),
		storyTitle = storyTitle(s.story), journeyTitle = saved and storyTitle(saved.story),
		waiting = s.waiting, parked = s.parked, starterActive = s.starter ~= nil,
		matchesBookmark = saved and savedMode(s) == "leveling" and s.routeId == saved.routeId
			and s.entryId == saved.entryId and s.story == saved.story and s.guideId == saved.guideId,
		blockers = s.starter and liveStatus and blocked(liveStatus.text).blockers or s.blockers,
		starter = s.starter and liveStatus or not s.parked and wait and (liveStatus or { title = storyTitle(s.story), text = wait.reasons[1] }) or nil }
end

local function confirmed(id)
	local w, engine = catalog().Personal(id), ns.Engine
	if next(w.actions) then
		if not (engine and engine.GetStepView and engine.GetGuideId() == id) then return false end
		for i, step in ipairs(guideDef(id).steps) do
			if w.actions[step.key] then
				local view = engine.GetStepView(i)
				if not view or view.state ~= "done" or (view.skipped and view.skipped ~= "done") then return false end
			end
		end
		local s = state()
		s.actions = s.actions or {}
		s.actions[id] = w.actions
	end
	return satisfied(id, w)
end

onFinished = function(guideId, runId)
	if type(guideId) ~= "string" then return end
	if pending then
		if guideId == pending.id then pending.finished, pending.runId = true, runId end
		return
	end
	local s, engine = state(), ns.Engine
	if guideId ~= s.guideId or not catalog() or not guideDef(guideId) then return end
	if runId and engine and engine.GetRunId and runId ~= engine.GetRunId() then return end
	if runId ~= nil then
		local key = guideId .. "#" .. tostring(runId)
		if handled[key] then return end
		handled[key] = true
	end
	if not confirmed(guideId) then
		s.blockers = { { guide = guideId, why = "unresolved", reasons = { K.TEXT.unresolved } } }
		ns.Print(K.TEXT.unresolved)
		return
	end
	if s.routeId or savedMode(s) == "loremaster" then
		local pick = recheck(s, s.skipped)
		s.blockers = pick.blockers
		if pick.complete then completed(s) return end
		-- Match restore(): a live starter replaces the finished chapter, not a dead-end card.
		if not pick.guideId and not pick.waiting and not pick.starter then ns.Print(pick.reason) return end
		local ok, err = advance(s, pick, true)
		if not ok then ns.Print(string.format(K.TEXT.startFailed, pick.guideId, tostring(err))) end
		return
	end
	local offer = Coordinator.Offer(guideId)
	s.offer = offer
	if offer then ns.Print(string.format(K.TEXT.offer, offer)) end
end

ns.On(ns.MSG.GUIDE_FINISHED, onFinished, Coordinator)

-- A skip or a personal turn-in can leave only deferred work. Replan from
-- the actual choices, without making this a chapter skip or a finish.
ns.On(ns.MSG.STEP_STATE, function(id)
	local s, engine = state(), ns.Engine
	if pending or not id or id ~= s.guideId or not engine or not engine.IsDeferred
		or engine.GetGuideId() ~= id or not engine.IsDeferred() then return end
	local pick = recheck(s, s.skipped)
	if pick.guideId == id then return end
	local ok, why = start(pick)
	if not ok then ns.Print(why) end
end, Coordinator)

-- Called before Engine.Restore adopts the persisted guide (also on late pack
-- load). Never turn a missing route into a loose guide with an exit chain.
function Coordinator.CanRestore(id)
	if type(id) ~= "string" then return false, K.TEXT.noGuide end
	-- Engine subscribes to PACKS_CHANGED before Catalog does.
	if catalog() then catalog().Refresh() end
	local s = state()
	if s.parked then return false, K.TEXT.skipped end
	if not s.guideId and not s.routeId then
		local direct = plan(nil, Coordinator.GetMode(), nil, id)
		if direct.guideId == id then nearbyScope, skipScope = nil, direct.skipScope end
		return direct.guideId == id, direct.reason
	end
	local pick = recheck(s, s.skipped)
	if s.guideId ~= id then return false, pick.reason or K.TEXT.noPick end
	if pick.guideId ~= id then
		-- Keep the finished tab while its successor is gated. A closed tab has
		-- no saved Engine id; a changed route must not revive an old wait.
		local pendingGate = pick.blockers and pick.blockers[1]
		local savedGate = s.blockers and s.blockers[1]
		if pick.guideId or not s.routeId or pick.routeId ~= s.routeId or pick.lastFinished ~= id
			or s.targetId or s.skipped and next(s.skipped) or s.mode ~= "leveling" or Coordinator.GetMode() ~= s.mode
			or not pendingGate or pendingGate.why ~= "unmet" or not savedGate or savedGate.why ~= "unmet"
			or not pendingGate.guide or pendingGate.guide ~= savedGate.guide then
			return false, pick.reason or K.TEXT.noPick
		end
	end
	nearbyScope, skipScope = pick.nearby, pick.skipScope
	syncEngine(pick.mode)
	return true
end

local function retryLive()
	local s = state()
	if not s.starter or not catalog() or s.routeId ~= catalog().LiveRoute.id or Coordinator.GetMode() ~= "leveling" then return end
	local engine = ns.Engine
	if engine and engine.GetGuideId and engine.GetGuideId() then return end
	local pick = livePlan(s)
	local ok, why = start(pick)
	if not ok then
		if not liveStatus or liveStatus.text ~= why then ns.Print(why) end
		liveStatus = { text = why }
		s.blockers = blocked(why).blockers
		if engine and engine.RefreshStarter then engine.RefreshStarter() end
	end
end

local function restore()
	local s, engine = state(), ns.Engine
	if s.story or s.parked then
		local pick = recheck(s, s.skipped)
		if pick.complete then completed(s)
		elseif pick.guideId and engine and engine.GetGuideId() == pick.guideId and s.guideId == pick.guideId then
			trackBridgeQuest()
		else
			local ok, why = start(pick)
			if not ok then
				s.blockers = pick.blockers
				ns.Print(why)
			end
		end
		return
	end
	if s.starter then return retryLive() end
	if not s.guideId or not (engine and engine.GetGuideId) then return end
	local pick = recheck(s, s.skipped)
	if pick.complete then completed(s)
	elseif not pick.guideId and not pick.parked then
		s.blockers = pick.blockers
		ns.Print(pick.reason)
	elseif engine.GetGuideId() ~= pick.guideId or s.guideId ~= pick.guideId then
		local ok, why = start(pick)
		if not ok then ns.Print(why) end
	else
		s.mode, s.entryId = pick.mode, pick.entryId
		sessionMode = s.mode
		syncEngine(s.mode)
		remember(s)
	end
end

-- A paused one-off has no Engine tab to observe a real turn-in. Do not
-- redirect a later selection if the player switched guides in the meantime.
local function retryParked(scope)
	if state().parked and scope == skipScope then restore() end
end

-- The last turn-in may precede the campaign/zone update. Retry only a
-- waiting starter, never a preview, manual skip or suspended journey.
local function retryHandoff()
	local s, c = state(), catalog()
	if not c or not s.routeId or not s.guideId or not s.blockers or not s.blockers[1]
		or s.skipped and next(s.skipped) or Coordinator.GetMode() ~= "leveling" then return end
	if not c.ExilesStart(c.Get("route", s.routeId)) then return end
	local pick = recheck(s)
	if pick.transition then
		local ok, why = start(pick)
		if not ok then ns.Print(why) end
	elseif pick.reason and not pick.complete then
		if pick.reason ~= s.blockers[1].reasons[1] then ns.Print(pick.reason) end
		s.blockers = pick.blockers
	end
end

-- The Engine refreshes a live pickup on level-up, but a finished chapter
-- has no live step. Only retry its own pending successor, not a new choice.
local function retryChapter(routeId, guideId, nextId)
	local s, engine = state(), ns.Engine
	local waiting = s.blockers and s.blockers[1]
	if s.routeId ~= routeId or s.guideId ~= guideId or not waiting or waiting.guide ~= nextId
		or s.targetId or s.skipped and next(s.skipped) or s.mode ~= "leveling" or Coordinator.GetMode() ~= s.mode
		or not engine or engine.GetGuideId() ~= guideId or Coordinator.IsDone(guideId) ~= "finished" then return end
	local pick = recheck(s)
	if pick.routeId == routeId and pick.guideId == nextId then
		local ok, why = start(pick)
		if not ok then ns.Print(why) end
	end
end

local function retryStory(story, routeId, guideId)
	local s = state()
	if s.story ~= story or s.routeId ~= routeId or s.guideId ~= guideId or Coordinator.GetMode() ~= "leveling" then return end
	local engine = ns.Engine
	if guideId and (not engine or engine.GetGuideId() ~= guideId) and not (s.blockers and s.blockers[1]) then return end
	local pick = recheck(s, s.skipped)
	if pick.complete then completed(s) return end
	if pick.guideId and pick.guideId == guideId and pick.routeId == routeId then
		-- A personally accepted parallel branch can change a bounded view
		-- without changing the registered guide or starting another run.
		local current = engine and engine.GetGuide and engine.GetGuide()
		if current and current.starterOpening then
			local ok, why = engine.SetGuide(guideId)
			if not ok then ns.Print(why) end
		end
		return
	end
	if pick.waiting and s.waiting and pick.routeId == routeId and s.blockers and s.blockers[1]
		and pick.reason == s.blockers[1].reasons[1] then return end
	if pick.starter and pick.routeId == routeId and liveStatus and pick.starter.text == liveStatus.text
		and pick.starter.quest == liveStatus.quest and not pick.starter.quest then return end
	local prior = s.blockers and s.blockers[1] and s.blockers[1].reasons[1]
	local ok, why = advance(s, pick)
	if not ok then
		s.blockers = pick.blockers
		if why ~= prior then ns.Print(why) end
	end
end

local function scheduleHandoff(quest, kind)
	local s, c, engine = state(), catalog(), ns.Engine
	if s.parked and not s.story then
		if kind == "accepted" or kind == "turnedin" or kind == "removed" or kind == "log" or quest == "PLAYER_LEVEL_UP" then
			ns.Events.Coalesce(retryParked, 0.2, retryParked, skipScope)
		end
		return
	end
	if s.starter and not s.story then
		ns.Events.Coalesce(Coordinator, 0.2, retryLive)
		return
	end
	-- An abandoned welcome must not revert to a legacy pickup in the Engine.
	if kind == "removed" and c and s.guideId and engine and engine.CloseTab and engine.GetGuideId() == s.guideId then
		local def = guideDef(s.guideId)
		local profile = def and c.CONSTANTS.EXILES_REACH[def.faction]
		if profile and quest == profile.welcome and c.Personal(s.guideId).welcomeUnavailable then
			engine.CloseTab(s.guideId)
			s.blockers = blocked("Check the capital quest log; /llg resume").blockers
			ns.Print(s.blockers[1].reasons[1])
		end
	end
	local waiting = s.blockers and s.blockers[1]
	if s.story and c then
		local p = c.Player()
		if s.previewEnd then return end -- pack changes and explicit Resume recheck the boundary
		if c.CONSTANTS.CAMPAIGNS[s.story] then
			local path = c.Campaign(s.story, p.faction)
			if path and path.routeId ~= s.routeId and s.storyOption and
				(s.story == "battle-for-azeroth" or s.story == "legion") then
				ns.Events.Coalesce(retryStory, 0.2, retryStory, s.story, s.routeId, s.guideId)
				return
			end
			if path and path.routeId == s.routeId then
				if s.guideId and s.storyOption == path.optionId and not waiting then
					local gate = c.ChromieGate(path)
					if (gate.active or gate.outside or gate.inactive) and c.ExilesReachInProgress() == false then return end
				end
				ns.Events.Coalesce(retryStory, 0.2, retryStory, s.story, s.routeId, s.guideId)
				return
			end
		end
		if c.RecheckRacialStarter and c.RecheckRacialStarter(p, s.routeId, quest) then
			ns.Events.Coalesce(retryStory, 0.2, retryStory, s.story, s.routeId, s.guideId)
			return
		end
		local bridge = s.story == "five-zones" and s.routeId ~= nil and s.routeId == K.WORLD_ROUTES[p.faction]
		if s.guideId and fromCapital(c.Get("route", s.routeId)) then
			local gate = c.ChromieGate({ expansion = "cataclysm" })
			if gate.state and gate.reason ~= "wrong" then return end -- Engine owns normal travel steps.
			ns.Events.Coalesce(retryStory, 0.2, retryStory, s.story, s.routeId, s.guideId)
			return
		end
		local hyjal = s.story == "five-zones" and s.guideId == K.HYJAL_OPENING
			and (quest == c.CONSTANTS.HYJAL_START[p.faction] or quest == c.CONSTANTS.HYJAL_START.ride)
		if s.starter or s.waiting or waiting or hyjal or bridge and p.level and p.level >= K.STORY_LEVEL
			or starterSegment(s.routeId) == "nearby" and p.level and p.level >= 10 then
			ns.Events.Coalesce(retryStory, 0.2, retryStory, s.story, s.routeId, s.guideId)
		end
		return
	end
	if s.routeId and waiting then
		if quest == "PLAYER_LEVEL_UP" and waiting.guide and waiting.why == "unmet" then
			ns.Events.Coalesce(retryChapter, 0.2, retryChapter, s.routeId, s.guideId, waiting.guide)
		end
		ns.Events.Coalesce(Coordinator, 0.2, retryHandoff)
	end
end

function Coordinator:OnEnable()
	ns.On(ns.MSG.STEP_CHANGED, function(id, _, index)
		if id == state().guideId then trackBridgeQuest(index) end
	end, Coordinator)
	restore()
	ns.On(ns.MSG.PACKS_CHANGED, restore, Coordinator)
	ns.On(ns.MSG.QUEST_STATE, scheduleHandoff, Coordinator)
	ns.RegisterEvent("ZONE_CHANGED_NEW_AREA", scheduleHandoff, Coordinator)
	ns.RegisterEvent("PLAYER_ENTERING_WORLD", scheduleHandoff, Coordinator)
	ns.RegisterEvent("PLAYER_LEVEL_UP", scheduleHandoff, Coordinator)
	ns.RegisterEvent("UPDATE_FACTION", scheduleHandoff, Coordinator)
	ns.RegisterEvent("SUPER_TRACKING_CHANGED", scheduleHandoff, Coordinator)
	ns.RegisterEvent("QUEST_POI_UPDATE", scheduleHandoff, Coordinator)
	ns.RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", scheduleHandoff, Coordinator)
end

------------------------------------------------------------------------------
-- Commands and defaults
------------------------------------------------------------------------------

function Coordinator:OnInitialize()
	-- Before any OnEnable (Engine.Restore): the Engine must evaluate the restored guide in the persisted mode.
	local s = state()
	-- Older failed Next attempts persisted a skip for the chapter they left active.
	if s.routeId and s.guideId and type(s.skipped) == "table" and s.skipped[s.guideId] then
		s.skipped[s.guideId], s.blockers = nil, nil
		if not next(s.skipped) then s.skipped = nil end
	end
	if s.guideId or s.starter or s.story or s.parked then sessionMode = savedMode(s) end
	syncEngine(Coordinator.GetMode())
	pcall(ns.RegisterDefaults, K.PREF_GROUP, { mode = K.DEFAULT_MODE })
end

local function say(ok, err)
	if not ok and err then ns.Print(tostring(err)) end
end

ns.RegisterCommand(K.COMMANDS.mode, function(rest)
	rest = (rest or ""):lower():match("^%s*(%S*)")
	if rest == "" then ns.Print(Coordinator.GetMode()) return end
	say(Coordinator.SetMode(rest))
end, "mode [leveling|loremaster]")

ns.RegisterCommand(K.COMMANDS.start, function(rest)
	local id = (rest or ""):match("^%s*(%S+)")
	if not id then ns.Print(K.TEXT.usageStart) return end
	local c = catalog()
	if id:find("^route:") then say(Coordinator.StartRoute(id)) return end
	if guideExists(id) then say(Coordinator.Start(id)) return end
	if c and c.Get("route", id) then say(Coordinator.StartRoute(id)) return end
	local hits = c and c.Search(id) or {}
	local only
	for _, h in ipairs(hits) do
		if h.kind == "guide" or h.kind == "route" then
			if only then only = nil break end
			only = h
		end
	end
	if only and only.kind == "guide" then say(Coordinator.Start(only.id))
	elseif only then say(Coordinator.StartRoute(only.id))
	else ns.Print(K.TEXT.noGuide) end
end, "start <guide or route id>")

ns.RegisterCommand(K.COMMANDS.resume, function(rest) say(Coordinator.Resume((rest or ""):match("^%s*(%S+)"))) end, "resume [leveling]")
ns.RegisterCommand(K.COMMANDS.next, function() say(Coordinator.Next()) end, "next guide")
ns.RegisterCommand(K.COMMANDS.revisit, function() say(Coordinator.Revisit()) end, "revisit skipped quests")
