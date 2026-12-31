-- Loremaster Leveling Guides Engine: play state. Current guide and run, mode, goal ticks,
-- manual skips, finish, reset, tabs (single tab) and the post-evaluation step
-- that sends STEP_CHANGED / STEP_STATE / WAYPOINT_CHANGED / GUIDE_FINISHED.
-- GUIDE_FINISHED is sent once per run (runId); the Engine never starts another
-- guide (PACK_CONTRACT 4.9.1: the Coordinator is the sole route-advance authority).
-- Per-character state lives only in ns.CharState() through P.store().

local _, ns = ...
local Api = ns.Api
local MSG = ns.MSG
local Engine = ns.Engine
local P = Engine.Own
local C = P.C

local function modeAllowed(def, mode)
	local modes = def.modes
	if type(modes) == "table" then
		for _, m in ipairs(modes) do
			if m == mode then return true end
		end
		return false
	end
	if type(def.mode) == "string" then return def.mode == mode end
	return true
end

function Engine.SetMode(mode)
	if not C.MODES[mode] then return false end
	if P.mode == mode then return true end
	P.mode = mode
	P.invalidate()
	Engine.Refresh()
	return true
end

function Engine.GetMode() return P.mode end

function Engine.GetGuide() return P.guide end

function Engine.GetGuideId() return P.guideId end

function Engine.GetRunId()
	if not P.guide then return nil end
	return P.store().run
end

local function wipe(gs)
	for _, field in ipairs({ "ticks", "manual", "latch", "seen", "when", "skipq" }) do gs[field] = {} end
	gs.finished = nil
end

