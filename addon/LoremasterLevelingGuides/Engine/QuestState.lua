-- Loremaster Leveling Guides: quest state for the Engine and everyone else (ns.QuestState).
-- Every result is true | false | nil; nil = unknown (API missing, value
-- secret, quest id invalid). Reads go through ns.Compat; all client names are
-- UNVERIFIED in build 12.1.7.71586 (PACK_CONTRACT 5.2). Sends QUEST_STATE
-- (questId | nil, kind) with kind accepted, removed, turnedin, progress, log.

local _, ns = ...
local Api, Compat, MSG = ns.Api, ns.Compat, ns.MSG
local Engine = ns.Engine
local P = Engine.Own

local QuestState = {}
ns.QuestState = QuestState

local function valid(questId)
	return type(questId) == "number" and not Api.IsSecret(questId) and questId > 0 and questId == math.floor(questId)
end

local function flag(fn)
	return function(questId)
		if not valid(questId) then return nil end
		return P.tri(fn(questId))
	end
end

QuestState.IsOnQuest = flag(Compat.IsOnQuest)
QuestState.IsComplete = flag(Compat.IsComplete)
QuestState.ReadyForTurnIn = flag(Compat.ReadyForTurnIn)
QuestState.IsCompleted = flag(Compat.CharacterQuestCompleted)
QuestState.IsCompletedOnAccount = flag(Compat.IsQuestFlaggedCompletedOnAccount)

-- { { text, type, finished, have, need } } | nil
function QuestState.Objectives(questId)
	if not valid(questId) then return nil end
	local list = Compat.GetQuestObjectives(questId)
	if type(list) ~= "table" then return nil end
	local out = {}
	for i = 1, #list do
		local o = list[i]
		if type(o) == "table" then
			out[i] = {
				text = o.text, type = o.type, finished = o.finished,
				have = o.numFulfilled, need = o.numRequired,
			}
		end
	end
	return out
end

-- The player's level (a number, not a boolean), nil while unknown.
function QuestState.Level()
	local level = Compat.GetPlayerLevel()
	if type(level) == "number" then return level end
	return nil
end

-- Names of the quest APIs this client does not offer (each reads as nil).
function QuestState.Missing()
	local out = {}
	for _, name in ipairs(P.C.QUESTSTATE_APIS) do
		if not Api.Has(name) then out[#out + 1] = name end
	end
	return out
end

local function notify(kind)
	return function(_, questId)
		P.invalidate()
		if not valid(questId) then questId = nil end
		ns.Fire(MSG.QUEST_STATE, questId, kind)
	end
end

local registered = false
function QuestState.Register()
	if registered then return end
	registered = true
	ns.RegisterEvent("QUEST_ACCEPTED", notify("accepted"), QuestState)
	ns.RegisterEvent("QUEST_REMOVED", notify("removed"), QuestState)
	ns.RegisterEvent("QUEST_TURNED_IN", notify("turnedin"), QuestState)
	ns.RegisterEvent("QUEST_WATCH_UPDATE", notify("progress"), QuestState)
	ns.RegisterEvent("QUEST_LOG_UPDATE", notify("log"), QuestState)
	ns.RegisterEvent("UNIT_QUEST_LOG_CHANGED", notify("progress"), "player")
end

QuestState.Register()
