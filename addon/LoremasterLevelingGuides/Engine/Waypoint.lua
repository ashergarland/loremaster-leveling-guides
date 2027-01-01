-- Loremaster Leveling Guides Engine: the waypoint Nav aims at, and the spot helpers Nav
-- calls (AreaRoam, InArea, CycleSpot, SpotsExact, SpotChecked, Sex, InSight).
-- Spawn areas with candidates are a Forever feature and not ported: AreaRoam
-- and InArea answer nil / false. Sends WAYPOINT_CHANGED(wp | nil) when the
-- target changes. wp shape: Engine/README.md.

local _, ns = ...
local Api = ns.Api
local Compat = ns.Compat
local MSG = ns.MSG
local Engine = ns.Engine
local P = Engine.Own
local C = P.C

P.spotPick = setmetatable({}, { __mode = "k" }) -- goal -> chosen spot
P.spotSeen = setmetatable({}, { __mode = "k" }) -- spot -> time it was last cycled past
P.spotsRev = 0
local FORGET_SECONDS = 120
local DEFAULT_SEARCH_YARDS = 60

local function now()
	local ok, t = Api.Call("GetTime")
	return ok and type(t) == "number" and t or 0
end

local function placed(goal)
	return type(goal.map) == "number" and type(goal.x) == "number" and type(goal.y) == "number"
end

local function searchGoal(goal, state)
	if goal.escort then return false end
	if goal.t == "kill" or state.searchTarget then return true end
	for _, task in ipairs(state.tasks or {}) do
		if task.finished ~= true then return task.finished == false and P.slainTarget(task) ~= nil end
	end
	return false
end

local function wpOf(rec, goal, i, gi, search)
	local spot = P.spotPick[goal]
	if search and not spot and goal.spots then
		local first = goal.spots[1]
		if first and first.x == goal.x and first.y == goal.y then spot = first end
	end
	local x, y = goal.x, goal.y
	if spot and type(spot.x) == "number" and type(spot.y) == "number" then x, y = spot.x, spot.y end
	local radius = (spot and spot.r) or goal.r
	if search and radius == 0 then search, radius = false, nil end
	return {
		map = goal.map, x = x, y = y, r = radius or (search and DEFAULT_SEARCH_YARDS or C.ARRIVE_YARDS),
		stepKey = rec.key, stepIndex = i, goalIndex = gi, t = goal.t, text = P.goalText(goal),
		spots = goal.spots, escort = goal.escort == true, search = search or nil,
	}
end

local function signature(wp)
	if not wp then return "" end
	return table.concat({ wp.stepKey, wp.goalIndex, wp.map, wp.x, wp.y, wp.t, wp.text, wp.r, wp.search and "search" or "" }, "|")
end

local function travelQuestPoint(cue, audit)
	if not cue.map then return end
	local playerMap = Compat.GetPlayerMapId()
	local lookup = Compat.GetParentMap(playerMap) == cue.map and playerMap or cue.map
	local point = Compat.NextQuestWaypoint(cue.quest, lookup, audit)
	if audit then audit.lookupMap = lookup end
	-- A quest-wide lookup can still return a pin for the other leg.
	if not point or (point.map ~= cue.map and Compat.GetParentMap(point.map) ~= cue.map) then
		point = Compat.QuestMapPin(cue.quest, lookup, audit)
	end
	if point and (point.map == playerMap or P.distance(point.map, point.x, point.y) ~= nil) then
		point.t, point.text = "goto", cue.title
		if audit then
			audit.liveMap, audit.liveX, audit.liveY = point.map, point.x, point.y
			audit.selected = "blizzard"
		end
		return point
	end
end

-- Never borrow a later quest action's pin for the current one.
function P.computeWaypoint(audit)
	local starter = Engine.GetStarter()
	if starter then
		local point = starter.waypoint
		if not point or not placed(point) then return nil end
		if starter.travel then
			if audit then audit.travel, audit.questId = true, starter.pickup end
			return { map = point.map, x = point.x, y = point.y, r = C.ARRIVE_YARDS,
				stepKey = "approach-" .. starter.travel, goalIndex = 1, text = starter.destination or starter.title, t = "goto" }
		end
		if not starter.quest then return nil end
		return { map = point.map, x = point.x, y = point.y, r = C.ARRIVE_YARDS,
			stepKey = "starter-" .. starter.quest, goalIndex = 1, text = starter.title,
			t = starter.ready and "turnin" or "complete" }
	end
	local cache = P.evaluate()
	local focus, _, nearby = Engine.GetNearbyFocus()
	if nearby then
		if audit then
			audit.step, audit.questId, audit.action = nearby.key, nearby.quest, nearby.kind
			audit.goalIndex, audit.selected = nearby.goal, "nearby"
		end
		return nearby.waypoint
	end
	local i = focus or (cache and cache.live)
	if not i then
		if audit then audit.reason = cache and cache.finished and "finished" or "no-step" end
		return nil
	end
	return P.stepWaypoint(i, audit)
end

function P.stepWaypoint(i, audit)
	return P.actionWaypoint(P.record(i), P.guide.steps[i], i, audit)
end

