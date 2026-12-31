local _, ns = ...
local Api, Read, E = ns.Api, ns.Compat.Read, ns.Engine
local acceptSetting, turnInSetting, overrideSetting = "quest.autoAccept", "quest.autoTurnIn", "quest.manualOverride"
ns.RegisterDefaults("quest", { autoAccept = true, autoTurnIn = true, manualOverride = "Shift" })
local modifiers = { Shift = "IsShiftKeyDown", Alt = "IsAltKeyDown", Ctrl = "IsControlKeyDown" }

-- Transport triggered by acceptance is a quest script, not a breadcrumb
-- or a change of map. Leave the raptor manual until its trigger is known.
local manualTransport = { [25267] = true }

local visit, serial, visitNumber, page, submitting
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

local function count(name, ...)
	local ok, value = Api.Call(name, ...)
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

local function canAccept(alreadyActive)
	if ns.Get(acceptSetting) ~= true then return false end
	if alreadyActive then return true end
	local ok, _, total = Api.Call("C_QuestLog.GetNumQuestLogEntries")
	local found, capacity = Api.Call("C_QuestLog.GetMaxNumQuestsCanAccept")
	total, capacity = ok and Read.integer(total, 0), found and Read.integer(capacity, 1)
	return total and capacity and total < capacity and Api.Has("AcceptQuest")
end

local function guideContext()
	local guide = E.GetGuide()
	-- A bounded starter view is rebuilt as personal branch evidence arrives.
	-- The chapter and run stay the same; eligibility is checked on the new view.
	if guide then return guide.starterOpening and guide.id or guide, E.GetRunId() end
	local co = ns.Coordinator
	if co and co.RidePickup and co.RidePickup() then
		local approach = E.GetStarter()
		if approach and approach.pickup then return approach, approach end
	end
end

local function guideWanted()
	local ui = ns.UI
	local gf = ui and ui.GuideFrame
	return gf and gf.ShouldShow and gf.ShouldShow() and ui.IsShown and ui.IsShown()
end

local function interactionContext(kind, expected, scheduling)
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
		elseif not guideWanted() or not ns.UI.IsGuideVisible or (not scheduling and not ns.UI.IsGuideVisible()) then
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

local function acceptContext(kind, expected, alreadyActive)
	local v, reason = interactionContext(kind, expected)
	if not v then return nil, reason end
	if v.turnIn then return end
	if not canAccept(alreadyActive) then v.skipAccept = true end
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
	if result == "manual-context" and reason == "guide-hidden" and visit and not visit.hideReported
		and ns.PlaytestRecording and ns.PlaytestRecording() then
		visit.hideReported = true
		local ui = ns.UI
		local why = not guideWanted() and "guide-not-shown"
			or ui.IsGuideVisible and ui.IsGuideVisible() and "guide-hide-latched" or "guide-parent-hidden"
		ns.Fire(ns.MSG.PLAYTEST_DIAGNOSTIC, "interaction", {
			action = phase, questId = id, reason = why, visit = visit.number, giverId = giver,
		})
	end
	ns.Fire(ns.MSG.QUEST_DIALOG, phase, id, source or "unknown", giver, result, choices, reason,
		page and page.evidence)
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
	if phase == "offer" and v.pickedUp[id] then pending = nil end
	if pending then
		pending[id] = v
		ns.After(10, function() if pending[id] == v then pending[id] = nil end end)
		if phase == "reward" then rememberHandIn(v, id) end
	end
	submitting = call
	local ok = Api.Call(call, ...)
	submitting = nil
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
	for _, name in ipairs({ "QuestFlagsPVP", "QuestIsFromAdventureMap", "QuestIsFromAreaTrigger" }) do
		if flag(name) ~= false then return false end
	end
	if flag("C_QuestLog.IsRepeatableQuest", id) ~= false then return false end
	return count("GetQuestMoneyToGet") == 0
end

