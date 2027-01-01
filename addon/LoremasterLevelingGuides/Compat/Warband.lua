-- Loremaster Leveling Guides: Warband and character credit (ns.Warband).
-- Member list, the 4.5 ref-shape x scope table and every UNVERIFIED client API
-- are in Compat/README.md. In short:
--   * results are true | false | nil; an unestablished scope or value is nil,
--     never "credited" and never "blocked" (PACK_CONTRACT 4.5, 4.6);
--   * queries always read the client; the per-key cache is only the baseline
--     Refresh compares against to decide whether to send CREDIT_CHANGED;
--   * the two open questions (Q1, Q16) are answered in ONE place each:
--     Warband.Interpret.achievement and Warband.Interpret.criterion, switched
--     by Warband.POLICY. Nothing else in this file reads the policy.
-- Captures only Core modules and Compat.lua at file scope (PACK_CONTRACT 7.1).

local ns = _G.LoremasterLevelingGuides
local Api = ns.Api
local Compat = ns.Compat
local CONSTANTS = Compat.CONSTANTS
local Read = Compat.Read

local Warband = ns.NewModule("Warband")
ns.Warband = Warband

---------------------------------------------------------------------------
-- Q1 and Q16: the only interpretation of the unverified client semantics
---------------------------------------------------------------------------

-- Values: "unverified" (default: no account claim), "account", "character".
-- Change these two values after the recorder confirms the semantics (Q1, Q16).
Warband.POLICY = {
	achievementReturn4 = "unverified", -- Q16: what GetAchievementInfo returns 4 and 13 mean
	criterionCompleted = "unverified", -- Q1: whether a criterion's `completed` is account-aware
}

Warband.Interpret = {}

-- r4 = GetAchievementInfo return 4, r13 = return 13 (each boolean or nil).
-- -> completed on the account (nil unless established), earnedByMe, established.
function Warband.Interpret.achievement(r4, r13)
	local mode = Warband.POLICY.achievementReturn4
	if mode == "account" then return r4, r13, true end
	-- Return 4 is this character's own state: no account-wide claim.
	if mode == "character" then return nil, r4, false end
	return nil, nil, false
end

-- reported = a criterion's `completed` (boolean or nil) -> completed on the account, established.
function Warband.Interpret.criterion(reported)
	if Warband.POLICY.criterionCompleted == "account" then return reported, true end
	return nil, false
end

---------------------------------------------------------------------------
-- Call-time services (A2 adds them to the namespace later; PACK_CONTRACT 8.1)
---------------------------------------------------------------------------

local function messageName()
	local messages = ns.MSG
	if type(messages) == "table" then
		local name = rawget(messages, "CREDIT_CHANGED")
		if type(name) == "string" and name ~= "" then return name end
	end
	return CONSTANTS.CREDIT_CHANGED_MESSAGE
end

local function send(achievementId, criteriaId)
	local name = messageName()
	local fire = ns.Fire
	if type(fire) == "function" then return (pcall(fire, name, achievementId, criteriaId)) end
	local events = ns.Events
	if type(events) == "table" and type(events.Send) == "function" then
		return (pcall(events.Send, name, achievementId, criteriaId))
	end
	return false
end

local function timer()
	if type(ns.After) == "function" then return ns.After end
	return Api.Resolve("C_Timer.After")
end

local function truthy(value)
	if value == true or value == 1 then return true end
	if type(value) == "string" then
		value = string.lower(value)
		return value == "true" or value == "on" or value == "yes" or value == "1"
	end
	return false
end

local function creditFromAccountQuest()
	local section, key = CONSTANTS.SETTINGS_SECTION, CONSTANTS.CREDIT_FROM_ACCOUNT_QUEST_KEY
	local ok, value
	if type(ns.Get) == "function" then
		ok, value = pcall(ns.Get, section, key, false)
	elseif type(ns.SavedVars) == "table" and type(ns.SavedVars.Get) == "function" then
		ok, value = pcall(ns.SavedVars.Get, section, key, false)
	end
	return ok == true and truthy(value)
end

---------------------------------------------------------------------------
-- Readers
---------------------------------------------------------------------------

