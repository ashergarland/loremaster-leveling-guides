-- Loremaster Leveling Guides Engine: step evaluation and view models.
-- P.evaluate() walks the guide from step 1 to the first open step (lazily,
-- cached per generation; later steps are evaluated when a view asks).
-- Both modes use personal goals, even on legacy skip="credit" guides.
-- Manual skips defer work; achievement indicators are not work.
-- Names are read at call time with fallback strings; works with every later
-- module absent.

local _, ns = ...
local Engine = ns.Engine
local P = Engine.Own
local C = P.C
-- Exact English client names for reviewed capture objectives. Keep these out
-- of the pack wire format until it can carry localized target metadata.
local CAPTURE_TARGETS = { [14129] = "Runaway Shredder" }

-- These active-only referrals have a transport between pickup and turn-in.
-- Location evidence and map conversions: Engine/README.md.
local TRANSPORT = {
	[27721] = { map = 85, x = 39.95, y = 50.90, zone = "Orgrimmar", arrival = 80,
		name = "Cenarion Emissary Blackhoof", note = "In the Valley of Wisdom, ask for passage to Moonglade." },
	[27726] = { map = 84, x = 82.6, y = 28.2, zone = "Stormwind", arrival = 80,
		name = "Cenarion Emissary Jademoon", note = "In the gardens of Stormwind Keep, ask for passage to Moonglade." },
	[25316] = { map = 80, x = 46.0, y = 45.6, zone = "Moonglade", arrival = 198,
		name = "Aronus", action = "Ride Aronus", note = "Mount the green drake beside Windsong to fly to Nordrassil." },
}

local function stepKey(step, i)
	if type(step.key) == "string" and step.key ~= "" then return step.key end
	return "s" .. i
end
P.stepKey = stepKey

-- Optional-group state: the Coordinator's answer when it gives one (a map
-- id -> bool or a list of { id, enabled }), else the Engine's own switch.
function P.groupEnabled(guideId, groupId)
	local coordinator = ns.Coordinator
	if type(coordinator) == "table" and type(coordinator.GetOptionalGroups) == "function" then
		local ok, groups = pcall(coordinator.GetOptionalGroups, guideId)
		if ok and type(groups) == "table" then
			if groups[groupId] ~= nil then return groups[groupId] == true end
			for _, g in ipairs(groups) do
				if type(g) == "table" and g.id == groupId then return g.enabled == true end
			end
			return false
		end
	end
	return P.gstate(guideId).optional[groupId] == true
end

local function whenState(gs, step, key, reached)
	-- Recheck authored turn-in alternatives after changes to quest history.
	-- Other arrival conditions (e.g. onquest) still latch on reaching the step.
	for _, p in ipairs(step.when) do
		if p.k == "turnedin" then return P.whenHolds(step.when) end
	end
	if gs.when[key] ~= nil then return gs.when[key] end
	local v = P.whenHolds(step.when)
	if reached and v ~= nil then gs.when[key] = v end
	return v
end

function P.stepApplicable(ctx, step, key, reached)
	if step.only and Engine.Matches(step.only) == false then return false end
	if not Engine.ApproachEnabled(step) then return false end
	local uncertain
	if step.when then
		local applies = whenState(ctx.gs, step, key, reached)
		if applies == false then return false end
		uncertain = applies == nil and step.when[1] and step.when[1].k == "onquest"
			and step.when[2] and step.when[2].k == "turnedin"
	end
	if step.optionalGroup and not P.groupEnabled(ctx.guideId, step.optionalGroup) then return false end
	return true, uncertain
end

local function newContext()
	return { guideId = P.guideId, gs = P.gstate(P.guideId) }
end

local function summarize(rec)
	local open, unknown, blocked
	for _, g in ipairs(rec.goals) do
		if not g.inapplicable and not g.optional and not g.passive then
			rec.required = true
			if not g.done then
				if g.blocked then blocked = true elseif g.unknown then unknown = true else open = true end
			end
		end
	end
	rec.state = (open and "open") or (unknown and "unknown") or (blocked and "blocked") or "done"
	if not rec.required and rec.indicator then rec.state = "unknown" end
	rec.done = rec.state == "done"