local function shownQuest()
	local ok, quest = Api.Call("GetQuestID")
	if ok then return Read.integer(quest, 1) end
end

local function visibleFrame(frame)
	if Api.IsSecret(frame) or not frame then return false end
	local ok, visible = pcall(function() return frame:IsVisible() end)
	return ok and Read.boolean(visible) == true
end

-- DaylightUI 3.5 parks Blizzard's panels. Its visible page is evidence of
-- presentation only; the live giver, quest and actions still come from WoW.
local pages = {
	GossipFrame = "gossip", QuestFrameGreetingPanel = "greeting",
	QuestFrameDetailPanel = "detail", QuestFrameProgressPanel = "progress", QuestFrameRewardPanel = "reward",
}

local function field(t, key)
	if Api.IsSecret(t) or type(t) ~= "table" then return end
	local value = rawget(t, key)
	if not Api.IsSecret(value) then return value end
end

local function daylightPage(ui, mode, id)
	local window = field(field(ui, "Npc"), "Window")
	local state = field(window, "state")
	local kind = mode == "gossip" and "gossip" or "quest"
	if field(field(state, "closed"), kind) ~= false then return false end
	local want = field(state, "want")
	if want then return false, field(want, "mode") == mode end
	local page, data = field(window, "open"), field(state, "data")
	if field(state, "mode") ~= mode or field(state, "sample") ~= false or field(state, "sentUntil") ~= 0
		or field(state, "confirm") ~= false or not page or not data
		or (page ~= field(window, "frame") and page ~= field(window, "scene")) or not visibleFrame(page) then return false end
	if kind == "gossip" or mode == "greeting" then return true end
	if not id or field(data, "mode") ~= mode or field(data, "questID") ~= id then return false end
	if mode == "detail" then return field(data, "auto") == flag("QuestGetAutoAccept") end
	if mode == "progress" then return field(data, "completable") == true end
	local ok, pending = Api.Call("DaylightUI.Npc.Window.RewardsPending")
	if not ok or Read.boolean(pending) ~= false then return false, ok and Read.boolean(pending) == true end
	local choices = field(data, "choices")
	return type(choices) == "table" and #choices == count("GetNumQuestChoices")
end

local answers = {
	detail = { "AcceptQuest", "AcknowledgeAutoAcceptQuest" },
	progress = { "CompleteQuest" }, reward = { "GetQuestReward" },
	greeting = { "SelectAvailableQuest", "SelectActiveQuest" },
	gossip = { "C_GossipInfo.SelectAvailableQuest", "C_GossipInfo.SelectActiveQuest" },
}
local watched = {}
local function watchAnswer(method, mode)
	if watched[method] or not Api.Has(method) then return end
	local name = method:match("^C_GossipInfo%.(.+)$")
	watched[method] = ns.Hook(name and C_GossipInfo or nil, name or method, function()
		if submitting == method or not page or page.mode ~= mode or page.cancelled then return end
		page.cancelled, serial = true, nil
		if visit then visit.retry, visit.pendingOffer, visit.follow = nil, nil, nil end
		trace(mode == "detail" and "offer" or mode, page.id, "manual-context", nil, "answered-elsewhere")
	end)
end

-- A page is a WoW event, not a frame. A new event invalidates the old
-- callback even when the new interaction is not eligible for automation.
local function opened(mode)
	for _, method in ipairs(answers[mode]) do watchAnswer(method, mode) end
	local id
	if mode ~= "gossip" and mode ~= "greeting" then id = shownQuest() end
	local guid
	if mode == "gossip" then guid = npc("Gossip")
	elseif mode == "greeting" then guid = npc("QuestGiver")
	else guid = dialogSource(fromGossip()) end
	if page and page.mode == mode and page.guid == guid and page.id == id then return end
	serial = nil
	page = { mode = mode, guid = guid, id = id, checks = 0, started = GetTime() }
end

