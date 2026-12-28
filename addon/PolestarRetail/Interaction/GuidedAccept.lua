local _, ns = ...
local Api, Read, E = ns.Api, ns.Compat.Read, ns.Engine
local acceptSetting, turnInSetting, overrideSetting = "quest.autoAccept", "quest.autoTurnIn", "quest.manualOverride"
ns.RegisterDefaults("quest", { autoAccept = true, autoTurnIn = true, manualOverride = "Shift" })
local modifiers = { Shift = "IsShiftKeyDown", Alt = "IsAltKeyDown", Ctrl = "IsControlKeyDown" }

local visit, serial, visitNumber
-- Server confirmations can arrive after the dialog closes and its visit is dropped.
local awaiting, handIn = { offer = {}, reward = {} }, nil
local HAND_IN_WINDOW, RETRY_LIMIT = 5, 6
local function fromGossip()
	return visit and visit.menu == "Gossip"
end

local function flag(name, ...)
	local ok, value = Api.Call(name, ...)
	if ok then return Read.boolean(value) end
end

local function overrideState()
	local key = ns.Get(overrideSetting)
	if key == "None" then return false end
	local api = modifiers[key]
	if api then return flag(api) end
	ns.Debug("Unrecognized quest manual override setting; leaving the dialog manual.")
end

local function count(name)
	local ok, value = Api.Call(name)
	if ok then return Read.integer(value, 0) end
end

local function unitSource(unit)
	local ok, value = Api.Call("UnitGUID", unit)
	if not ok or Api.IsSecret(value) then return nil, nil, "unknown" end
	if value == nil then return end
	local guid = Read.string(value)
	local kind, id
	if guid then kind, id = guid:match("^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)%-[%x]+$") end
	id = Read.integer(tonumber(id), 1)
	if id and kind == "GameObject" then return guid, id, "object" end
	if id and kind == "Creature" then return guid, id, "npc" end
	return nil, nil, "unknown"
end

local function npc(kind)
	local enums = rawget(_G, "Enum")
	local types = enums and enums.PlayerInteractionType
	local interaction = types and types[kind]
	if not interaction or flag("C_PlayerInteractionManager.IsInteractingWithNpcOfType", interaction) ~= true then return end
	local guid, id, source = unitSource("npc")
	if source == "npc" then return guid, id, source end
end

local function dialogSource(allowGossip)
	-- Blizzard uses questnpc for the dialog's giver, not the player's target.
	local guid, id, source = unitSource("questnpc")
	if source == "object" then return guid, id, source end
	if source == "unknown" then return end
	local live, liveId, liveSource = npc("QuestGiver")
	if not live and allowGossip then
		local candidate, candidateId, candidateSource = npc("Gossip")
		-- Outside a tracked selection, require questnpc itself to corroborate the gossip NPC.
		local pending = visit.selected or visit.accepting or (visit.turnIn and visit.turnIn.id)
		if candidate == visit.guid and (guid or (pending and count("GetQuestID") == pending)) then
			live, liveId, liveSource = candidate, candidateId, candidateSource
		end
	end
	if not guid or guid == live then return live, liveId, liveSource end
end

local function canAccept()
	local ok, _, total = Api.Call("C_QuestLog.GetNumQuestLogEntries")
	local found, capacity = Api.Call("C_QuestLog.GetMaxNumQuestsCanAccept")
	total, capacity = ok and Read.integer(total, 0), found and Read.integer(capacity, 1)
	return ns.Get(acceptSetting) == true and total and capacity and total < capacity and Api.Has("AcceptQuest")
end

local function guideContext()
	local guide = E.GetGuide()
	if guide then return guide, E.GetRunId() end
	local co = ns.Coordinator
	if co and co.RidePickup and co.RidePickup() then
		local approach = E.GetStarter()
		if approach and approach.pickup then return approach, approach end
	end
end