end

local function evalStep(ctx, i, reached)
	local step = P.guide.steps[i]
	local key = stepKey(step, i)
	local rec = { index = i, key = key, goals = {} }
	ctx.stepKey = key
	ctx.reached = reached
	local applicable, uncertain = P.stepApplicable(ctx, step, key, reached)
	if not applicable then
		rec.applicable, rec.skipped, rec.state = false, "inapplicable", "done"
		return rec
	end
	rec.applicable = true
	for gi, goal in ipairs(step.goals or {}) do
		rec.goals[gi] = P.goalState(ctx, step, goal, gi)
		if uncertain and goal.t == "accept" and not rec.goals[gi].done then rec.goals[gi].unknown = true end
		if goal.t == "achieve" and not rec.goals[gi].inapplicable then rec.indicator = true end
	end
	-- 53:749: a personally accepted shrine return precedes the next pickup.
	-- Use Takrik's reclaimed-shrine location, not his earlier wolf camp.
	local pickup = step.goals[1]
	if reached and pickup and pickup.quest == 25297 and pickup.t == "accept" and not rec.goals[1].done
		and pickup.map == 198 and ns.Compat.GetPlayerFaction() == "Horde"
		and ns.QuestState.IsOnQuest(25279) == true and ns.QuestState.ReadyForTurnIn(25279) == true
		and ns.QuestState.IsCompleted(25279) == false then
		rec.shrine = { t = "turnin", quest = 25279, npc = 39432, map = 198, x = 28.4, y = 29.9,
			text = "Turn in: The Shrine Reclaimed", title = "The Shrine Reclaimed" }
	end
	summarize(rec)
	if rec.done then
		if reached and not ctx.gs.seen[key] then rec.skipped = "done" end
	elseif rec.required and ctx.gs.manual[key] then
		rec.skipped = "manual"
	end
	return rec
end

function P.evaluate()
	local guide = P.guide
	if not guide then return nil end
	local cache = P.cache
	if cache and cache.gen == P.gen and cache.mode == P.mode and cache.guideId == P.guideId then return cache end
	local ctx = newContext()
	cache = { gen = P.gen, mode = P.mode, guideId = P.guideId, ctx = ctx, recs = {}, live = nil }
	P.cache = cache
	local steps = guide.steps or {}
	local deferred, indicator, required
	for i = 1, #steps do
		local rec = evalStep(ctx, i, true)
		cache.recs[i] = rec
		if rec.required then required = true end
		if rec.skipped == "manual" then
			deferred = deferred or i
		elseif rec.indicator and not rec.required then
			indicator = indicator or i
		elseif rec.required and not rec.done then
			cache.live = i
			ctx.gs.seen[rec.key] = true
			break
		end
	end
	-- Return to the first outstanding skip so the player can undo it.
	-- An indicator-only guide has no personal evidence and cannot finish.
	cache.live = cache.live or deferred or (not required and indicator or nil)
	cache.finished = required == true and not cache.live
	cache.count = #steps
	P.liveKey = cache.live and cache.recs[cache.live].key or nil
	return cache
end

-- Record of any step; steps after the live one are evaluated without latching.
function P.record(i)
	local cache = P.evaluate()
	if not cache or type(i) ~= "number" or i < 1 or i > cache.count then return nil end
	local rec = cache.recs[i]
	if not rec then
		rec = evalStep(cache.ctx, i, false)
		cache.recs[i] = rec
	end
	return rec
end

