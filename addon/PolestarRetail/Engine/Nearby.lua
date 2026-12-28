-- Temporary navigation focus, never a second route cursor.
local _, ns = ...
local E, P, Compat = ns.Engine, ns.Engine.Own, ns.Compat
local focus, lastPick

ns.RegisterDefaults("ui", { nearby = true, nearbyRadius = 600, nearbyRows = 4, nearbyCollapsed = false })

local function action(cache, i)
	local step, rec = P.guide.steps[i], P.record(i)
	if not rec or not rec.applicable or rec.skipped or rec.done or rec.shrine or cache.ctx.gs.manual[rec.key]
		or (step.only and E.Matches(step.only) ~= true) or (step.when and P.whenHolds(step.when) ~= true) then return end
	for gi, gs in ipairs(rec.goals) do
		if not (gs.done or gs.inapplicable or gs.optional or gs.passive) then
			-- Never jump to a later goal/finisher just because it is closer.
			local goal = step.goals[gi]
			local q, qs = goal.quest, ns.QuestState
			if not q or gs.unknown or gs.blocked or gs.manual or gs.tracker or gs.entrance or gs.interaction or cache.ctx.gs.skipq[q]
				or (goal.only and E.Matches(goal.only) ~= true) then return end
			local kind = (gs.objective or goal.oi) and "complete" or goal.t
			if kind == "accept" then
				if not P.canPickUp(cache, goal, gs) then return end
			elseif qs.IsOnQuest(q) ~= true or qs.IsCompleted(q) ~= false then return
			elseif kind == "turnin" then
				if qs.ReadyForTurnIn(q) ~= true then return end
			elseif kind ~= "complete" or qs.ReadyForTurnIn(q) ~= false then return end
			local wp = P.stepWaypoint(i)
			if not wp or wp.goalIndex ~= gi or wp.t == "goto" then return end
			return { index = i, key = rec.key, goal = gi, quest = q, kind = kind,
				title = P.stepTitle(step), text = gs.questWideLabel and wp.text or gs.objective or P.goalText(goal),
				have = not gs.questWideLabel and gs.have or nil, need = not gs.questWideLabel and gs.need or nil,
				map = wp.map, x = wp.x, y = wp.y, run = E.GetRunId(), mode = P.mode, guide = P.guideId }
		end
	end
end

local HUB, FIELD, MARGIN = 65, 240, 15

local function radius()
	return math.max(100, math.min(2000, tonumber(ns.Get("ui.nearbyRadius")) or 600))
end

local function close(a, b, yards)
	if not a or not b or a.map ~= b.map then return false end
	local ai, ax, ay = Compat.MapToWorld(a.map, a.x, a.y)
	local bi, bx, by = Compat.MapToWorld(b.map, b.x, b.y)
	return ai and ai == bi and (ax - bx)^2 + (ay - by)^2 <= yards^2
end