local function forgetWaits(guideId)
	local prefix = guideId .. "|"
	for key in pairs(P.waits) do
		if key:sub(1, #prefix) == prefix then P.waits[key] = nil end
	end
end

local function playableGuide(id)
	local guides = P.guides()
	if type(id) ~= "string" or not guides or type(guides.Get) ~= "function" then return end
	local def = guides.Get(id)
	if type(def) ~= "table" or type(def.steps) ~= "table" then return end
	if ns.Catalog and ns.Catalog.PlayableGuide then return ns.Catalog.PlayableGuide(def) end
	return def
end

-- Only an explicit restart discards compatible per-step progress. A cached
-- finish may belong to an older guide or the former account-credit policy.
function Engine.SetGuide(id, opts)
	opts = type(opts) == "table" and opts or {}
	local def = playableGuide(id)
	if not def then return false, "unknown guide" end
	if not modeAllowed(def, P.mode) then return false, "guide is not for mode " .. P.mode end
	if Engine.GuideMatches(def) == false then return false, "guide does not match this character" end
	local store = P.store()
	local gs = P.gstate(id)
	if P.guideId == id and not gs.finished and not opts.restart then
		P.guide = def
		Engine.Refresh()
		return true
	end
	if opts.restart then
		wipe(gs)
		forgetWaits(id)
	end
	local previous = P.guideId
	store.run = store.run + 1
	store.guide = id
	P.guide, P.guideId = def, id
	P.waypointSig, P.stepSig, P.stateSig = nil, nil, nil
	if ns.PlaytestRecording and ns.PlaytestRecording() then P.auditTrigger, P.auditQuest = "guide-changed", nil end
	P.invalidate()
	P.send(MSG.GUIDE_CHANGED, id, previous)
	P.afterEvaluate()
	return true
end

-- Re-adopt the saved guide after a reload, subject to current route policy.
function Engine.Restore()
	if P.guide then return false end
	local store = P.store()
	local id = store.guide
	local def = playableGuide(id)
	if not def then return false end
	local canRestore = ns.Coordinator and ns.Coordinator.CanRestore
	if type(canRestore) == "function" then
		local ok, allowed, reason = pcall(canRestore, id)
		if not ok or allowed ~= true then return false, ok and reason or "cannot restore guide" end
	end
	if not modeAllowed(def, P.mode) or Engine.GuideMatches(def) == false then return false end
	P.guide, P.guideId = def, id
	P.invalidate()
	-- A previously emitted finish must not suppress a later personal finish.
	if store.emitted == store.run and not P.evaluate().finished then store.run = store.run + 1 end
	P.send(MSG.GUIDE_CHANGED, id, nil)
	P.afterEvaluate()
	return true
end

function Engine.SetGuideFinished(id, finished)
	if type(id) ~= "string" then return false end
	if finished ~= false and (id ~= P.guideId or not P.evaluate().finished) then return false end
	local gs = P.gstate(id)
	if finished == false then
		gs.finished = nil
		return true
	end
	gs.finished = true
	local store = P.store()
	if id == P.guideId and store.emitted ~= store.run then
		store.emitted = store.run
		P.send(MSG.GUIDE_FINISHED, id, store.run)
	end
	return true
end

local function signature(cache)
	-- A focused quest can gain credit without moving either the cursor or the arrow.
	local focus = Engine.GetNearbyFocus()
	local parts = { tostring(cache.live), tostring(focus) }
	local last = cache.live or cache.count
	for i = 1, focus or last do
		local rec = cache.recs[i]
		if rec and (i <= last or i == focus) then
			parts[#parts + 1] = (rec.skipped or "-") .. (rec.state or "")
			if i == cache.live or i == focus then
				if rec.shrine then parts[#parts + 1] = "shrine" end
				parts[#parts + 1] = P.travelPhase(P.guide.steps[i]) or "-"
				for _, g in ipairs(rec.goals) do
					parts[#parts + 1] = (g.done and "d" or "o") .. (g.unknown and "u" or "") .. (g.blocked and "b" or "") .. tostring(g.have) .. tostring(g.accountCredit) .. tostring(g.tracker)
					if g.pendingTurnIn or g.direction then
						parts[#parts + 1] = (g.objective or "-") .. ":" .. (g.direction or "")
					end
					for _, task in ipairs(g.tasks or {}) do
						parts[#parts + 1] = table.concat({ task.text or "", task.type or "", tostring(task.have),
							tostring(task.need), tostring(task.finished) }, ":")
					end
				end
			end
		end
	end
	return table.concat(parts, ",")
end

local function needsSample(cache)
	local rec, step = cache.live and cache.recs[cache.live], cache.live and P.guide.steps[cache.live]
	if not rec then return false end
	for gi, goal in ipairs(step.goals or {}) do
		local gs = rec.goals[gi]
		if gs and not gs.done and not gs.inapplicable and (gs.entrance or C.LOCATION[goal.t] or goal.area ~= nil) then return true end
	end
	return false
end

-- One wake-up per live wait goal, started once its earlier goals are done.
local function startWaits(cache)
	local rec, step = cache.live and cache.recs[cache.live], cache.live and P.guide.steps[cache.live]
	if not rec or not Api.Has("C_Timer.After") then return end
	local guideId = P.guideId
	for gi, goal in ipairs(step.goals or {}) do
		local gs = rec.goals[gi]
		if goal.t == "wait" and gs and not gs.done and type(goal.seconds) == "number" then
			local key = guideId .. "|" .. P.tickKey(rec.key, goal, gi)
			if not P.waits[key] then
				P.waits[key] = { done = false }
				ns.After(math.min(math.max(goal.seconds, 0), C.WAIT_MAX), function()
					local w = P.waits[key]
					if w then w.done = true end
					P.invalidate()
					Engine.Refresh()
				end)
			end
			return
		end
		if gs and not gs.done and not gs.inapplicable and not gs.optional and not gs.passive then return end
	end
end

local function sample(cache)
	if P.sampling or not Api.Has("C_Timer.After") or not needsSample(cache) then return end
	P.sampling = true
	P.sampleDepth = (P.sampleDepth or 0) + 1
	if P.sampleDepth > 4 then
		P.sampling = false
		return
	end
	ns.After(math.max(C.SAMPLE_SECONDS, C.SAMPLE_MIN), function()
		P.sampling = false
		if not P.guide then return end
		P.invalidate()
		P.afterEvaluate()
	end)
	P.sampleDepth = 0
end

-- Called after every re-evaluation: sends the messages the change calls for.
function P.afterEvaluate()
	local cache = P.evaluate()
	if not cache then return end
	local guideId = P.guideId
	local live = cache.live
	local liveKey = live and cache.recs[live].key or nil
	if liveKey ~= P.stepSig then
		P.stepSig = liveKey
		if liveKey then P.send(MSG.STEP_CHANGED, guideId, liveKey, live) end
	end
	local sig = signature(cache)
	if sig ~= P.stateSig then
		P.stateSig = sig
		P.send(MSG.STEP_STATE, guideId)
	end
	P.syncWaypoint()
	if P.cache ~= cache or P.guideId ~= guideId then return end
	if cache.finished then Engine.SetGuideFinished(guideId, true) else cache.ctx.gs.finished = nil end
	if P.guide and P.guideId == guideId and P.cache == cache then
		if live and cache.recs[live].skipped == "manual" then return end
		startWaits(cache)
		sample(cache)
	end
end

function Engine.Refresh()
	if not P.guide then return end
	P.invalidate()
	P.afterEvaluate()
end

-- A watch event can precede the final credit. Check once after the normal
-- refresh; the counter itself never authorizes a hand-in.
local function recheckProgress(run, quest)
	local cache = P.cache
	if not cache or not cache.live or Engine.GetRunId() ~= run then return end
	local index = Engine.GetNearbyFocus() or cache.live
	local rec = P.record(index)
	for gi, goal in ipairs(P.guide.steps[index].goals) do
		local gs = rec.goals[gi]
		if goal.quest == quest and gs and not gs.done and (gs.tasks or gs.pendingTurnIn or goal.oi)
			and ns.QuestState.ReadyForTurnIn(quest) == true then
			Engine.Refresh()
			return
		end
	end
end

function P.scheduleRefresh(trigger, quest)
	P.invalidate()
	if not P.guide then return end
	if ns.PlaytestRecording and ns.PlaytestRecording() then
		P.auditTrigger, P.auditQuest = trigger or "refresh", quest
		ns.Fire(MSG.PLAYTEST_DIAGNOSTIC, "refresh-request", { trigger = P.auditTrigger, questId = quest })
	end
	ns.Events.Coalesce(C.COALESCE_KEY, C.COALESCE_SECONDS, Engine.Refresh)
	if trigger == "progress" and quest then
		ns.Events.Coalesce(recheckProgress, 0.6, recheckProgress, Engine.GetRunId(), quest)
	end
end

-- ---- goals and skips ----------------------------------------------------------

local function goalAt(stepIndex, goalIndex)
	local step = P.guide and P.guide.steps[stepIndex]
	local goal = step and step.goals and step.goals[goalIndex]
	return step, goal
end

function Engine.GoalDone(stepIndex, goalIndex)
	local rec = P.record(stepIndex)
	local gs = rec and rec.goals[goalIndex]
	if not gs then return nil end
	return gs.done == true
end

-- The player's tick, kept by step key and goal key. Returns the tick's new state.
function Engine.ToggleGoal(stepIndex, goalIndex)
	local step, goal = goalAt(stepIndex, goalIndex)
	if not goal then return false end
	local state = P.record(stepIndex).goals[goalIndex]
	if not state or not state.manual then return false end
	local gs = P.gstate(P.guideId)
	local key = P.tickKey(P.stepKey(step, stepIndex), goal, goalIndex)
	if gs.ticks[key] then gs.ticks[key] = nil else gs.ticks[key] = true end
	Engine.Refresh()
	return gs.ticks[key] == true
end

function Engine.CanSkipStep(index)
	local rec = P.record(index)
	if not rec or not rec.required or rec.done or rec.skipped or rec.shrine or P.guide.starterOpening then return false end
	local step = P.guide.steps[index]
	return P.canSkipPickup(P.guideId, step, P.questPickup(step))
end

function Engine.CanSkipChapter()
	if not P.guide or not P.guide.chapterKey or P.guide.starterOpening then return false end
	local open = false
	for i = 1, #P.guide.steps do
		local rec = P.record(i)
		if rec.required and not rec.done and not rec.skipped then
			if not Engine.CanSkipStep(i) then return false end
			open = true
		end
	end
	return open
end

function Engine.SkipStep(index)
	if not Engine.CanSkipStep(index) then return false end
	local rec = P.record(index)
	P.gstate(P.guideId).manual[rec.key] = true
	Engine.Refresh()
	return true
end

function Engine.Unskip(index)
	local step = P.guide and P.guide.steps[index]
	if not step then return false end
	local gs = P.gstate(P.guideId)
	gs.manual[P.stepKey(step, index)] = nil
	for _, goal in ipairs(step.goals or {}) do
		if goal.quest then gs.skipq[goal.quest] = nil end
	end
	Engine.Refresh()
	return true
end

function Engine.SkippedSteps()
	local out = {}
	if not P.guide then return out end
	local manual = P.gstate(P.guideId).manual
	for i, step in ipairs(P.guide.steps) do
		if manual[P.stepKey(step, i)] and P.record(i).skipped == "manual" then out[#out + 1] = i end
	end
	return out
end

-- Skip (or restore) every step that carries a goal for the quest.
function Engine.SkipQuest(questId, on)
	if not P.guide or type(questId) ~= "number" then return false end
	local gs = P.gstate(P.guideId)
	local value = on ~= false
	if value and ns.Compat.IsCampaignQuest(questId) ~= false then return false end
	local keys = {}
	for i, step in ipairs(P.guide.steps) do
		for _, goal in ipairs(step.goals or {}) do
			if goal.quest == questId then
				if value and P.guide.chapterKey and not Engine.CanSkipStep(i) then return false end
				keys[#keys + 1] = P.stepKey(step, i)
				break
			end
		end
	end
	if P.guide.chapterKey and #keys == 0 then return false end
	for _, key in ipairs(keys) do gs.manual[key] = value or nil end
	gs.skipq[questId] = value or nil
	Engine.Refresh()
	return true
end

function Engine.IsQuestSkipped(questId)
	local cache = P.evaluate()
	if not cache then return false end
	local ctx = cache.ctx
	return (ctx.skips and ctx.skips[questId] ~= nil) or
		(ctx.gs.skipq[questId] == true and ns.QuestState.IsCompleted(questId) ~= true)
end

function Engine.IsDeferred()
	return P.guide ~= nil and P.evaluate().deferred == true
end

function Engine.CurrentSkips()
	local cache = P.evaluate()
	return cache and cache.ctx.skips
end

-- Prepare one chapter for a transactional recheck, without touching ticks,
-- latches or the active run. Restore its choices if the selection is refused.
function Engine.ReopenSkips(id)
	local gs = P.store().g[id]
	if not gs then return end
	local manual, quests = gs.manual, gs.skipq
	gs.manual, gs.skipq = {}, {}
	return function() gs.manual, gs.skipq = manual, quests end
end

-- Forget ticks, skips, latches and the finish of a guide (default the current
-- one). Resetting the current guide starts a new run. `true` resets them all.
function Engine.ResetProgress(id)
	local store = P.store()
	if id == true then
		for gid, gs in pairs(store.g) do
			wipe(gs)
			forgetWaits(gid)
		end
	else
		id = id or P.guideId
		if type(id) ~= "string" then return false end
		wipe(P.gstate(id))
		forgetWaits(id)
	end
	if P.guide and (id == true or id == P.guideId) then
		store.run = store.run + 1
		P.invalidate()
		P.afterEvaluate()
	end
	return true
end

function Engine.SetOptionalGroup(groupId, on)
	if not P.guide or type(groupId) ~= "string" then return false end
	P.gstate(P.guideId).optional[groupId] = on == true or nil
	Engine.Refresh()
	return true
end

function Engine.GetOptionalGroups()
	local out = {}
	if not P.guide then return out end
	for _, g in ipairs(P.guide.optionalGroups or {}) do
		out[#out + 1] = { id = g.id, title = g.title, enabled = P.groupEnabled(P.guideId, g.id) }
	end
	return out
end

-- ---- tabs (single tab) --------------------------------------------------------

function Engine.GetTabs()
	if not P.guide then return {} end
	return { { guideId = P.guideId, title = P.guide.title, active = true } }
end

function Engine.TabIds()
	return P.guide and { P.guideId } or {}
end

function Engine.ActiveTab() return P.guideId end

function Engine.OpenTab(id) return Engine.SetGuide(id) end

function Engine.SelectTab(id) return id ~= nil and id == P.guideId end

function Engine.CloseTab(id)
	if id == nil or id ~= P.guideId then return false end
	local previous = P.guideId
	P.guide, P.guideId = nil, nil
	P.store().guide = nil
	P.invalidate()
	P.stepSig, P.stateSig = nil, nil
	P.send(MSG.GUIDE_CHANGED, nil, previous)
	if P.waypointSig and P.waypointSig ~= "" then
		P.waypointSig = ""
		P.send(MSG.WAYPOINT_CHANGED, nil)
	end
	return true
end

-- ---- GAPS: members whose sections are deferred; nil-safe ------------------------

local function none() return nil end
local function no() return false end
local function empty() return {} end

Engine.GetWhileHere, Engine.GetAlong, Engine.AlongGoal, Engine.GetRouteChoice = none, none, none, none
Engine.NearestClassTrainer, Engine.PickArea = none, none
Engine.MissingRunes, Engine.TabNodeWants = empty, empty
Engine.AimWhileHere, Engine.AimGoal, Engine.EscortRunning, Engine.SetRuneStop, Engine.StartNext = no, no, no, no, no
