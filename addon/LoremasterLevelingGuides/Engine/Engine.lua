-- Loremaster Leveling Guides Engine: module, the one private table and its constants.
-- The Engine is split over several files (LuaJIT allows 200 locals per chunk);
-- they share `Engine.Own` (P). P.C holds the module's names and numbers in
-- one place. File scope captures only Core, Compat and earlier Engine files
-- (PACK_CONTRACT 7.1); Guides, Names, Coordinator, Nav and the rest are read
-- inside functions with a nil guard.
-- Public surface and shapes: Engine/README.md.

local _, ns = ...
local Api, Events = ns.Api, ns.Events

local Engine = ns.NewModule("Engine")
ns.Engine = Engine

local P = {}
Engine.Own = P

P.C = {
	MODES = { leveling = true, loremaster = true },
	DEFAULT_MODE = "leveling",
	STORE_KEY = "engine",
	SETTINGS_SECTION = "settings",
	SETTING_DEATHSKIP = "deathskip",
	ARRIVE_YARDS = 8, -- goto default radius (ASSUMED, PACK_CONTRACT 3.5)
	DEATH_YARDS = 40,
	SAMPLE_SECONDS = 0.5,
	SAMPLE_MIN = 0.25,
	COALESCE_KEY = "LoremasterLevelingGuides.Engine.Refresh",
	COALESCE_SECONDS = 0.2,
	WAIT_MAX = 3600,
	LATCHED = { ["goto"] = true, enter = true, hearth = true, fly = true, cast = true, sethome = true },
	LOCATION = { ["goto"] = true, enter = true, hearth = true, fly = true, die = true },
	OBJECTIVE = { kill = true, collect = true, talk = true, interact = true, use = true },
	MANUAL = { task = true, getfp = true },
	FALLBACK_NAME = {
		quest = "Quest %d", npc = "NPC %d", object = "Object %d", item = "Item %d",
		spell = "Spell %d", area = "Area %d", zone = "Zone %d", achievement = "Achievement %d",
	},
	NAMES_METHOD = {
		quest = "Quest", npc = "Npc", object = "Object", item = "Item",
		spell = "Spell", area = "Area", zone = "Zone", achievement = "Achievement",
	},
	TEXT = {
		accept = "Accept: %s", turnin = "Turn in: %s", complete = "Complete: %s",
		kill = "Kill %s", collect = "Collect %s", talk = "Talk to %s", interact = "Use %s", use = "Use %s",
		["goto"] = "Go to %s", enter = "Enter %s", hearth = "Hearth to %s", sethome = "Set your hearth at %s",
		getfp = "Get the flight point at %s", fly = "Fly to %s", cast = "Cast %s", die = "Die at %s",
		level = "Reach level %d", wait = "Wait %d seconds", achieve = "Achievement: %s",
		here = "this place", something = "this",
	},
	QUESTSTATE_APIS = {
		"C_QuestLog.IsOnQuest", "C_QuestLog.IsComplete", "C_QuestLog.ReadyForTurnIn",
		"C_QuestLog.IsQuestFlaggedCompleted", "C_QuestLog.IsQuestFlaggedCompletedOnAccount",
		"C_QuestLog.GetQuestObjectives",
	},
}

P.mode = P.C.DEFAULT_MODE
P.gen = 0 -- bumped whenever state that evaluation reads may have changed
P.memory = {} -- per-character store stand-in until ns.CharState() is available

function P.guides()
	local guides = ns.Guides
	if type(guides) == "table" then return guides end
	return nil
end

function P.send(message, ...)
	if message ~= nil then Events.Send(message, ...) end
end

function P.invalidate()
	P.gen = P.gen + 1
	P.cache = nil
end

-- The Engine's slice of the per-character state: ticks, manual skips, latches,
-- stored `when` results, current guide and run counters. No names, no GUIDs.
function P.store()
	local state = ns.CharState and ns.CharState()
	if type(state) ~= "table" then state = P.memory end
	local key = P.C.STORE_KEY
	if type(state[key]) ~= "table" then state[key] = {} end
	local store = state[key]
	if type(store.g) ~= "table" then store.g = {} end
	if type(store.run) ~= "number" then store.run = 0 end
	return store
end

function P.gstate(guideId)
	local store = P.store()
	local state = store.g[guideId]
	if type(state) ~= "table" then
		state = {}
		store.g[guideId] = state
	end
	for _, field in ipairs({ "ticks", "manual", "latch", "seen", "when", "skipq", "optional" }) do
		if type(state[field]) ~= "table" then state[field] = {} end
	end
	return state
end

-- Name lookup order: ns.Names (called now, it may be absent), the registry's
-- Name(), then a fixed fallback string. Nothing here reads Forever data.
function P.name(kind, id)
	if type(id) ~= "number" or Api.IsSecret(id) then return nil end
	local names = ns.Names
	local method = P.C.NAMES_METHOD[kind]
	if type(names) == "table" and method and type(names[method]) == "function" then
		local ok, value = pcall(names[method], id)
		if ok and type(value) == "string" and value ~= "" then return value end
	end
	local guides = P.guides()
	if guides and type(guides.Name) == "function" then
		local ok, value = pcall(guides.Name, kind, id)
		if ok and type(value) == "string" and value ~= "" then return value end
	end
	return string.format(P.C.FALLBACK_NAME[kind] or "%d", id)
end

function P.setting(key, default)
	if type(ns.Get) ~= "function" then return default end
	local ok, value = pcall(ns.Get, P.C.SETTINGS_SECTION, key, default)
	if ok and value ~= nil then return value end
	return default
end

function P.tri(value)
	if value == true or value == false then return value end
	return nil
end