function P.actionWaypoint(rec, step, i, audit)
	if audit then
		audit.step, audit.stepIndex, audit.stepState = rec.key, i, rec.state
		audit.travel = step.connector == true or nil
	end
	if rec.skipped == "manual" then
		if audit then audit.reason = "manual-skip" end
		return nil
	end
	if rec.shrine then
		if audit then audit.questId, audit.action = rec.shrine.quest, rec.shrine.t end
		return wpOf(rec, rec.shrine, i, 1, false)
	end
	for gi, goal in ipairs(step.goals or {}) do
		local gs = rec.goals[gi]
		if gs and not gs.done and not gs.inapplicable and not gs.optional and not gs.passive then
			local task = goal.t == "complete" or (goal.t == "turnin" and (gs.objective or gs.questWideLabel))
			local search = searchGoal(goal, gs)
			local authored = placed(goal) and not gs.liveOnly and not (task and goal.t == "turnin")
			local phase, localMap, trip
			if task or goal.t == "turnin" then phase, localMap, trip = P.travelPhase(step) end
			local departure = phase == "departure" and trip
			if audit then
				audit.questId, audit.action, audit.goalIndex, audit.objectiveIndex =
					gs.travelCue and gs.travelCue.quest or goal.quest, task and "complete" or goal.t, gi, gs.objectiveIndex or goal.oi
				audit.phase, audit.phaseMap = phase, localMap
				if phase or goal.t == "goto" or goal.escort then audit.travel = true end
				if placed(goal) then
					audit.authoredMap, audit.authoredX, audit.authoredY, audit.authoredAction = goal.map, goal.x, goal.y, goal.t
					audit.authoredArea = goal.area ~= nil or nil
					if task and goal.t == "turnin" then audit.authoredReason = "not-an-objective" end
				end
			end
			if gs.blocked or gs.tracker or (gs.unknown and goal.t == "accept") then
				if audit then audit.reason = gs.blocked and "prerequisite" or gs.tracker and "tracker-turn-in" or "unreadable" end
				return nil
			end
			if gs.entrance then
				if audit then
					audit.travel, audit.phase, audit.phaseMap = true, "entrance", gs.entrance.map
					audit.action, audit.selected = "goto", "guide"
				end
				return wpOf(rec, gs.entrance, i, gi, false)
			end
			if gs.travelCue then
				local point = travelQuestPoint(gs.travelCue, audit)
				if point then return wpOf(rec, point, i, gi, false) end
				if audit then audit.reason = "no-destination" end
				return nil
			end
			if gs.interaction then
				if audit then audit.action, audit.selected = gs.interaction.t, "guide" end
				return wpOf(rec, gs.interaction, i, gi, false)
			end
			if gs.pendingTurnIn and not task and not departure then
				if audit then audit.reason = "not-ready" end
				return nil
			end
			if phase and goal.map ~= localMap then authored = false end
			if audit and phase and goal.map and goal.map ~= localMap then audit.authoredReason = "phase-map" end
			local returnTrip = not authored and gs.tracker == false
			if (task or returnTrip or phase) and ns.QuestState.IsOnQuest(goal.quest) == true then
				local map = localMap or ns.Compat.GetPlayerMapPosition()
				-- A reviewed local stop can be more useful than a quest-wide pin for another task.
				local spot = task and authored and goal.spots and #goal.spots == 1 and goal.spots[1]
				local fixed = spot and spot.r == 0 and spot.x == goal.x and spot.y == goal.y
					and (map or Compat.GetPlayerMapId()) == goal.map
				if not fixed and (not authored or gs.multiple or (map and map ~= goal.map)) then
					if audit then audit.lookupMap = map end
					local point = ns.Compat.NextQuestWaypoint(goal.quest, map, audit)
					-- The world map's own quest marker: the objective area while working, the "?" once ready.
					if not point and (task or goal.t == "turnin") and not departure then
						point = ns.Compat.QuestMapPin(goal.quest, map, audit)
					end
					if audit and point then
						audit.liveMap, audit.liveX, audit.liveY = point.map, point.x, point.y
						if phase and point.map ~= localMap then audit.liveReason = "phase-map" end
					end
					if point and (not phase or point.map == localMap) then
						if audit then audit.selected = "blizzard" end
						point.t = (departure or task) and "complete" or "turnin"
						point.text = departure and departure.name or gs.questWideLabel or gs.objective or P.goalText(goal)
						if gs.questWideLabel then search = false end
						if search then point.r = goal.r end
						return wpOf(rec, point, i, gi, search)
					end
				end
			end
			if departure then
				if audit then audit.selected = "guide" end
				return wpOf(rec, { map = departure.map, x = departure.x, y = departure.y,
					t = "complete", text = departure.name }, i, gi, false)
			end
			if authored then
				if audit then audit.selected = "guide" end
				return wpOf(rec, goal, i, gi, search)
			end
			if goal.quest then
				if audit then audit.reason = "no-destination" end
				return nil
			end
		end
	end
	return nil
end

function Engine.GetStarter()
	if P.guide or P.mode ~= "leveling" then return end
	local co = ns.Coordinator
	if co and co.Current then return co.Current().starter end