local function isId(value)
	return Read.id(value) ~= nil
end

local function reportedAchievement(achievementId)
	if not isId(achievementId) then return nil, nil end
	local ok, id, _, _, completed, _, _, _, _, _, _, _, _, earnedByMe = Api.Call("GetAchievementInfo", achievementId)
	if not ok or Read.integer(id, 1) ~= achievementId then return nil, nil end
	return Read.boolean(completed), Read.boolean(earnedByMe)
end

-- achievementId -> completed, earnedByMe, established. Return 14 (earnedBy) is never captured.
local function readAchievement(achievementId)
	local account, mine, established = Warband.Interpret.achievement(reportedAchievement(achievementId))
	account, mine = Read.boolean(account), Read.boolean(mine)
	if established ~= true then return nil, mine, false end
	return account, mine, true
end

-- The raw returns of a criterion API -> a record, or nil when the client gave no usable id.
-- charName (return 6) is never captured.
local function criterionRecord(expectedId, ok, _, criterionType, completed, quantity, reqQuantity, _, flags, assetId, _, criteriaId)
	if not ok then return nil end
	criteriaId = Read.id(criteriaId)
	if criteriaId == nil or (expectedId ~= nil and criteriaId ~= expectedId) then return nil end
	local account = Warband.Interpret.criterion(Read.boolean(completed))
	return {
		criteriaId = criteriaId,
		type = Read.integer(criterionType, 0),
		assetId = Read.integer(assetId, 0),
		completed = Read.boolean(account),
		quantity = Read.number(quantity),
		reqQuantity = Read.number(reqQuantity),
		flags = Read.integer(flags, 0),
	}
end

local MAX_CRITERIA = 20000

-- Mirror the achievement pane for display only. These flags do not establish
-- account scope, personal completion, or eligibility for a later quest.
function Warband.DisplayProgress(achievementId)
	local earned = reportedAchievement(achievementId)
	if earned == nil then return nil end
	if earned then return true end
	local ok, count = Api.Call("GetAchievementNumCriteria", achievementId)
	count = ok and Read.integer(count, 1) or nil
	if not count or count > MAX_CRITERIA then return false end
	local done = 0
	for i = 1, count do
		local valid, _, _, completed = Api.Call("GetAchievementCriteriaInfo", achievementId, i)
		if not valid or Read.boolean(completed) == nil then return false end
		if completed then done = done + 1 end
	end
	return false, done, count
end

-- The achievement pane's criteria list, names included, for display only.
-- Storylines the client reports without a criteria ID still appear here.
function Warband.DisplayCriteria(achievementId)
	if not isId(achievementId) or not Api.Has("GetAchievementCriteriaInfo") then return nil end
	local ok, count = Api.Call("GetAchievementNumCriteria", achievementId)
	count = ok and Read.integer(count, 0) or nil
	if count == nil or count > MAX_CRITERIA then return nil end
	local out = {}
	for i = 1, count do
		local valid, name, kind, completed, _, _, _, _, assetId, _, criteriaId = Api.Call("GetAchievementCriteriaInfo", achievementId, i)
		if not valid then return nil end
		out[i] = { name = Read.string(name), type = Read.integer(kind, 0), completed = Read.boolean(completed) == true,
			assetId = Read.integer(assetId, 0), criteriaId = Read.id(criteriaId) }
	end
	return out
end

function Warband.GetCriterion(achievementId, criteriaId)
	if not isId(achievementId) or not isId(criteriaId) then return nil end
	return criterionRecord(criteriaId, Api.Call("GetAchievementCriteriaInfoByID", achievementId, criteriaId))
end

function Warband.GetCriteria(achievementId)
	if not isId(achievementId) or not Api.Has("GetAchievementCriteriaInfo") then return nil end
	local ok, count = Api.Call("GetAchievementNumCriteria", achievementId)
	count = ok and Read.integer(count, 0) or nil
	if count == nil or count > MAX_CRITERIA then return nil end
	local out = {}
	for index = 1, count do
		out[index] = criterionRecord(nil, Api.Call("GetAchievementCriteriaInfo", achievementId, index)) or {}
	end
	return out
end

