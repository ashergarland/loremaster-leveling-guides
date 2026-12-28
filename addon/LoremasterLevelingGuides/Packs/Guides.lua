-- Loremaster Leveling Guides packs: the guide registry and its indexes (PACK_CONTRACT 2.3, 3.7, 7.2).
-- Registry only: Matches, GuideMatches, Levels, TravelCost and PlayerPoint are the Engine's.
-- Guides are stored by reference and never mutated (state lives elsewhere). Pack.lua-side
-- registration goes through Packs.lua, which validates before calling Guides._Add.
--
--   Get(id) Exists(id) List(filter) Count() PackOf(id) Step(id, keyOrIndex) QuestIndex(questId)
--   Name(kind, id) Catalogs() Problems()
--   _Add(def, packId) _Holder(id) _PackGuides(packId) _SetCatalog(packId, index)   (Packs.lua only)

local ns = _G.LoremasterLevelingGuides
local Packs = ns.Packs
local V = Packs._V

local Guides = ns.NewModule("Guides")
ns.Guides = Guides

local sort = table.sort

local guides = {}         -- id -> def
local holder = {}         -- id -> pack id
local seq = {}            -- id -> registration sequence (a replacement gets a new one)
local packOrder = {}      -- pack id -> { guide id, ... } in first-registration order
local stepKeys = {}       -- id -> { [step key] = index }
local sortedIds = nil     -- cache of all ids, ordinal order
local nextSeq = 0
local count = 0
local catalogs = {}       -- pack id -> catalog index (finalized and link-checked only)

local questIndex = {}     -- quest id -> { { guide, step, goal, t, stepKey, seq } }
local guideQuests = {}    -- id -> { [quest id] = true }
local names = {}          -- kind -> id -> list of { guide = id, seq = n, name = string }
local guideNames = {}     -- id -> list of { kind, id } contributed

local NAME_FIELDS = {
	{ kind = "quest", idKey = "quest", nameKey = "title" },
	{ kind = "npc", idKey = "npc", nameKey = "npcName" },
	{ kind = "object", idKey = "object", nameKey = "objName" },
	{ kind = "item", idKey = "item", nameKey = "itemName" },
	{ kind = "spell", idKey = "spell", nameKey = "spellName" },
	{ kind = "area", idKey = "area", nameKey = "location" },
	{ kind = "achievement", idKey = "achievement", nameKey = "achievementName" },
}

local function ordinalLess(a, b) return V.ordinal(a, b) < 0 end

local function modeSet(def)
	local set = {}
	if type(def.mode) == "string" then set[def.mode] = true end
	if type(def.modes) == "table" then
		for i = 1, #def.modes do set[def.modes[i]] = true end
	end
	return set
end

local function contains(list, value)
	if type(list) ~= "table" then return false end
	for i = 1, #list do
		if list[i] == value then return true end
	end
	return false
end

local function dropContribution(kind, id, gid)
	local byId = names[kind]
	local list = byId and byId[id]
	if not list then return end
	for i = #list, 1, -1 do
		if list[i].guide == gid then table.remove(list, i) end
	end
	if #list == 0 then byId[id] = nil end
end

local function removeIndexes(gid)
	local quests = guideQuests[gid]
	if quests then
		for q in pairs(quests) do
			local list = questIndex[q]
			if list then
				for i = #list, 1, -1 do
					if list[i].guide == gid then table.remove(list, i) end
				end
				if #list == 0 then questIndex[q] = nil end
			end
		end
	end
	guideQuests[gid] = nil
	local contributed = guideNames[gid]
	if contributed then
		for i = 1, #contributed do dropContribution(contributed[i][1], contributed[i][2], gid) end
	end
	guideNames[gid] = nil
	stepKeys[gid] = nil
end

