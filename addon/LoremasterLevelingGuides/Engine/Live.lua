-- Loremaster Leveling Guides Engine: live state. Three-valued `requires` / eligibility
-- evaluation (PACK_CONTRACT 4.3, 4.4), credit indicators (4.5), the
-- player's distance to a point, and the `when` predicates. Everything is
-- true | false | nil, nil = unknown; nothing here invents a value.
-- Client reads go through ns.Compat / ns.Warband / ns.QuestState (UNVERIFIED APIs).

local _, ns = ...
local Api, Compat, Warband = ns.Api, ns.Compat, ns.Warband
local Engine = ns.Engine
local P = Engine.Own
local QS = ns.QuestState

local MAX_DEPTH = 16

local function either(a, b)
	if a == true or b == true then return true end
	if a == false and b == false then return false end
	return nil
end

local function quest(expr)
	local id, state = expr.quest, expr.state or "completed"
	if state == "completed" then return QS.IsCompleted(id) end
	if state == "active" then return QS.IsOnQuest(id) end
	if state == "completedOrActive" then return either(QS.IsCompleted(id), QS.IsOnQuest(id)) end
	return nil
end

local function eval(expr, depth)
	if type(expr) ~= "table" or depth > MAX_DEPTH then return nil end
	if expr.all ~= nil then
		if type(expr.all) ~= "table" then return nil end
		local result = true
		for _, e in ipairs(expr.all) do
			local v = eval(e, depth + 1)
			if v == false then return false end
			if v == nil then result = nil end
		end
		return result
	end
	if expr.any ~= nil then
		if type(expr.any) ~= "table" or #expr.any == 0 then return nil end
		local result = false
		for _, e in ipairs(expr.any) do
			local v = eval(e, depth + 1)
			if v == true then return true end
			if v == nil then result = nil end
		end
		return result
	end
	if expr.quest ~= nil then return quest(expr) end
	if expr.reputation ~= nil then return Compat.MeetsReputation(expr.reputation, expr.minimum, expr.below) end
	if expr.level ~= nil then
		local level = QS.Level()
		if level == nil or type(expr.level) ~= "number" then return nil end
		return level >= expr.level
	end
	if expr.achievement ~= nil then
		-- A genuine access requirement, never evidence that the quest was done.
		if not Warband then return nil end
		return P.tri((Warband.AchievementCompleted(expr.achievement)))
	end
	return nil -- unmapped, or a shape this build does not know
end

-- nil expression: true (nothing required).
function Engine.EvalRequires(expr)
	if expr == nil then return true end
	return eval(expr, 1)
end

-- Only a single, ordinary quest can be set aside. A chapter can also carry
-- required travel, introduction steps or several different obligations.
function P.questPickup(step)
	local a = step.goals[1]
	if step.connector or not step.key or not a or a.t ~= "accept" or not a.quest or a.optional then return end
	local finish
	for _, goal in ipairs(step.goals) do
		if not goal.optional and goal.t ~= "note" and goal.t ~= "achieve" then
			if goal.quest ~= a.quest then return end
			if goal.t == "turnin" then finish = true end
		end
	end
	if finish then return a end
end

function P.canSkipPickup(id, step, goal)
	return goal ~= nil and Engine.Matches(step.only) == true and Engine.Matches(goal.only) == true
		and (not step.optionalGroup or P.groupEnabled(id, step.optionalGroup))
		and (not step.when or P.whenHolds(step.when) == true)
		and Compat.IsCampaignQuest(goal.quest) == false and QS.IsCompleted(goal.quest) == false
end

-- This is a reason to defer a pickup, not an eligibility result. A skipped
-- leaf has to be personally unmet. Every alternative must depend on a skip.
local function dependsOnSkip(req, skipped, depth)
	if type(req) ~= "table" or depth > MAX_DEPTH then return false end
	if req.quest then return skipped[req.quest] and quest(req) == false end
	local children = req.all or req.any
	if type(children) ~= "table" or #children == 0 then return false end
	for _, child in ipairs(children) do
		local blocked = dependsOnSkip(child, skipped, depth + 1)
		if req.all and blocked then return true end
		if req.any and not blocked then return false end
	end
	return req.any ~= nil
end