---------------------------------------------------------------------------
-- Change-detection baseline (queries never read it)
---------------------------------------------------------------------------

-- key -> { kind, achievementId, criteriaId, quest, scope, value, extra }
local tracked, trackedCount = {}, 0
local refreshing, scheduled = false, false

Warband.stats = { requests = 0, refreshes = 0, messages = 0 }

-- Records the first value seen for a key; later reads leave it alone (only Refresh moves it).
local function track(key, kind, achievementId, criteriaId, questId, scope, value, extra)
	if tracked[key] or trackedCount >= CONSTANTS.MAX_TRACKED then return end
	tracked[key] = {
		kind = kind, achievementId = achievementId, criteriaId = criteriaId, quest = questId, scope = scope,
		value = value, extra = extra,
	}
	trackedCount = trackedCount + 1
end

local function readEntry(entry)
	if entry.kind == "a" then
		local completed, earnedByMe = readAchievement(entry.achievementId)
		return completed, earnedByMe
	elseif entry.kind == "c" then
		local record = Warband.GetCriterion(entry.achievementId, entry.criteriaId)
		return record and record.completed, nil
	end
	return Warband.QuestCompleted(entry.quest, entry.scope), nil
end

---------------------------------------------------------------------------
-- Public reads
---------------------------------------------------------------------------

function Warband.Supported()
	local function establishedAchievement()
		local _, _, established = Warband.Interpret.achievement(false, false)
		return established == true
	end
	local function establishedCriterion()
		local _, established = Warband.Interpret.criterion(false)
		return established == true
	end
	local okA, achievement = pcall(establishedAchievement)
	local okC, criteria = pcall(establishedCriterion)
	return {
		achievement = Api.Has("GetAchievementInfo") and okA and achievement,
		criteria = Api.Has("GetAchievementCriteriaInfoByID") and okC and criteria,
		questAccount = Api.Has("C_QuestLog.IsQuestFlaggedCompletedOnAccount"),
	}
end

function Warband.AchievementCompleted(achievementId)
	if not isId(achievementId) then return nil, nil end
	local completed, earnedByMe = readAchievement(achievementId)
	track("a:" .. achievementId, "a", achievementId, nil, nil, nil, completed, earnedByMe)
	return completed, earnedByMe
end

function Warband.CriterionCompleted(achievementId, criteriaId)
	if not isId(achievementId) or not isId(criteriaId) then return nil end
	local record = Warband.GetCriterion(achievementId, criteriaId)
	local completed = record and record.completed
	track("c:" .. achievementId .. ":" .. criteriaId, "c", achievementId, criteriaId, nil, nil, completed, nil)
	return completed
end

function Warband.QuestCompleted(questId, scope)
	if scope == "character" then return Compat.CharacterQuestCompleted(questId) end
	if scope == "account" then return Compat.IsQuestFlaggedCompletedOnAccount(questId) end
	return nil
end

-- A quest read made on behalf of a reference, tracked under that reference.
local function questFor(achievementId, criteriaId, questId, scope)
	local completed = Warband.QuestCompleted(questId, scope)
	track("q:" .. achievementId .. ":" .. (criteriaId or 0) .. ":" .. questId .. ":" .. scope, "q",
		achievementId, criteriaId, questId, scope, completed, nil)
	return completed
end

-- true if either source is true, else nil if either is unknown, else false.
local function either(a, b)
	if a == true or b == true then return true end
	if a == nil or b == nil then return nil end
	return false
end

-- PACK_CONTRACT 4.5, ref shape x scope. Every other combination is nil.
function Warband.Credited(ref, scope)
	if scope ~= "character" and scope ~= "account" then return nil end
	if Api.IsSecret(ref) or type(ref) ~= "table" then return nil end
	local achievementId, criteriaId, quest = ref.achievementId, ref.criteriaId, ref.quest
	if not isId(achievementId) then return nil end
	if criteriaId ~= nil and not isId(criteriaId) then return nil end
	if quest ~= nil and not isId(quest) then return nil end

	if scope == "character" then
		if quest == nil then return nil end
		return questFor(achievementId, criteriaId, quest, "character")
	end

	if criteriaId ~= nil then
		local fromCriterion = Warband.CriterionCompleted(achievementId, criteriaId)
		if quest == nil or not creditFromAccountQuest() then return fromCriterion end
		return either(fromCriterion, questFor(achievementId, criteriaId, quest, "account"))
	end
	if quest ~= nil then
		if not creditFromAccountQuest() then return nil end
		return questFor(achievementId, nil, quest, "account")
	end
	local completed = Warband.AchievementCompleted(achievementId)
	return completed