function P.goalText(goal)
	if type(goal.text) == "string" and goal.text ~= "" then return goal.text end
	local t, T = goal.t, C.TEXT
	local fmt = T[t]
	local here = T.here
	if t == "accept" or t == "turnin" or t == "complete" then
		return string.format(fmt, goal.title or P.name("quest", goal.quest) or T.something)
	elseif t == "kill" then
		return string.format(fmt, goal.target or T.something)
	elseif t == "collect" or t == "use" then
		return string.format(fmt, goal.itemName or P.name("item", goal.item) or T.something)
	elseif t == "talk" then
		return string.format(fmt, goal.npcName or P.name("npc", goal.npc) or T.something)
	elseif t == "interact" then
		return string.format(fmt, goal.objName or P.name("object", goal.object) or T.something)
	elseif t == "goto" or t == "enter" or t == "hearth" or t == "sethome" or t == "getfp" or t == "fly" or t == "die" then
		return string.format(fmt, goal.location or P.name("area", goal.area) or here)
	elseif t == "cast" then
		return string.format(fmt, goal.spellName or P.name("spell", goal.spell) or T.something)
	elseif t == "level" then
		return string.format(fmt, tonumber(goal.level) or 0)
	elseif t == "wait" then
		return string.format(fmt, tonumber(goal.seconds) or 0)
	elseif t == "achieve" then
		return string.format(fmt, goal.achievementName or P.name("achievement", goal.achievement) or T.something)
	end
	return goal.note or tostring(t or "")
end