-- Index only the selected itinerary, lazily on its first skip. Cache the
-- authored edges, never their answers. Multiple registrations are alternatives.
local function indexSkips(scope, guides)
	local after, starts = {}, {}
	local function link(q, req, depth)
		if type(req) ~= "table" or depth > MAX_DEPTH then return end
		if req.quest then
			after[req.quest] = after[req.quest] or {}
			after[req.quest][q] = true
		else
			local children = req.all or req.any
			if type(children) ~= "table" then return end
			for _, child in ipairs(children) do link(q, child, depth + 1) end
		end
	end
	for _, id in ipairs(scope.ids) do
		local def = guides.Get(id)
		if def and def.chapterKey then
			for _, step in ipairs(def.steps) do
				local a = P.questPickup(step)
				if a then
					local q = a.quest
					starts[q] = starts[q] or {}
					table.insert(starts[q], { id = id, step = step, goal = a })
					link(q, a.requires, 1)
				end
			end
		end
	end
	scope.after, scope.starts = after, starts
end

local function dependent(rows, skipped)
	for _, row in ipairs(rows) do
		if not dependsOnSkip(row.goal.requires, skipped, 1) or not P.canSkipPickup(row.id, row.step, row.goal) then
			return false
		end
	end
	local q = rows[1].goal.quest
	return QS.IsOnQuest(q) == false and QS.ReadyForTurnIn(q) == false
end