local function interactionContext(kind, expected)
	local guid, id, source
	if kind == "QuestGiver" then guid, id, source = dialogSource(fromGossip())
	else guid, id, source = npc(kind) end
	local guide, run = guideContext()
	local mode = E.GetMode()
	if not guid then return nil, "source-unavailable" end
	if not guide or not run then return nil, "no-active-guide" end
	if expected and (visit ~= expected or expected.guid ~= guid) then return nil, "visit-changed" end
	if not visit or visit.guid ~= guid then
		visitNumber = (visitNumber or 0) + 1
		visit = {
			guid = guid, id = id, source = source, guide = guide, run = run, mode = mode,
			number = visitNumber,
			handedIn = {}, pickedUp = {}, selectedHandIns = {},
		}
	end
	if not visit.manual then
		if visit.guide ~= guide or visit.run ~= run or visit.mode ~= mode then
			visit.manual = "guide-changed"
		elseif not ns.UI or not ns.UI.IsGuideVisible or not ns.UI.IsGuideVisible() then
			visit.manual = "guide-hidden"
		else
			local held = overrideState()
			if held ~= false then
				visit.manual = held and "modifier-held" or "modifier-unreadable"
			end
		end
	end
	if visit.manual then return nil, visit.manual end
	return visit
end

local function acceptContext(kind, expected)
	local v, reason = interactionContext(kind, expected)
	if not v then return nil, reason end
	if v.turnIn then return end
	if not canAccept() then v.skipAccept = true end
	if not v.skipAccept then return v end
end

local function defer(work)
	local token = {}
	serial = token
	Api.Call("C_Timer.After", 0, ns.Safe(function() if serial == token then work() end end))
end

local function gossipRows(active)
	local ok, rows = Api.Call(active and "C_GossipInfo.GetActiveQuests" or "C_GossipInfo.GetAvailableQuests")
	if not ok or Api.IsSecret(rows) or type(rows) ~= "table" then return end
	local ids = {}
	for _, row in ipairs(rows) do
		if Api.IsSecret(row) or type(row) ~= "table" then return end
		local id = Read.integer(rawget(row, "questID"), 1)
		local state = rawget(row, active and "isComplete" or "repeatable")
		if not id or Api.IsSecret(state) then return end
		if (active and state == true) or (not active and (state == nil or state == false)) then ids[id] = id end
	end
	return ids
end

local function greetingRows(active)
	local total = count(active and "GetNumActiveQuests" or "GetNumAvailableQuests")
	if not total then return end
	local ids = {}
	for i = 1, total do
		local ok, state, id
		if active then
			local _
			ok, _, state = Api.Call("GetActiveTitle", i)
			local found, value = Api.Call("GetActiveQuestID", i)
			if not found then return end
			id = value
		else
			local _, frequency, legendary
			ok, _, frequency, state, legendary, id = Api.Call("GetAvailableQuestInfo", i)
		end
		id = Read.integer(id, 1)
		if not ok or not id or Api.IsSecret(state) then return end
		if (active and state == true) or (not active and state == false) then ids[id] = i end
	end
	return ids
end

local function trace(phase, id, result, choices, reason, menuVisit)
	if not id then return end
	local giver, source
	if menuVisit then
		giver, source = menuVisit.id, menuVisit.source
	elseif count("GetQuestID") == id then
		local _
		_, giver, source = dialogSource(fromGossip())
	end
	ns.Fire(ns.MSG.QUEST_DIALOG, phase, id, source or "unknown", giver, result, choices, reason)
end

local function audit(v, action, id, reason, related)
	if not ns.PlaytestRecording or not ns.PlaytestRecording() then return end
	local guide, index = E.GetGuide(), E.GetLiveStep()
	local step = guide and index and guide.steps[index]
	ns.Fire(ns.MSG.PLAYTEST_DIAGNOSTIC, "interaction", {
		action = action, questId = id, reason = reason, relatedQuest = related, visit = v.number,
		giverId = v.id, phase = v.source, guide = E.GetGuideId(),
		chapter = guide and guide.chapterKey, step = step and step.key, stepIndex = index,
	})
end

-- The client can close the first panel and open a new visit at the same giver.
-- Carry only the hand-in context across that gap, never the old visit's actions.
local function rememberHandIn(v, id)
	local current = { visit = v, id = id }
	handIn = current
	ns.After(HAND_IN_WINDOW, function()
		if handIn == current then
			handIn = nil
			if visit then visit.retry = nil end
		end
	end)
end