-- A single quest spanning two maps with a travel cue. Only the observed
-- departure or arrival frame can change the cue, never quest progression.
function P.travelPhase(step)
	if not step.note or not step.goals then return end
	local first, last = step.goals[1], step.goals[#step.goals]
	if not first or first.t ~= "accept" or last.t ~= "turnin" or first.quest ~= last.quest
		or not first.map or not last.map or first.map == last.map then return end
	local map = ns.Compat.GetPlayerInfo().mapId
	local trip = step.connector and #step.goals == 2 and TRANSPORT[first.quest]
	if trip and first.map == trip.map and last.map == trip.arrival and ns.QuestState.IsOnQuest(first.quest) == true then
		if map == trip.map then return "departure", map, trip end
		if map == trip.arrival then return "arrival", map, trip end
	end
	-- The two Exile departures also land on the Waking Shores. A legacy
	-- capital pin is only useful after reaching that capital.
	if (first.quest == 55991 or first.quest == 59985) and map ~= last.map then return "departure", map end
	if map == first.map then return "departure", map end
	if map == last.map then return "arrival", map end
end

local function goalView(goal, gs, gi, phase, map)
	local text = gs.objective or P.goalText(goal)
	if gs.pendingTurnIn and not gs.objective and goal.title then text = goal.title end
	local location = gs.entrance or gs.interaction or (goal.t == "turnin" and (gs.pendingTurnIn or gs.tracker) and {} or goal)
	if phase and goal.t ~= "accept" and goal.map ~= map then location = {} end
	if gs.tracker then text = "Turn in via the quest tracker: " .. (goal.title or C.TEXT.something) end
	if goal.t == "achieve" then
		local status = gs.accountCredit == true and "earned" or gs.accountCredit == false and "not earned" or "credit unknown"
		text = text .. " (Warband: " .. status .. ")"
	end
	return {
		index = gi, quest = goal.quest, t = gs.objective and "complete" or goal.t, text = text, done = gs.done == true, optional = goal.optional == true,
		manual = gs.manual == true, unknown = gs.unknown == true, blocked = gs.blocked == true,
		accountCredit = gs.accountCredit,
		have = gs.have, need = gs.need, map = location.map, x = location.x, y = location.y, r = location.r,
		inapplicable = gs.inapplicable or nil,
	}
end

function P.stepTitle(step)
	if type(step.title) == "string" and step.title ~= "" then return step.title end
	local goal = step.goals and step.goals[1]
	return goal and P.goalText(goal) or ""
end

-- "monster" also covers conversations and captures. Only explicit kill wording is
-- safe to promote to an exact-name action. Other languages keep the client's text.
function P.slainTarget(task)
	if task.type ~= "monster" or not task.text then return end
	local text = task.text:gsub("^%d+%s*/%s*%d+%s+", ""):gsub(":?%s*%d+%s*/%s*%d+$", "")
	local name = text:match("^(.+) slain%.?$") or text:match("^(.+) killed%.?$") or text:match("^Kill (.-)%.?$")
	if name and #name <= 80 and name:match("^[%a][%w .'-]*$") then return name end
end

local function taskRows(gs, gi)
	if not gs.tasks then return end
	local rows, found = {}, false
	for _, task in ipairs(gs.tasks) do
		-- A partially readable list may show progress, but must not enable new target buttons.
		local name
		if not gs.missingTaskLabel then name = P.slainTarget(task) end
		if name then found = true end
		rows[#rows+1] = {
			index = gi, objectiveIndex = task.objectiveIndex, t = name and "kill" or "complete", target = name,
			text = name and string.format(C.TEXT.kill, name) or task.text or gs.missingTaskLabel,
			done = task.finished == true, unknown = task.finished == nil or not task.text,
			have = task.have, need = task.have and task.need,
		}
	end
	if found or #rows > 1 then return rows end
end

function Engine.GetStepView(index)
	local rec = P.record(index)
	if not rec then return nil end
	local step = P.guide.steps[index]
	local goals = {}
	local phase, map, trip
	local active = not rec.skipped and (index == P.cache.live or index == Engine.GetNearbyFocus())
	if active then phase, map, trip = P.travelPhase(step) end
	for gi, goal in ipairs(step.goals or {}) do
		goals[gi] = goalView(goal, rec.goals[gi] or {}, gi, phase, map)
	end
	if active and rec.shrine then
		return { index = index, key = rec.key, title = rec.shrine.title, state = "open",
			note = "Speak to Takrik Ragehowl at the shrine.", targets = { "Takrik Ragehowl" },
			goals = { goalView(rec.shrine, {}, 1) } }
	end
	local note, targetName, targets, travelZone = step.note, nil, {}, nil
	if phase == "arrival" and rec.goals[1].done then note = nil end
	if active then
		local seen, first = {}, true
		local function addTarget(name)
			if name and not seen[name] then targets[#targets + 1], seen[name] = name, true end
		end
		for gi, gs in ipairs(rec.goals) do
			if not (gs.done or gs.optional or gs.inapplicable or gs.passive) then
				local goal = step.goals[gi]
				local objectiveTarget = gs.searchTarget or CAPTURE_TARGETS[goal.quest]
				if gs.tasks and not objectiveTarget and phase ~= "departure" then
					goals[gi].tasks = taskRows(gs, gi)
					for _, task in ipairs(goals[gi].tasks or {}) do
						if not task.done and not task.unknown then addTarget(task.target) end
					end
				end
				if not gs.unknown and not gs.blocked and not gs.entrance and phase ~= "departure" then
					local name
					if goal.t == "complete" and ns.QuestState.IsOnQuest(goal.quest) == true then
						name = objectiveTarget
						targetName = targetName or name
					elseif goal.t == "kill" then
						name = goal.target
						goals[gi].target, goals[gi].detail = name, goal.note
					elseif goal.t == "accept" or goal.t == "talk" or (goal.t == "turnin" and not gs.objective
						and ns.QuestState.ReadyForTurnIn(goal.quest) == true) then
						name = goal.npcName or (goal.npc and ns.Names and ns.Names.Lookup("npc", goal.npc))
					end
					addTarget(name)
				end
				if first then
					first = false
					if gs.tracker then
						note = nil
					elseif goal.t == "goto" and gs.entrance and gs.direction then
						note, goals[gi].text = gs.direction, gs.entrance.text
					elseif trip and goal.t == "turnin" and phase == "departure" then
						local row = goals[gi]
						row.t, row.text = "complete", trip.action or string.format(C.TEXT.talk, trip.name)
						row.map, row.x, row.y = trip.map, trip.x, trip.y
						note, travelZone = trip.note, trip.zone
						addTarget(trip.name)
					elseif trip and goal.t == "turnin" and phase == "arrival" and ns.QuestState.ReadyForTurnIn(goal.quest) == true then
						travelZone = ns.Compat.GetMapName(map)
						note = map == 80 and "Speak to Emissary Windsong in Nighthaven." or "Speak to Ysera at Nordrassil."
					elseif goal.t == "accept" and goal.requires and (gs.blocked or gs.unknown) then
						for _, req in ipairs(goal.requires.all or { goal.requires }) do
							if req.reputation and Engine.EvalRequires(req) ~= true then
								note = "Requires " .. Engine.ReputationLabel(req) .. "."
								break
							end
						end
					elseif goal.note and (goal.t == "accept" or goal.t == "complete" or (goal.t == "turnin" and phase ~= "departure" and not gs.objective
						and ns.QuestState.ReadyForTurnIn(goal.quest) == true)) then
						note = goal.note
					elseif not note then
						note = gs.direction
						if note == goals[gi].text then note = nil end
					end
				end
			end
		end
	end
	if not note and rec.state == "unknown" then
		note = rec.indicator and not rec.required and "No personal story requirement is mapped here."
			or "Check your quest log. Progress will recheck when it updates."
	end
	return {
		index = index, key = rec.key, title = P.stepTitle(step), note = note, targetName = targetName, targets = targets, state = rec.state,
		skipped = rec.skipped, connector = step.connector == true, optionalGroup = step.optionalGroup, travelZone = travelZone,
		credits = step.credits, goals = goals,
	}
end

function Engine.GetLiveStep()
	local cache = P.evaluate()
	return cache and cache.live or nil
end

Engine.GetStepIndex = Engine.GetLiveStep

-- Guide order, starting at the live step. The interaction layer owns offers;
-- this view only reads authored goals and current character state.
local function matchesGiver(goal, id, source)
	if source == "object" then return goal.object == id and not goal.npc end
	return goal.npc == id and not goal.object
end

local function conflictsFor(cache)
	if cache.conflicts then return cache.conflicts end
	local conflicts = {}
	-- Keep linked breadcrumbs manual, but allow their destination when WoW offers it.
	for _, step in ipairs((cache.guide or P.guide).steps) do
		for _, goal in ipairs(step.goals or {}) do
			for _, id in ipairs(goal.crumbs or {}) do
				-- Windsong's ride is the selected approach, not an incidental breadcrumb.
				if id ~= cache.ride or goal.quest ~= 25317 then conflicts[id] = true end
			end
			for _, id in ipairs(goal.closedBy or {}) do conflicts[id] = true end
		end
	end
	cache.conflicts = conflicts
	return conflicts
end

function P.canPickUp(cache, goal, state)
	local id, qs = goal.quest, ns.QuestState
	return id and not goal.item and not (state.inapplicable or state.optional or state.done or state.unknown
		or state.blocked or conflictsFor(cache)[id] or cache.ctx.gs.skipq[id] or (goal.closedBy and #goal.closedBy > 0))
		and (not goal.only or Engine.Matches(goal.only) == true)
		and qs.IsOnQuest(id) == false and qs.IsCompleted(id) == false and qs.ReadyForTurnIn(id) == false
		and Engine.EvalRequires(goal.requires) == true
end

local function canHandIn(cache, goal, state)
	local id, qs = goal.quest, ns.QuestState
	return id and not (cache.ctx.gs.skipq[id] or state.inapplicable or state.optional or state.done
		or state.unknown or state.blocked or state.tracker)
		and (not goal.only or Engine.Matches(goal.only) == true)
		and qs.IsOnQuest(id) == true and qs.ReadyForTurnIn(id) == true and qs.IsCompleted(id) == false
end

-- Route order is a priority, not a restriction on which eligible dialog can be open.
local function candidates(kind, giverId, source, eligible, requested)
	local cache = P.evaluate()
	local out, seen = {}, {}
	if not (cache and cache.live and giverId) or Engine.GuideMatches(P.guide) ~= true
		or Engine.Eligibility(P.guide) ~= "met" then return out end
	local steps, ctx = P.guide.steps, cache.ctx
	for i = cache.live, #steps do
		local step, rec = steps[i], P.record(i)
		if rec.applicable and not rec.skipped and not ctx.gs.manual[rec.key]
			and (not step.only or Engine.Matches(step.only) == true)
			and (not step.when or P.whenHolds(step.when) == true) then
			for gi, goal in ipairs(step.goals or {}) do
				local state, id = rec.goals[gi], goal.quest
				if goal.t == kind and (not requested or id == requested) and not seen[id]
					and matchesGiver(state.finisher or goal, giverId, source) and eligible(cache, goal, state) then
					out[#out + 1], seen[id] = id, true
					if requested then return out end
				end
			end
		end
	end
	return out
end

local function addPickups(out, guide, giverId, onlyQuest)
	if not guide or Engine.GuideMatches(guide) ~= true or Engine.Eligibility(guide) ~= "met" then return end
	local saved = P.store().g[guide.id] or {}
	local cache = { guide = guide, ride = onlyQuest, ctx = { gs = { skipq = saved.skipq or {} } } }
	for i, step in ipairs(guide.steps) do
		if not step.optionalGroup and not (saved.manual and saved.manual[stepKey(step, i)])
			and (not step.only or Engine.Matches(step.only) == true)
			and (onlyQuest and step.connector or not onlyQuest and not step.connector and not step.when) then
			for _, goal in ipairs(step.goals) do
				if goal.t == "accept" and matchesGiver(goal, giverId, "npc") and not goal.optional
					and (not onlyQuest or goal.quest == onlyQuest and ns.Compat.GetPlayerMapId() == goal.map)
					and P.canPickUp(cache, goal, {}) then
					out[#out + 1] = goal.quest
				end
			end
		end
	end
end

function Engine.GetAcceptCandidates(giverId, source)
	local co = ns.Coordinator
	if co and co.PickupsPaused and co.PickupsPaused(P.guideId) then return {} end
	local out = candidates("accept", giverId, source, P.canPickUp)
	if source ~= "npc" or not giverId or not co or P.mode ~= "leveling" then return out end
	local current = #out
	if co.RidePickup then
		local opening, ride = co.RidePickup()
		if ride then
			addPickups(out, opening, giverId, ride)
			return out, current, "ride"
		end
	end
	if P.guide and co.PickupChapter and Engine.GuideMatches(P.guide) == true and Engine.Eligibility(P.guide) == "met" then
		addPickups(out, co.PickupChapter(P.guideId), giverId)
	end
	return out, current, "next-chapter"
end

local function shrineReturn(giverId, source)
	local cache = P.evaluate()
	local rec = cache and cache.live and cache.recs[cache.live]
	local goal = rec and not rec.skipped and rec.shrine
	if goal and source == "npc" and matchesGiver(goal, giverId, source) and Engine.GuideMatches(P.guide) == true
		and Engine.Eligibility(P.guide) == "met" and canHandIn(cache, goal, {}) then return goal.quest end
end

function Engine.GetTurnInCandidates(giverId, source)
	local out = candidates("turnin", giverId, source, canHandIn)
	local id = shrineReturn(giverId, source)
	if id then table.insert(out, 1, id) end
	return out
end

function Engine.CanAutoTurnIn(questId, giverId, source)
	return questId ~= nil and (shrineReturn(giverId, source) == questId
		or candidates("turnin", giverId, source, canHandIn, questId)[1] == questId)
end

function Engine.GetStepCount()
	return P.guide and #(P.guide.steps or {}) or 0
end

function Engine.Applies(index)
	local rec = P.record(index)
	return rec ~= nil and rec.applicable == true
end

-- Position of `index` among the steps that apply (steps of a disabled
-- optional group or another race do not count).
function Engine.StepNumber(index)
	if not P.guide or type(index) ~= "number" or index < 1 or index > #P.guide.steps then return nil end
	local ctx, n = newContext(), 0
	for i = 1, index do
		local step = P.guide.steps[i]
		if P.stepApplicable(ctx, step, stepKey(step, i), false) then n = n + 1 end
	end
	return n
end

function Engine.IsFinished()
	return P.guide ~= nil and P.evaluate().finished == true
end

function Engine.GetProgress()
	local out = { stepsDone = 0, stepsTotal = 0, goalsDone = 0, goalsTotal = 0 }
	if not P.guide then return out end
	for i = 1, #P.guide.steps do
		local rec = P.record(i)
		if rec.required then
			out.stepsTotal = out.stepsTotal + 1
			if rec.done then out.stepsDone = out.stepsDone + 1 end
			for _, g in ipairs(rec.goals) do
				if not g.inapplicable and not g.optional and not g.passive then
					out.goalsTotal = out.goalsTotal + 1
					if g.done then out.goalsDone = out.goalsDone + 1 end
				end
			end
		end
	end
	return out
end