-- Manual step keys and chapter choices are the only roots. Each quest enters
-- the queue at most once, including on out-of-order or cyclic dependencies.
function Engine.SkipPlan(scope)
	local saved, guides = P.store().g, P.guides()
	if not scope or not guides or not guides.Get then return end
	local skipped, queue = {}, {}
	for _, id in ipairs(scope.ids) do
		local gs = saved[id]
		local chapter = scope.skipped and scope.skipped[id]
		if chapter or gs and gs.manual and next(gs.manual) then
			local def = guides.Get(id)
			if def and def.chapterKey then
				for _, step in ipairs(def.steps) do
					if chapter or gs.manual[step.key] then
						local goal = P.questPickup(step)
						if P.canSkipPickup(id, step, goal) and not skipped[goal.quest] then
							skipped.first = skipped.first or id
							skipped[goal.quest] = "manual"
							queue[#queue + 1] = goal.quest
						end
					end
				end
			end
		end
	end
	if not skipped.first then return end
	if not scope.after then indexSkips(scope, guides) end
	local i = 1
	while i <= #queue do
		for q in pairs(scope.after[queue[i]] or {}) do
			if not skipped[q] and dependent(scope.starts[q], skipped) then
				skipped[q], queue[#queue + 1] = "dependency", q
			end
		end
		i = i + 1
	end
	return skipped
end

function Engine.StepSkip(skips, def, step)
	if not skips or not def.chapterKey then return end
	local goal = P.questPickup(step)
	return goal and skips[goal.quest]
end

local reputationNames = {
	[922] = "Tranquillien", [932] = "The Aldor", [941] = "The Mag'har",
	[970] = "Sporeggar", [978] = "Kurenai", [1015] = "Netherwing", [1119] = "The Sons of Hodir",
}
local ranks = { [0] = "Neutral", [3000] = "Friendly", [9000] = "Honored", [42000] = "Exalted" }
function Engine.ReputationLabel(expr)
	local name = reputationNames[expr.reputation]
	local rank = ranks[expr.minimum or expr.below]
	if name and rank then return (expr.below and "below " or "") .. rank .. " with " .. name end
	if expr.below then return ("below %d reputation with faction %d"):format(expr.below, expr.reputation) end
	return ("%d reputation with faction %d"):format(expr.minimum, expr.reputation)
end

-- Eligibility of the current character for a guide (4.3): met | unmet |
-- unknown, plus one line per unmet or unknown part. Never hides a guide.
function Engine.Eligibility(guide)
	local e = type(guide) == "table" and guide.eligibility
	if type(e) ~= "table" then return "met", {} end
	local reasons, state = {}, "met"
	local function note(result, text)
		if result == false then
			state = "unmet"
			reasons[#reasons + 1] = text
		elseif result == nil then
			if state == "met" then state = "unknown" end
			reasons[#reasons + 1] = text
		end
	end
	if type(e.level) == "table" then
		local level = QS.Level()
		if e.level.min then
			if level == nil then note(nil, "level " .. e.level.min)
			elseif level < e.level.min then note(false, "level " .. e.level.min) end
		end
		if e.level.max then
			if level == nil then note(nil, "level at most " .. e.level.max)
			elseif level > e.level.max then note(false, "level at most " .. e.level.max) end
		end
	end
	if e.requires ~= nil then note(Engine.EvalRequires(e.requires), "prerequisite") end
	if type(e.chromie) == "table" then
		local want = e.chromie.optionId
		local result
		if want ~= nil then
			local ok, id = Api.Call("UnitChromieTimeID", "player")
			if ok and type(id) == "number" and not Api.IsSecret(id) then result = id == want end
		end
		note(result, "chromie time")
	end
	if e.note ~= nil and state == "met" then note(nil, tostring(e.note)) end
	return state, reasons
end

-- Display only. Even a complete set of references cannot resolve a step.
function Engine.StepCredit(step, scope)
	if not Warband or type(step) ~= "table" or type(step.credits) ~= "table" or #step.credits == 0 then return false end
	if scope == nil then scope = "character" end
	local result = true
	for _, ref in ipairs(step.credits) do
		local v = Warband.Credited(ref, scope)
		if v == false then return false end
		if v ~= true then result = nil end
	end
	return result
end

-- Yards from the player to (map, x, y percent), both through the map-to-world
-- conversion so one position source is used. nil = unknown.
function P.distance(map, x, y)
	if type(map) ~= "number" or type(x) ~= "number" or type(y) ~= "number" then return nil end
	local pm, px, py = Compat.GetPlayerMapPosition()
	if pm == nil then return nil end
	local gi, gx, gy = Compat.MapToWorld(map, x, y)
	local pi, wx, wy = Compat.MapToWorld(pm, px, py)
	if gi == nil or pi == nil or gi ~= pi then return nil end
	if type(gx) ~= "number" or type(wx) ~= "number" then return nil end
	local dx, dy = gx - wx, gy - wy
	return math.sqrt(dx * dx + dy * dy)
end

local function compare(op, a, b)
	if op == "<" then return a < b end
	if op == "<=" then return a <= b end
	if op == ">" then return a > b end
	if op == ">=" then return a >= b end
	return nil
end

local function anyOf(list, fn)
	local result = false
	for _, id in ipairs(type(list) == "table" and list or {}) do
		local v = fn(id)
		if v == true then return true end
		if v == nil then result = nil end
	end
	return result
end

local function allOf(list, fn)
	local result = true
	for _, id in ipairs(type(list) == "table" and list or {}) do
		local v = fn(id)
		if v == false then return false end
		if v == nil then result = nil end
	end
	return result
end

local function predicate(p)
	if type(p) ~= "table" then return nil end
	local result
	if p.k == "level" then
		local level = QS.Level()
		if level == nil or type(p.n) ~= "number" then return nil end
		result = compare(p.op, level, p.n)
	elseif p.k == "onquest" then
		result = anyOf(p.q, QS.IsOnQuest)
	elseif p.k == "complete" then
		result = anyOf(p.q, function(q) return either(QS.IsComplete(q), QS.ReadyForTurnIn(q)) end)
	elseif p.k == "turnedin" then
		result = allOf(p.q, QS.IsCompleted)
	end
	if result == nil then return nil end
	if p.neg then return not result end
	return result
end

-- Step `when` list: true | false | nil (all must hold; unknown never fails it).
function P.whenHolds(list)
	if type(list) ~= "table" or #list == 0 then return true end
	local result = true
	for _, p in ipairs(list) do
		local v = predicate(p)
		if v == false then return false end
		if v == nil then result = nil end
	end
	return result
end

-- Older Acherus connectors list Thorval's side quest before Thalanor.
-- Guide it only if accepted, and never send a player back from Scarlet Harvest.
local THORVAL = {
	{ k = "onquest", q = { 12849 } },
	{ k = "turnedin", q = { 12670 }, neg = true },
	{ k = "onquest", q = { 12670 }, neg = true },
}

-- An introduction is guidance only for an already accepted quest. Unknown
-- log state must never create a pickup or a new completion obligation.
function Engine.ApproachEnabled(step)
	if not step.connector then return true end
	local pickup = step.goals[1]
	-- Coach accepts either Fourth and Goal. Don't ask for the vehicle
	-- version again, or pretend it was turned in, after the other reward.
	if pickup and pickup.quest == 24503 and pickup.map == 194 and QS.IsOnQuest(24503) == false
		and QS.IsCompleted(28414) == true and QS.IsOnQuest(28414) == false then return false end
	local guards = step.when
	if not guards and pickup and pickup.quest == 12849 and pickup.map == 124 then guards = THORVAL end
	if not guards or #guards ~= 3 then return true end
	local first, done, active = guards[1], guards[2], guards[3]
	if pickup.t ~= "accept" or first.k ~= "onquest" or first.neg or #first.q ~= 1 or first.q[1] ~= pickup.quest
		or done.k ~= "turnedin" or not done.neg or #done.q ~= 1 or active.k ~= "onquest"
		or not active.neg or #active.q ~= 1 or active.q[1] ~= done.q[1] then return true end
	return Engine.Matches(step.only) == true and P.whenHolds(guards) == true
end