local function panelReady(name, id)
	local mode = pages[name]
	if page and page.cancelled then return false, false, "dialog-changed" end
	local ui = rawget(_G, "DaylightUI")
	local evidence
	if field(ui, "npcOwnWindow") == true then
		local ready, pending = daylightPage(ui, mode, id)
		if not ready then return false, pending, pending and (mode == "reward" and "reward-loading" or "page-loading") or "ui-conflict" end
		evidence = "daylight"
	elseif visibleFrame(rawget(_G, name)) then
		evidence = "blizzard"
	else
		if not page or not page.guid or page.mode ~= mode or page.id ~= id then
			return false, false, "panel-hidden"
		end
		if mode == "gossip" or mode == "greeting" then
			if npc(mode == "gossip" and "Gossip" or "QuestGiver") ~= page.guid then
				return false, false, "source-unavailable"
			end
		else
			-- Neither a retained quest ID nor an unrelated target proves a live page.
			local guid, _, source = unitSource("questnpc")
			if not id or shownQuest() ~= id or guid ~= page.guid or dialogSource(fromGossip()) ~= guid then
				return false, false, "panel-hidden"
			end
			if source == "object" and flag("HaveQuestData", id) ~= true then
				return false, false, "panel-hidden"
			end
		end
		evidence = "live"
	end
	if mode == "reward" then
		-- On first load the page can report zero before choice data arrives.
		local choices = count("GetNumQuestChoices")
		if choices and choices <= 1 and (evidence == "live" or Api.Has("GetNumQuestLogChoices")) then
			if flag("HaveQuestData", id) ~= true or count("GetNumQuestLogChoices", id, true) ~= choices then
				return false, true, "reward-loading"
			end
		end
	end
	return true, false, evidence
end

-- Loading can outlast the first few frames. Share the budget across duplicate
-- events; a close, a different page or a competing answer cancels the work.
local delays = { 0.1, 0.2, 0.4, 0.8, 1.5, 2.1 }
local function deferPanel(v, panel, id, work)
	local current, token = page, nil
	if not current or current.cancelled then return end
	local function check()
		if token ~= serial or visit ~= v or page ~= current or current.cancelled then return end
		local ready, pending, why = panelReady(panel, id)
		if current.mode == pages[panel] then
			if ready then current.evidence = why
			elseif why == "ui-conflict" or why == "page-loading" then current.evidence = "daylight"
			elseif why == "reward-loading" then current.evidence = "loading" end
		end
		if pending and (not id or shownQuest() == id)
			and interactionContext(panel == "GossipFrame" and "Gossip" or "QuestGiver", v) == v then
			local delay = delays[current.checks + 1]
			local remaining = 5.2 - (GetTime() - current.started)
			if delay and remaining > 0 then
				current.checks = current.checks + 1
				if why == "reward-loading" and not current.requested and id and Api.Has("C_QuestLog.RequestLoadQuestByID") then
					current.requested = true
					Api.Call("C_QuestLog.RequestLoadQuestByID", id)
				end
				ns.After(math.min(delay, remaining), check)
				return
			end
			current.cancelled = true
			trace(current.mode == "detail" and "offer" or current.mode, id, "manual-context", nil,
				why == "reward-loading" and "reward-timeout" or "page-timeout")
			return
		end
		work()
	end
	defer(check)
	token = serial
end

-- Navigation reads only the current, visible NPC list. This does not
-- select a row or depend on the player's automation setting.
function ns.VisibleQuestOffers()
	if panelReady("GossipFrame") then
		local _, id = npc("Gossip")
		if id then return id, gossipRows(false) end
	elseif panelReady("QuestFrameGreetingPanel") then
		local _, id = npc("QuestGiver")
		if id then return id, greetingRows(false) end
	end
end