local function recentHandIn(v)
	local prior = handIn and handIn.visit
	if prior and not prior.manual and prior.guid == v.guid and prior.guide == v.guide
		and prior.run == v.run and prior.mode == v.mode then return handIn.id end
end

-- Credit can arrive before the prerequisite flag, quest-log removal and guide advance.
-- Recheck this exact open dialog on later quest-state updates; never act by quest ID alone.
local function awaitQuestState(v, action, id, stillOpen, work)
	local related = recentHandIn(v)
	if not related then return end
	local key = action .. ":" .. tostring(id)
	local tries = v.retryKey == key and v.retryTries or 0
	if tries >= RETRY_LIMIT then audit(v, action, id, "retry-exhausted", related) return end
	if tries == 0 then audit(v, action, id, "waiting-for-quest-state", related) end
	v.retryKey, v.retryTries, v.retryAction = key, tries + 1, action
	v.retry = function()
		if recentHandIn(v) ~= related or not stillOpen() then return end
		audit(v, action, id, "rechecking", related)
		work()
	end
end

local function act(v, call, phase, id, ...)
	local list = (phase == "offer-list" or phase == "turnin-list") and v or nil
	trace(phase, id, "attempted", phase == "reward" and (...) or nil, nil, list)
	audit(v, phase, id, "attempted")
	local pending = awaiting[phase]
	if pending then
		pending[id] = v
		ns.After(10, function() if pending[id] == v then pending[id] = nil end end)
		if phase == "reward" then rememberHandIn(v, id) end
	end
	local ok = Api.Call(call, ...)
	if ok and ns.PlaytestRecording and ns.PlaytestRecording() and pending then
		ns.After(3, function()
			if not (v.pickedUp[id] or v.handedIn[id]) then audit(v, phase, id, "confirmation-not-observed") end
		end)
	end
	if not ok then
		if pending and pending[id] == v then pending[id] = nil end
		audit(v, phase, id, "api-failed")
		v.manual = "api-failed"
		trace(phase, id, "api-failed", nil, nil, list)
		ns.Debug("Guided quest interaction left the dialog manual:", call)
	end
end

local function canTurnIn(v)
	return not v.skipTurnIn and ns.Get(turnInSetting) == true
end

local function detailSafe(id)
	for _, name in ipairs({ "QuestFlagsPVP", "QuestGetAutoAccept", "QuestIsFromAdventureMap", "QuestIsFromAreaTrigger" }) do
		if flag(name) ~= false then return false end
	end
	if flag("C_QuestLog.IsRepeatableQuest", id) ~= false then return false end
	return count("GetQuestMoneyToGet") == 0
end

local function shownQuest()
	local ok, quest = Api.Call("GetQuestID")
	if ok then return Read.integer(quest, 1) end
end

local function panelVisible(name)
	local frame = rawget(_G, name)
	if not frame then return false end
	local ok, visible = pcall(function() return frame:IsVisible() end)
	return ok and Read.boolean(visible) == true
end

local function menu(kind, expected)
	local v = interactionContext(kind, expected)
	if not v then return end
	v.retry = nil
	if not expected then v.menu, v.retryKey = kind, nil end
	if v.menu ~= kind or v.accepting or (v.turnIn and v.turnIn.claimed) or (v.selected and not v.turnIn) then return end
	local isGossip = kind == "Gossip"
	local rows = isGossip and gossipRows or greetingRows
	local prefix = isGossip and "C_GossipInfo." or ""
	local panel = isGossip and "GossipFrame" or "QuestFrameGreetingPanel"
	defer(function()
		if interactionContext(kind, v) ~= v or v.menu ~= kind or v.accepting or (v.turnIn and v.turnIn.claimed)
			or not panelVisible(panel) then return end
		if not expected and v.turnIn then
			v.selectedHandIns[v.turnIn.id] = true
			v.turnIn, v.follow = nil, nil
			if v.selectingTurnIn then v.selected, v.selectingTurnIn = nil, nil end
		end
		if v.turnIn or v.selected then return end
		local listed = false
		if canTurnIn(v) and Api.Has(prefix .. "SelectActiveQuest") then
			local ids = rows(true)
			listed = ids ~= nil and next(ids) ~= nil
			for _, id in ipairs(listed and E.GetTurnInCandidates(v.id, v.source) or {}) do
				if ids[id] and not (v.handedIn[id] or v.selectedHandIns[id]) then
					v.selected, v.selectingTurnIn = id, true
					v.selectedHandIns[id] = true
					act(v, prefix .. "SelectActiveQuest", "turnin-list", id, ids[id])
					return
				end
			end
		end
		if acceptContext(kind, v) == v and Api.Has(prefix .. "SelectAvailableQuest") then
			local ids = rows(false)
			listed = listed or (ids ~= nil and next(ids) ~= nil)
			for _, id in ipairs(ids and E.GetAcceptCandidates(v.id, v.source) or {}) do
				if ids[id] and not v.pickedUp[id] then
					v.selected = id
					act(v, prefix .. "SelectAvailableQuest", "offer-list", id, ids[id])
					return
				end
			end
		end
		if listed then
			awaitQuestState(v, "menu", nil, function() return v.menu == kind and panelVisible(panel) end,
				function() menu(kind, v) end)
		end
	end)