-- Builds the indexes of one guide; returns the name conflicts it caused.
local function addIndexes(def, gid, mySeq)
	local conflicts = {}
	local keys, quests, contributed = {}, {}, {}
	stepKeys[gid] = keys
	guideQuests[gid] = quests
	guideNames[gid] = contributed

	local function contribute(kind, id, name)
		if type(id) ~= "number" or type(name) ~= "string" then return end
		local byId = names[kind]
		if not byId then
			byId = {}
			names[kind] = byId
		end
		local list = byId[id]
		if not list then
			list = {}
			byId[id] = list
		end
		local first = list[1]
		if first and first.name ~= name then
			conflicts[#conflicts + 1] = { kind = kind, id = id, kept = first.name, other = name, by = first.guide }
		end
		list[#list + 1] = { guide = gid, seq = mySeq, name = name }
		contributed[#contributed + 1] = { kind, id }
	end

	local steps = type(def.steps) == "table" and def.steps or {}
	for si = 1, #steps do
		local step = type(steps[si]) == "table" and steps[si] or {}
		if type(step.key) == "string" and keys[step.key] == nil then keys[step.key] = si end
		local goals = type(step.goals) == "table" and step.goals or {}
		for gi = 1, #goals do
			local g = type(goals[gi]) == "table" and goals[gi] or {}
			if type(g.quest) == "number" then
				local list = questIndex[g.quest]
				if not list then
					list = {}
					questIndex[g.quest] = list
				end
				list[#list + 1] = { guide = gid, step = si, goal = gi, t = g.t, stepKey = step.key, seq = mySeq }
				quests[g.quest] = true
			end
			for i = 1, #NAME_FIELDS do
				local f = NAME_FIELDS[i]
				contribute(f.kind, g[f.idKey], g[f.nameKey])
			end
		end
	end
	contribute("zone", def.zoneId, def.zoneName)
	return conflicts
end

-- Registers `def` (already validated) for `packId`. Returns true, replaced, conflicts;
-- or false, holderPackId when another pack holds the id (G03 is the caller's to report).
function Guides._Add(def, packId)
	local gid = def.id
	local current = holder[gid]
	if current and current ~= packId then return false, current end
	local replaced = current ~= nil
	if replaced then
		removeIndexes(gid)
	else
		count = count + 1
		local order = packOrder[packId]
		if not order then
			order = {}
			packOrder[packId] = order
		end
		order[#order + 1] = gid
	end
	nextSeq = nextSeq + 1
	guides[gid] = def
	holder[gid] = packId
	seq[gid] = nextSeq
	sortedIds = nil
	return true, replaced, addIndexes(def, gid, nextSeq)
end

function Guides._Holder(id)
	return holder[id]
end

-- The guides registered by one pack, in registration order.
function Guides._PackGuides(packId)
	local out = {}
	local order = packOrder[packId]
	if order then
		for i = 1, #order do out[i] = guides[order[i]] end
	end
	return out
end

function Guides._SetCatalog(packId, index)
	catalogs[packId] = index
end

local function ids()
	if not sortedIds then
		sortedIds = {}
		for id in pairs(guides) do sortedIds[#sortedIds + 1] = id end
		sort(sortedIds, ordinalLess)
	end
	return sortedIds
end

function Guides.Get(id)
	if type(id) ~= "string" then return nil end
	return guides[id]
end

function Guides.Exists(id)
	return type(id) == "string" and guides[id] ~= nil
end

function Guides.Count()
	return count
end

function Guides.PackOf(id)
	if type(id) ~= "string" then return nil end
	return holder[id]
end

local FILTER_KEYS = { pack = true, mode = true, faction = true, expansion = true, zoneId = true, achievementId = true, chapterKey = true }

function Guides.List(filter)
	if filter ~= nil and filter ~= false and type(filter) ~= "table" then return nil, "filter must be a table or nil" end
	filter = filter or {}
	for key in pairs(filter) do
		if not FILTER_KEYS[key] then return nil, "unknown filter key " .. V.show(key) end
	end
	local all = ids()
	local out = {}
	for i = 1, #all do
		local id = all[i]
		local def = guides[id]
		local ok = true
		if filter.pack ~= nil and holder[id] ~= filter.pack then ok = false end
		if ok and filter.mode ~= nil and not modeSet(def)[filter.mode] then ok = false end
		if ok and filter.faction ~= nil and def.faction ~= nil and def.faction ~= filter.faction then ok = false end
		if ok and filter.expansion ~= nil and def.expansion ~= filter.expansion then ok = false end
		if ok and filter.zoneId ~= nil and def.zoneId ~= filter.zoneId then ok = false end
		if ok and filter.achievementId ~= nil and not contains(def.achievementIds, filter.achievementId) then ok = false end
		if ok and filter.chapterKey ~= nil and def.chapterKey ~= filter.chapterKey then ok = false end
		if ok then out[#out + 1] = id end
	end
	return out
end

-- Returns the step and its index; a string selects by step key.
function Guides.Step(id, keyOrIndex)
	local def = type(id) == "string" and guides[id] or nil
	if not def then return nil end
	local index = keyOrIndex
	if type(keyOrIndex) == "string" then
		index = stepKeys[id] and stepKeys[id][keyOrIndex]
	end
	if type(index) ~= "number" then return nil end
	local step = def.steps[index]
	if not step then return nil end
	return step, index
end

local function entryLess(a, b)
	if a.guide ~= b.guide then return V.ordinal(a.guide, b.guide) < 0 end
	if a.step ~= b.step then return a.step < b.step end
	return a.goal < b.goal
end

-- Copies, sorted by guide id, step, goal.
function Guides.QuestIndex(questId)
	local list = type(questId) == "number" and questIndex[questId] or nil
	local out = {}
	if list then
		for i = 1, #list do
			local e = list[i]
			out[i] = { guide = e.guide, step = e.step, goal = e.goal, t = e.t, stepKey = e.stepKey }
		end
		sort(out, entryLess)
	end
	return out
end

-- The first registered name wins (PACK_CONTRACT 3.7).
function Guides.Name(kind, id)
	local byId = type(kind) == "string" and names[kind] or nil
	local list = byId and byId[id]
	if not list then return nil end
	return list[1].name
end

function Guides.Catalogs()
	local out = {}
	for packId, index in pairs(catalogs) do out[packId] = index end
	return out
end

function Guides.Problems()
	local packs = ns.Packs
	if packs and packs.Problems then return packs.Problems() end
	return {}
end