local function menu(kind, expected)
	local v = interactionContext(kind, expected, true)
	if not v then return end
	v.retry = nil
	if not expected then v.menu, v.retryKey = kind, nil end
	if v.menu ~= kind or v.accepting or (v.turnIn and v.turnIn.claimed) or (v.selected and not v.turnIn) then return end
	local isGossip = kind == "Gossip"
	local rows = isGossip and gossipRows or greetingRows
	local prefix = isGossip and "C_GossipInfo." or ""
	local panel = isGossip and "GossipFrame" or "QuestFrameGreetingPanel"
	deferPanel(v, panel, nil, function()
		if interactionContext(kind, v) ~= v or v.menu ~= kind or v.accepting or (v.turnIn and v.turnIn.claimed)
			or not panelReady(panel) then return end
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
			for _, id in ipairs(listed and E.GetTurnInCandidates(v.id, v.source, ids) or {}) do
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
			for _, id in ipairs(ids and E.GetAcceptCandidates(v.id, v.source, ids) or {}) do
				if ids[id] and not v.pickedUp[id] and not manualTransport[id] then
					v.selected = id
					act(v, prefix .. "SelectAvailableQuest", "offer-list", id, ids[id])
					return
				end
			end
		end
		if listed then
			awaitQuestState(v, "menu", nil, function() return v.menu == kind and panelReady(panel) end,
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
	local v, reason = interactionContext("QuestGiver", expected, true)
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
		local ready, _, why = panelReady("QuestFrameDetailPanel", id)
		if not ready or not id or shownQuest() ~= id then
			-- A hidden parent can mask both the detail and the guide.
			local _, guard = interactionContext("QuestGiver", v)
			trace("offer", id, "manual-context", nil, guard or (shownQuest() == id and why or "dialog-changed"))
			return
		end
		local auto = flag("QuestGetAutoAccept")
		local alreadyActive = auto and E.CanAcknowledgeOffer(id, v.id, v.source)
		local live, guard = acceptContext("QuestGiver", v, alreadyActive)
		if not live or v.accepting then
			trace("offer", id, "manual-context", nil, guard)
			return
		end
		if manualTransport[id] then
			audit(v, "offer", id, "manual-transport")
			trace("offer", id, "manual-context", nil, "dialog-unsafe")
			return
		end
		if v.pickedUp[id] and auto then return end
		if v.pickedUp[id] or v.selectingTurnIn or (v.selected and v.selected ~= id) or not detailSafe(id)
			or auto == nil or auto and (v.source ~= "npc" or not Api.Has("AcknowledgeAutoAcceptQuest")) then
			v.manual = "dialog-unsafe"
			trace("offer", id, "unsafe")
			return
		end
		if alreadyActive then
			local token = serial
			v.selected, v.pickedUp[id] = nil, true
			act(v, "AcknowledgeAutoAcceptQuest", "offer", id)
			-- Credit already arrived. Recheck a surviving menu, not a newer panel.
			if v.menu and not v.manual and serial == token then menu(v.menu, v) end
			return
		end
		local candidates, current, scope = E.GetAcceptCandidates(v.id, v.source, { [id] = true })
		for i, candidate in ipairs(candidates) do
			if candidate == id then
				if current and i > current then audit(v, "offer", id, scope, recentHandIn(v)) end
				v.selected, v.accepting = nil, id
				act(v, auto and "AcknowledgeAutoAcceptQuest" or "AcceptQuest", "offer", id)
				return
			end
		end
		awaitQuestState(v, "offer", id,
			function() return shownQuest() == id and panelReady("QuestFrameDetailPanel", id) end,
			function() detail(nil, startItem, v) end)
		audit(v, "offer", id, "guide-mismatch", recentHandIn(v))
		trace("offer", id, "guide-mismatch")
	end
	deferPanel(v, "QuestFrameDetailPanel", id, checkOffer)
	v.pendingOffer = { token = serial, check = checkOffer }
end

local function turnInContext(expected, scheduling)
	local v, reason = interactionContext("QuestGiver", expected, scheduling)
	if not v then return nil, reason end
	if (v.selected and not v.selectingTurnIn) or v.accepting then return nil, "accept-in-flight" end
	if not canTurnIn(v) then return nil, "turn-in-disabled" end
	return v
end

local function turnIn(reward, expected)
	local phase = reward and "reward" or "progress"
	local panel = reward and "QuestFrameRewardPanel" or "QuestFrameProgressPanel"
	local v, reason = turnInContext(expected, true)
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
	deferPanel(v, panel, id, function()
		local live, guard = turnInContext(v)
		if not live then trace(phase, id, "manual-context", nil, guard) return end
		if v.turnIn ~= attempt or shownQuest() ~= id then
			trace(phase, id, "manual-context", nil, "dialog-changed")
			return
		end
		local ready, _, why = panelReady(panel, id)
		if not ready then trace(phase, id, "manual-context", nil, why) return end
		if not E.CanAutoTurnIn(id, v.id, v.source, { [id] = true }) then
			-- Personal quest state can still be settling after another hand-in.
			awaitQuestState(v, phase, id,
				function() return shownQuest() == id and panelReady(panel, id) end,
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

local function reset() visit, serial, page = nil, nil, nil end
local function closed(gossip)
	local v = visit
	if page and (page.mode == "gossip") == gossip then
		serial, page = nil, nil
		if v then v.retry, v.pendingOffer, v.follow = nil, nil, nil end
	end
	if not v then return end
	-- The client can emit a close while switching between gossip and detail.
	-- Drop the visit only if neither interaction survived that transition.
	Api.Call("C_Timer.After", 0, ns.Safe(function()
		local dialog = v.source == "object" and page and page.guid == v.guid and dialogSource() == v.guid
		if visit == v and not dialog and npc("Gossip") ~= v.guid and npc("QuestGiver") ~= v.guid then reset() end
	end))
end

ns.RegisterEvent("GOSSIP_SHOW", function() opened("gossip"); menu("Gossip") end)
ns.RegisterEvent("GOSSIP_CLOSED", function() closed(true) end)
ns.RegisterEvent("QUEST_GREETING", function() opened("greeting"); menu("QuestGiver") end)
ns.RegisterEvent("QUEST_DETAIL", function(...) opened("detail"); detail(...) end)
ns.RegisterEvent("QUEST_FINISHED", function() closed(false) end)
ns.RegisterEvent("QUEST_PROGRESS", function() opened("progress"); turnIn(false) end)
ns.RegisterEvent("QUEST_COMPLETE", function() opened("reward"); turnIn(true) end)
ns.RegisterEvent("PLAYER_ENTERING_WORLD", function()
	reset()
	handIn, awaiting = nil, { offer = {}, reward = {} }
end)
ns.RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(_, kind)
	local enums = rawget(_G, "Enum")
	local types = enums and enums.PlayerInteractionType
	if not types or Api.IsSecret(kind) then return end
	if kind == types.QuestGiver or kind == types.Gossip then closed(kind == types.Gossip) end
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
-- A parent can blink during a panel swap. If the guide itself stayed shown,
-- let the existing next-frame action check require actual visibility.
local function pauseVisit()
	if visit and not visit.manual then visit.manual = "guide-hidden" end
end
ns.On(ns.MSG.GUIDE_PANEL_HIDDEN, function() if not guideWanted() then pauseVisit() end end)
ns.On(ns.MSG.HIDDEN_CHANGED, function(hidden) if hidden then pauseVisit() end end)
ns.On(ns.MSG.SETTING_CHANGED, function(key)
	if not visit then return end
	if key == "ui.shown" and ns.Get(key) == false then pauseVisit() end
	if key == acceptSetting and ns.Get(acceptSetting) ~= true then visit.skipAccept = true end
	if key == turnInSetting and ns.Get(turnInSetting) ~= true then visit.skipTurnIn = true end
end)
