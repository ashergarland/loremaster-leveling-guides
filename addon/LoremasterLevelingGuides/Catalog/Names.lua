-- Loremaster Leveling Guides catalog: display names (PACK_CONTRACT 7.2, 8).
-- Source order: the pack's own names (ns.Guides.Name), then the client's name APIs. NPC and
-- object names are pack data only (NPC identity may be secret, PACK_CONTRACT 5.4). Forever
-- data is never read. Every client API below is UNVERIFIED in 12.1.7.71586 and is
-- feature-detected through ns.Api; a missing, raising or secret answer is "no name".
--
--   Names.Quest(id) Npc Object Item Spell Area Zone(uiMapId) Achievement   -> string, never nil
--   Names.Lookup(kind, id) -> string | nil      Names.Localised = Lookup
--   Names.Clear()                                (drops the client-name cache)

local _, ns = ...
local Api = ns.Api

local Names = ns.NewModule("Names")
ns.Names = Names

Names.CONSTANTS = {
	-- the fallback label per kind: "Quest 9000001"
	LABELS = { quest = "Quest", npc = "NPC", object = "Object", item = "Item", spell = "Spell", area = "Area", zone = "Zone", achievement = "Achievement" },
}

local LABELS = Names.CONSTANTS.LABELS
local cache = {} -- kind -> id -> client name (pack names are never cached: the registry is the cache)

local function validId(id)
	if type(id) ~= "number" or Api.IsSecret(id) then return false end
	return id == math.floor(id) and id > 0 and id < 2 ^ 31
end

local function text(value)
	if type(value) ~= "string" or Api.IsSecret(value) or value == "" then return nil end
	return value
end

local function call(name, ...)
	local ok, a, b = Api.Call(name, ...)
	if ok then return a, b end
	return nil
end

local function field(info, key)
	if type(info) ~= "table" or Api.IsSecret(info) then return nil end
	return text(info[key])
end

-- Client lookups per kind. NPC and object are absent on purpose.
local CLIENT = {
	quest = function(id) return text(call("C_QuestLog.GetTitleForQuestID", id)) end,
	zone = function(id)
		local compat = ns.Compat
		if compat and compat.GetMapName then
			local ok, name = pcall(compat.GetMapName, id)
			if ok then return text(name) end
			return nil
		end
		return field(call("C_Map.GetMapInfo", id), "name")
	end,
	area = function(id)
		local compat = ns.Compat
		if compat and compat.GetAreaName then
			local ok, name = pcall(compat.GetAreaName, id)
			if ok then return text(name) end
			return nil
		end
		return text(call("C_Map.GetAreaInfo", id))
	end,
	achievement = function(id)
		local _, name = call("GetAchievementInfo", id)
		return text(name)
	end,
	spell = function(id) return field(call("C_Spell.GetSpellInfo", id), "name") end,
	item = function(id) return text(call("C_Item.GetItemNameByID", id)) end,
}

local function packName(kind, id)
	local guides = ns.Guides
	if not (guides and guides.Name) then return nil end
	local ok, name = pcall(guides.Name, kind, id)
	if ok then return text(name) end
	return nil
end

function Names.Lookup(kind, id)
	if type(kind) ~= "string" or not LABELS[kind] or not validId(id) then return nil end
	local name = packName(kind, id)
	if name then return name end
	local byId = cache[kind]
	if byId and byId[id] then return byId[id] end
	local client = CLIENT[kind]
	if not client then return nil end
	local ok, found = pcall(client, id)
	if ok and found then
		byId = byId or {}
		cache[kind] = byId
		byId[id] = found
		return found
	end
	return nil
end

Names.Localised = Names.Lookup

function Names.Clear()
	cache = {}
end

local function named(kind)
	return function(id)
		local name = Names.Lookup(kind, id)
		if name then return name end
		local shown = "?"
		if type(id) == "number" and not Api.IsSecret(id) then shown = tostring(id) end
		return LABELS[kind] .. " " .. shown
	end
end

Names.Quest = named("quest")
Names.Npc = named("npc")
Names.Object = named("object")
Names.Item = named("item")
Names.Spell = named("spell")
Names.Area = named("area")
Names.Zone = named("zone")
Names.Achievement = named("achievement")

-- Client names can arrive late (quest data loads); a pack change also invalidates them.
if ns.On and ns.MSG then ns.On(ns.MSG.PACKS_CHANGED, Names.Clear, Names) end