end

function Engine.RefreshStarter()
	if P.guide then return end
	P.syncWaypoint()
	P.send(MSG.STEP_STATE)
end

function Engine.GetWaypoint()
	return P.computeWaypoint()
end

function P.syncWaypoint()
	local audit = ns.PlaytestRecording and ns.PlaytestRecording() and
		{ trigger = P.auditTrigger or "refresh", triggerQuest = P.auditQuest } or nil
	P.auditTrigger, P.auditQuest = nil, nil
	local wp = P.computeWaypoint(audit)
	if audit then
		local current = ns.Coordinator and ns.Coordinator.Current()
		audit.route, audit.guide, audit.mode = current and current.routeId, P.guideId, P.mode
		audit.chapter = P.guide and P.guide.chapterKey
		audit.uiMapId = ns.Compat.GetPlayerMapId()
		if audit.uiMapId ~= P.auditMap then audit.previousMap = P.auditMap end
		P.auditMap = audit.uiMapId
		local ok, timeline = Api.Call("UnitChromieTimeID", "player")
		if ok then audit.timeline = ns.Compat.Read.integer(timeline, 0) end
		local taxi, vehicle
		ok, taxi = Api.Call("UnitOnTaxi", "player")
		if ok then audit.taxi = ns.Compat.Read.boolean(taxi) end
		ok, vehicle = Api.Call("UnitInVehicle", "player")
		if ok then audit.vehicle = ns.Compat.Read.boolean(vehicle) end
		local q, qs = audit.questId, ns.QuestState
		local previous = P.auditStep
		if previous and (previous.guide ~= audit.guide or previous.step ~= audit.step) then
			audit.previousGuide, audit.previousStep = previous.guide, previous.step
			if previous.guide ~= audit.guide then
				audit.advanceReason = "guide-changed"
			else
				local rec = P.record(previous.index)
				audit.advanceReason = rec and (rec.skipped == "manual" and "manual-skip"
					or not rec.applicable and "inapplicable" or rec.done and "resolved") or "step-changed"
			end
			if previous.quest then
				audit.previousQuest = previous.quest
				audit.previousPersonal, audit.previousAccount =
					qs.IsCompleted(previous.quest), qs.IsCompletedOnAccount(previous.quest)
			end
		end
		P.auditStep = audit.step and { guide = audit.guide, step = audit.step, index = audit.stepIndex, quest = q } or nil
		if q then
			audit.active, audit.ready, audit.personal, audit.account =
				qs.IsOnQuest(q), qs.ReadyForTurnIn(q), qs.IsCompleted(q), qs.IsCompletedOnAccount(q)
		end
		if wp then
			audit.selected = audit.selected or "guide"
			audit.targetMap, audit.targetX, audit.targetY = wp.map, wp.x, wp.y
		end
		ns.Fire(MSG.PLAYTEST_DIAGNOSTIC, "waypoint", audit)
	end
	local sig = signature(wp)
	if sig == P.waypointSig then return end
	P.waypointSig = sig
	P.send(MSG.WAYPOINT_CHANGED, wp)
end

function Engine.AreaRoam() return nil end

function Engine.InArea() return false end

-- Whether every spot of the goal is an exact point (radius 0).
function Engine.SpotsExact(goal)
	if type(goal) ~= "table" or type(goal.spots) ~= "table" or #goal.spots == 0 then return false end
	for _, s in ipairs(goal.spots) do
		if s.r ~= 0 then return false end
	end
	return true
end

function Engine.SpotChecked(spot)
	local t = type(spot) == "table" and P.spotSeen[spot]
	return t ~= nil and t ~= false and now() - t <= FORGET_SECONDS
end

-- Move a goal with several spots on to the spot `index`, else the nearest one
-- not checked lately. Returns its index, or nil without two spots.
function Engine.CycleSpot(stepIndex, goalIndex, index)
	local step = P.guide and P.guide.steps[stepIndex]
	local goal = step and step.goals and step.goals[goalIndex]
	if stepIndex == nil then
		local _, _, nearby = Engine.GetNearbyFocus()
		if nearby and nearby.goal == goalIndex then goal = nearby.spotGoal end
	end
	if not (goal and type(goal.spots) == "table" and #goal.spots > 1) then return nil end
	local current = P.spotPick[goal] or goal.spots[1]
	P.spotSeen[current] = now()
	local target = index and goal.spots[index]
	if not target then
		local best
		for _, s in ipairs(goal.spots) do
			if s ~= current then
				local d = P.distance(goal.map, s.x, s.y)
				local rank = (Engine.SpotChecked(s) and 1e9 or 0) + (d or 1e8)
				if not best or rank < best.rank then best = { spot = s, rank = rank } end
			end
		end
		target = best and best.spot
	end
	if not target then return nil end
	P.spotPick[goal] = target
	P.spotsRev = P.spotsRev + 1
	P.syncWaypoint()
	for i, s in ipairs(goal.spots) do
		if s == target then return i end
	end
	return nil
end

-- Escort tracking is Nav's (Escort.lua); the Engine reports unknown.
function Engine.Sex() return nil end

function Engine.InSight() return false end