end

local function detail(_, startItem, expected)
	local id = shownQuest()
	if Api.IsSecret(startItem) or (startItem ~= nil and startItem ~= 0) then
		serial = nil
		if visit then visit.manual = "dialog-unsafe" end
		trace("offer", id, "unsafe")
		return
	end
	if not expected then trace("offer", id, "opened") end
	local v, reason = interactionContext("QuestGiver", expected)
	if not v then trace("offer", id, "manual-context", nil, reason) return end
	v.retry = nil
	if not expected then v.retryKey = nil end
	if v.accepting or v.turnIn then
		local pendingId = v.accepting or v.turnIn.id
		if id and id ~= pendingId then
			v.follow = function()
				if shownQuest() == id then detail(nil, startItem, v) end
			end
		end
		return
	end
	local function checkOffer()
		if v.changingGuide then return end
		v.pendingOffer = nil
		local live, guard = acceptContext("QuestGiver", v)
		if not live or v.accepting or not panelVisible("QuestFrameDetailPanel") or not id or shownQuest() ~= id then
			trace("offer", id, "manual-context", nil, guard)
			return
		end
		if v.pickedUp[id] or v.selectingTurnIn or (v.selected and v.selected ~= id) or not detailSafe(id) then
			v.manual = "dialog-unsafe"
			trace("offer", id, "unsafe")
			return
		end
		local candidates, current, scope = E.GetAcceptCandidates(v.id, v.source)
		for i, candidate in ipairs(candidates) do
			if candidate == id then
				if current and i > current then audit(v, "offer", id, scope, recentHandIn(v)) end
				v.selected, v.accepting = nil, id
				act(v, "AcceptQuest", "offer", id)
				return
			end
		end
		awaitQuestState(v, "offer", id,
			function() return shownQuest() == id and panelVisible("QuestFrameDetailPanel") end,
			function() detail(nil, startItem, v) end)
		audit(v, "offer", id, "guide-mismatch", recentHandIn(v))
		trace("offer", id, "guide-mismatch")
	end
	defer(checkOffer)
	v.pendingOffer = { token = serial, check = checkOffer }
end

local function turnInContext(expected)
	local v, reason = interactionContext("QuestGiver", expected)
	if not v then return nil, reason end
	if (v.selected and not v.selectingTurnIn) or v.accepting then return nil, "accept-in-flight" end
	if not canTurnIn(v) then return nil, "turn-in-disabled" end
	return v
end