end

---------------------------------------------------------------------------
-- Refresh and CREDIT_CHANGED
---------------------------------------------------------------------------

-- Re-reads the tracked values (all, or one achievement), updates every baseline,
-- and only then sends CREDIT_CHANGED once per changed (achievementId, criteriaId|nil).
-- Returns the number of messages sent.
function Warband.Refresh(achievementId)
	if refreshing then return 0 end
	refreshing = true
	Warband.stats.refreshes = Warband.stats.refreshes + 1

	local keys = {}
	for key, entry in pairs(tracked) do
		if achievementId == nil or entry.achievementId == achievementId then keys[#keys + 1] = key end
	end
	table.sort(keys)

	local updates, changed, pairsChanged = {}, {}, {}
	for _, key in ipairs(keys) do
		local entry = tracked[key]
		local ok, value, extra = pcall(readEntry, entry)
		if ok and (value ~= entry.value or extra ~= entry.extra) then
			updates[#updates + 1] = { entry = entry, value = value, extra = extra }
			local pairKey = entry.achievementId .. ":" .. (entry.criteriaId or 0)
			if not changed[pairKey] then
				changed[pairKey] = true
				pairsChanged[#pairsChanged + 1] = { entry.achievementId, entry.criteriaId }
			end
		end
	end
	for _, update in ipairs(updates) do
		update.entry.value, update.entry.extra = update.value, update.extra
	end
	refreshing = false

	table.sort(pairsChanged, function(a, b)
		if a[1] ~= b[1] then return a[1] < b[1] end
		return (a[2] or 0) < (b[2] or 0)
	end)
	for _, pair in ipairs(pairsChanged) do
		Warband.stats.messages = Warband.stats.messages + 1
		send(pair[1], pair[2])
	end
	return #pairsChanged
end

-- Schedules one Refresh after the throttle window; a request inside the window adds nothing.
function Warband.RequestRefresh()
	Warband.stats.requests = Warband.stats.requests + 1
	if scheduled then return false end
	scheduled = true
	local function run()
		scheduled = false
		Warband.Refresh()
	end
	local after = timer()
	if not after or not pcall(after, CONSTANTS.REFRESH_WINDOW, run) then
		scheduled = false
		Warband.Refresh()
	end
	return true
end

function Warband.Reset()
	tracked, trackedCount = {}, 0
end

---------------------------------------------------------------------------
-- Events (names UNVERIFIED, PACK_CONTRACT 5.2)
---------------------------------------------------------------------------

local registered = {}

local function onEvent()
	Warband.RequestRefresh()
end

local function register(event)
	local ok, result, reason
	if type(ns.RegisterEvent) == "function" then
		ok, result, reason = pcall(ns.RegisterEvent, event, onEvent, Warband)
	elseif type(ns.Events) == "table" and type(ns.Events.Register) == "function" then
		ok, result, reason = pcall(ns.Events.Register, event, Warband, onEvent)
	else
		return false, "no event service"
	end
	if ok and result ~= false and result ~= nil then return true end
	if ok then
		if type(reason) == "string" and reason ~= "" then return false, reason end
		return false, "registration refused"
	end
	return false, tostring(result)
end

-- Registers every event not yet registered; tolerates a client that rejects one.
function Warband.RegisterEvents()
	local report = { registered = {}, failed = {} }
	for _, event in ipairs(CONSTANTS.EVENTS) do
		if not registered[event] then
			local ok, reason = register(event)
			if ok then
				registered[event] = true
			else
				report.failed[#report.failed + 1] = { event = event, reason = reason }
			end
		end
		if registered[event] then report.registered[#report.registered + 1] = event end
	end
	return report
end

function Warband:OnEnable()
	Warband.RegisterEvents()
end