-- Only plain, single-quest steps with mapped endpoints can share a trip.
-- A connector may be an ordinary starter quest, not just a travel instruction.
local function trip(step, map)
	if not map or not step or step.when or step.optionalGroup or P.travelPhase(step) then return end
	local goals, mapped = step.goals, true
	local start, finish = goals[1], goals[#goals]
	if not start or start.t ~= "accept" or finish.t ~= "turnin" or start.item or start.closedBy then return end
	for i, g in ipairs(goals) do
		if g.quest ~= start.quest or (g.map and g.map ~= map) or g.escort or g.optional
			or (g.only and E.Matches(g.only) ~= true) then return end
		if i > 1 and i < #goals and g.t ~= "complete" and not (g.oi and P.C.OBJECTIVE[g.t]) then return end
		if not g.map or not g.x or not g.y then mapped = false end
	end
	-- An accepted quest may still have a usable live action without a mapped return.
	if not mapped then return nil, nil, nil, true end
	return start, finish, #goals > 2 and goals[2] or nil
end

local function requiresTurnIn(pickup, q)
	local req = pickup.requires
	if not req then return false end
	for _, gate in ipairs(req.all or { req }) do
		if gate.quest == q and (not gate.state or gate.state == "completed") then return true end
	end
	return false
end

-- A delivery to the work site is part of this trip only when it opens a
-- mapped quest there that returns to our hub. Never infer this from distance alone.
local function fieldDelivery(i, map, finish, hub, field)
	local steps = P.guide.steps
	local follow = steps[i + 1]
	if not follow or follow.chapterKey ~= steps[i].chapterKey or not close(finish, field, FIELD) then return false end
	local start, back, work = trip(follow, map)
	return work and start.npc and start.npc == finish.npc and requiresTurnIn(start, finish.quest)
		and close(start, finish, HUB) and close(back, hub, HUB) and close(work, field, FIELD)
end

local function same(a, b)
	return a and b and a.run == b.run and a.guide == b.guide and a.mode == b.mode and a.key == b.key
		and a.index == b.index and a.quest == b.quest and a.goal == b.goal and a.kind == b.kind and a.map == b.map
end

-- Unrelated quest chains can interleave. A real journey or branch is not a gap.
local function boundary(step, map)
	if step.when or step.optionalGroup then return true end
	for _, g in ipairs(step.goals or {}) do
		if g.escort or g.closedBy or P.C.LOCATION[g.t] or (g.map and g.map ~= map) then return true end
	end
end

-- Evaluate each chapter action once per quest/spot revision, not on each movement.
local function candidates(cache, map)
	local batch = cache.nearby
	if batch and batch.map == map and batch.rev == P.spotsRev then return batch end
	batch = { map = map, rev = P.spotsRev, rows = {}, list = {} }
	cache.nearby = batch
	if not map or E.GuideMatches(P.guide) ~= true or E.Eligibility(P.guide) ~= "met" then return batch end
	local steps, live, seen = P.guide.steps, cache.live, {}
	for i = live, cache.count do
		local step = steps[i]
		if step.chapterKey ~= steps[live].chapterKey then break end
		if not batch.stop and boundary(step, map) then batch.stop = i end
		local start, _, _, partial = trip(step, map)
		local row = (not step.connector or start or partial) and action(cache, i)
		if row and row.map == map and not seen[row.quest]
			and (row.kind ~= "accept" or (not batch.stop and (not step.connector or start))) then
			seen[row.quest] = true
			row.instance, row.wx, row.wy = Compat.MapToWorld(map, row.x, row.y)
			batch.rows[i] = row
			batch.list[#batch.list + 1] = row
		end
	end
	return batch
end

local function distance(row, instance, x, y)
	if instance and row.instance == instance then
		return math.sqrt((x - row.wx)^2 + (y - row.wy)^2)
	end
end

-- An adjacent delivery can unlock a local follow-up. Do not infer that
-- relationship between independent chains just because the pins are close.
local function consecutive(cache, map, batch, current, hub, back, field, away, previous)
	local live, steps = cache.live, P.guide.steps
	local returning = current.kind == "turnin"
	local limit = radius()
	local delivery
	for i = live + 1, cache.count do
		local step = steps[i]
		if batch.stop == i or step.chapterKey ~= steps[live].chapterKey then break end
		local start, finish, work = trip(step, map)
		if not start or start.quest == hub.quest then break end
		local follow = delivery and requiresTurnIn(start, delivery)
		local outbound = not work and fieldDelivery(i, map, finish, back, field)
		if not (close(start, hub, HUB) or follow) then break end
		if not outbound and not (close(work, field, FIELD) and close(back, finish, HUB)) then break end
		local done = ns.QuestState.IsCompleted(start.quest)
		if done == nil then break end
		delivery = outbound and done and start.quest or nil
		if not done then
			local row = batch.rows[i]
			if not row then break end
			local distance = P.distance(map, row.x, row.y)
			-- Allow a small margin on the chosen trip so moving near a boundary
			-- doesn't keep alternating the arrow between the field and the hub.
			local margin = same(row, previous) and MARGIN or 0
			if distance and distance <= math.min(limit, FIELD + margin) then
				local localStop = distance <= HUB + margin
					and ((outbound and row.kind == "turnin") or (follow and row.kind == "accept"))
				if current.kind == "complete" and row.kind == "accept" and not follow
					and distance <= HUB + margin and away <= HUB + margin and not close(current, hub, HUB) then
					return row
				elseif current.kind ~= "accept" and away > HUB - margin
					and (localStop or (returning and (row.kind == "complete" or (row.kind == "turnin" and outbound)))) then
					return row
				end
			end
			if outbound then break end
		end
	end
end

local function parallel(batch, current, hub, field, previous)
	local map, x, y = Compat.GetPlayerMapPosition()
	if not map or map ~= batch.map then return end
	local instance, wx, wy = Compat.MapToWorld(map, x, y)
	local route = distance(current, instance, wx, wy)
	if not route or (current.kind == "turnin" and route <= HUB) then return end
	local pickup, work, nearest, best
	local limit = radius()
	for _, row in ipairs(batch.list) do
		if batch.stop and row.index >= batch.stop then break end
		local d = distance(row, instance, wx, wy)
		if row ~= current and d and d <= limit then
			local margin = same(row, previous) and MARGIN or 0
			local start, finish, task = trip(P.guide.steps[row.index], map)
			if row.kind == "accept" and current.kind == "complete" and task and (start.npc or start.object)
				and d <= HUB + margin and close(start, hub, FIELD) and close(finish, hub, FIELD)
				and close(task, field, FIELD) and (not nearest or d - margin < nearest) then
				pickup, nearest = row, d - margin
			elseif row.kind == "complete" and start and d <= FIELD + margin
				and d + MARGIN - margin < route and (not best or d - margin < best) then
				work, best = row, d - margin
			end
		end
	end
	return pickup or work
end

local function group(cache, map)
	if cache.group and cache.group.map == map and cache.group.rev == P.spotsRev then return cache.group end
	local result = { map = map, rev = P.spotsRev }
	cache.group = result
	local previous = lastPick
	lastPick = nil
	local hub, back, field = trip(P.guide.steps[cache.live], map)
	if not field or not close(hub, back, HUB) then return result end
	local batch = candidates(cache, map)
	local current = batch.rows[cache.live]
	if not current or current.kind == "accept" then return result end
	local away = P.distance(map, back.x, back.y)
	if not away then return result end
	if not close(field, back, HUB) then
		result.pick = consecutive(cache, map, batch, current, hub, back, field, away, previous)
	end
	result.pick = result.pick or parallel(batch, current, hub, field, previous)
	lastPick = result.pick
	return result
end

local function selected(cache, map)
	if focus and map == focus.map then
		local row = candidates(cache, map).rows[focus.index]
		if same(row, focus) then return row end
	end
	focus = nil
	return group(cache, map).pick
end

function E.GetNearbyFocus()
	local cache = P.evaluate()
	if not cache or not cache.live or ns.Get("ui.nearby") == false then focus = nil return end
	local row = selected(cache, Compat.GetPlayerMapId())
	if row then return row.index, focus ~= nil end
end

function E.GetGroupedStep()
	local cache = P.evaluate()
	if not cache or not cache.live or ns.Get("ui.nearby") == false then return end
	local row = group(cache, Compat.GetPlayerMapId()).pick
	return row and row.index
end

function E.NearbyRevision() return P.gen end

-- Position can become available after login, without another quest event.
-- Reuse the nearby panel's movement check; do not poll the quest log.
function E.RefreshNearbyPosition()
	local cache = P.cache
	if not cache or not cache.live or not cache.group then return end
	local before = cache.group.pick
	cache.group = nil
	local after = group(cache, Compat.GetPlayerMapId()).pick
	if (before or after) and not same(before, after) then
		P.syncWaypoint()
	end
end

function E.GetWhileHereList()
	local out, cache = {}, P.evaluate()
	if not cache or not cache.live or ns.Get("ui.nearby") == false then return out end
	local map, x, y = Compat.GetPlayerMapPosition()
	if not map then return out end
	local instance, wx, wy = Compat.MapToWorld(map, x, y)
	if not instance then return out end
	local active = selected(cache, map)
	local limit = radius()
	for _, row in ipairs(candidates(cache, map).list) do
		if row.index ~= (active and active.index or cache.live) then
			local d = distance(row, instance, wx, wy)
			if d and d <= limit then
				local item = { distance = d }
				for k, v in pairs(row) do item[k] = v end
				out[#out + 1] = item
			end
		end
	end
	table.sort(out, function(a, b)
		if a.distance == b.distance then return a.index < b.index end
		return a.distance < b.distance
	end)
	return out
end

function E.FocusNearby(item)
	if item then
		local matched
		for _, row in ipairs(E.GetWhileHereList()) do
			if same(row, item) then matched = row break end
		end
		if not matched then return false end
		focus = matched
	else
		focus = nil
	end
	P.auditTrigger = focus and "nearby-focus" or "route-focus"
	P.syncWaypoint()
	return true
end

ns.On(ns.MSG.SETTING_CHANGED, function(path)
	if path == "ui.nearby" or path == "ui.nearbyRadius" then
		lastPick = nil
		if ns.Get("ui.nearby") == false then focus = nil end
		E.Refresh()
	end
end)