local function turnIn(reward, expected)
	local phase = reward and "reward" or "progress"
	local panel = reward and "QuestFrameRewardPanel" or "QuestFrameProgressPanel"
	local v, reason = turnInContext(expected)
	local id = shownQuest()
	if not expected then trace(phase, id, "opened") end
	if not v and reason == "accept-in-flight" and visit and visit.accepting and id then
		local pending = visit
		pending.follow = function()
			if shownQuest() == id then turnIn(reward, pending) end
		end
		return
	end
	if not v or not id then trace(phase, id, "manual-context", nil, reason) return end
	v.retry = nil
	if not expected then v.retryKey = nil end
	if v.handedIn[id] or (v.selected and v.selected ~= id) then return end
	local attempt = v.turnIn
	if attempt and attempt.id ~= id then
		v.follow = function()
			if shownQuest() == id then turnIn(reward, v) end
		end
		return
	end
	if attempt and (attempt.finished or (not reward and (attempt.continued or attempt.rewardSeen))) then return end
	if not attempt then
		attempt = { id = id }
		v.turnIn = attempt
	end
	if reward then attempt.rewardSeen = true end
	defer(function()
		local live, guard = turnInContext(v)
		if not live then trace(phase, id, "manual-context", nil, guard) return end
		if v.turnIn ~= attempt or shownQuest() ~= id then
			trace(phase, id, "manual-context", nil, "dialog-changed")
			return
		end
		if not panelVisible(panel) then trace(phase, id, "manual-context", nil, "panel-hidden") return end
		if not E.CanAutoTurnIn(id, v.id, v.source) then
			-- Personal quest state can still be settling after another hand-in.
			awaitQuestState(v, phase, id,
				function() return shownQuest() == id and panelVisible(panel) end,
				function() turnIn(reward, v) end)
			trace(phase, id, "guide-mismatch")
			return
		end
		v.selected, v.selectingTurnIn = nil, nil
		if flag("QuestFlagsPVP") ~= false or flag("QuestIsFromAdventureMap") ~= false
			or flag("QuestIsFromAreaTrigger") ~= false or count("GetQuestMoneyToGet") ~= 0 then
			attempt.finished = true
			trace(phase, id, "unsafe")
			return
		end
		if reward then
			attempt.finished = true
			-- Only the reward panel is authoritative about choice rewards.
			local choices = count("GetNumQuestChoices")
			if choices == 0 or choices == 1 then
				attempt.claimed = true
				act(v, "GetQuestReward", phase, id, choices)
			else trace(phase, id, choices and "reward-choice" or "unsafe", choices) end
		elseif count("GetNumQuestCurrencies") == 0 and flag("IsQuestCompletable") == true
			and Api.Has("GetQuestReward") then
			attempt.continued = true
			act(v, "CompleteQuest", phase, id)
		else
			attempt.finished = true
			trace(phase, id, "unsafe")
		end
	end)
end

local function reset() visit, serial = nil, nil end
local function closed()
	local v = visit
	if not v then return end
	-- The client can emit a close while switching between gossip and detail.
	-- Drop the visit only if neither interaction survived that transition.
	Api.Call("C_Timer.After", 0, ns.Safe(function()
		local dialog = v.source == "object" and dialogSource() == v.guid
			and (panelVisible("QuestFrameDetailPanel") or panelVisible("QuestFrameProgressPanel")
				or panelVisible("QuestFrameRewardPanel") or panelVisible("QuestFrameGreetingPanel"))
		if visit == v and not dialog and npc("Gossip") ~= v.guid and npc("QuestGiver") ~= v.guid then reset() end
	end))
end

ns.RegisterEvent("GOSSIP_SHOW", function() menu("Gossip") end)
ns.RegisterEvent("GOSSIP_CLOSED", closed)
ns.RegisterEvent("QUEST_GREETING", function() menu("QuestGiver") end)
ns.RegisterEvent("QUEST_DETAIL", detail)
ns.RegisterEvent("QUEST_FINISHED", closed)
ns.RegisterEvent("QUEST_PROGRESS", function() turnIn(false) end)
ns.RegisterEvent("QUEST_COMPLETE", function() turnIn(true) end)
ns.RegisterEvent("PLAYER_ENTERING_WORLD", function()
	reset()
	handIn, awaiting = nil, { offer = {}, reward = {} }
end)
ns.RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(_, kind)
	local enums = rawget(_G, "Enum")
	local types = enums and enums.PlayerInteractionType
	if not types or Api.IsSecret(kind) then return end
	if kind == types.QuestGiver or kind == types.Gossip then closed() end
end)
local function continueVisit(v)
	local follow = v.follow
	v.follow = nil
	if follow or v.menu then audit(v, "follow-up", nil, "reconsidered", recentHandIn(v)) end
	if follow then follow()
	elseif v.menu then menu(v.menu, v) end
end

ns.RegisterEvent("QUEST_ACCEPTED", function(_, quest)
	local id = Read.integer(quest, 1)
	if not id then return end
	local v = awaiting.offer[id]
	if v then awaiting.offer[id] = nil
	else
		v = visit
		if not v or v.accepting ~= id then return end
	end
	v.pickedUp[id] = true
	if v.accepting == id then v.accepting = nil end
	audit(v, "offer", id, "confirmed")
	if visit == v then continueVisit(v) end
end)
ns.RegisterEvent("QUEST_TURNED_IN", function(_, quest)
	local id = Read.integer(quest, 1)
	if not id then return end
	-- A manually chosen reward has no pending claim, but still finishes the open attempt.
	local v = awaiting.reward[id]
	if v then awaiting.reward[id] = nil
	else
		v = visit
		if not v or not v.turnIn or v.turnIn.id ~= id then return end
	end
	v.handedIn[id] = true
	rememberHandIn(v, id)
	if v.turnIn and v.turnIn.id == id then v.turnIn = nil end
	audit(v, "reward", id, "confirmed")
	if v.selectingTurnIn and v.selected == id then v.selected, v.selectingTurnIn = nil, nil end
	if visit == v then continueVisit(v) end
end)
local function retryAfterHandIn(id, kind)
	local v = visit
	if not v or not v.retry or v.manual or v.changingGuide then return end
	local related = recentHandIn(v)
	-- An attempted reward may precede a new panel, but only confirmed credit permits retry.
	if not related or not handIn.visit.handedIn[related] then return end
	if kind == "step" then
		if v.retryAction ~= "offer" then return end
	elseif kind ~= "log" and not (kind == "removed" and id == related) then return end
	local retry = v.retry
	v.retry = nil
	retry()
end
ns.On(ns.MSG.QUEST_STATE, retryAfterHandIn)
-- The last log update can precede the new pickup. The offer handler defers
-- its live eligibility check, so overlapping notifications share one retry.
ns.On(ns.MSG.STEP_CHANGED, function()
	retryAfterHandIn(nil, "step")
end)
ns.RegisterEvent("MODIFIER_STATE_CHANGED", function()
	if visit and not visit.manual and overrideState() == true then visit.manual = "modifier-held" end
end)
ns.On(ns.MSG.GUIDE_CHANGED, function(current, previous)
	local v, co = visit, ns.Coordinator
	if not v or v.manual then return end
	local related = recentHandIn(v)
	local chapter = co and co.IsPickupHandoff and co.IsPickupHandoff(previous)
	local pending = v.pendingOffer and v.pendingOffer.token == serial and v.pendingOffer
	local offer = (pending or v.retry and v.retryAction == "offer")
		and co and co.IsOfferHandoff and co.IsOfferHandoff(previous, current)
	if not ((chapter or offer) and related
		and handIn.visit.handedIn[related] and not v.turnIn and not v.accepting) then
		v.manual = "guide-changed"
		return
	end
	-- SetGuide and CloseTab fire before the coordinator commits the new
	-- chapter or waiting pickup. Revalidate the same visit on the next frame.
	v.changingGuide = true
	ns.After(0, function()
		v.changingGuide = nil
		if visit ~= v or v.manual or recentHandIn(v) ~= related or v.mode ~= E.GetMode() then return end
		v.guide, v.run = guideContext()
		if not v.guide then v.manual = "guide-changed" return end
		if pending and pending.token == serial and v.pendingOffer == pending then
			defer(pending.check)
		elseif v.retry then
			local retry = v.retry
			v.retry = nil
			audit(v, "follow-up", nil, "chapter-recheck", related)
			retry()
		end
	end)
end)
ns.On(ns.MSG.GUIDE_PANEL_HIDDEN, function() if visit and not visit.manual then visit.manual = "guide-hidden" end end)
ns.On(ns.MSG.SETTING_CHANGED, function(key)
	if not visit then return end
	if key == acceptSetting and ns.Get(acceptSetting) ~= true then visit.skipAccept = true end
	if key == turnInSetting and ns.Get(turnInSetting) ~= true then visit.skipTurnIn = true end
end)
