-- Loremaster Leveling Guides packs: the guide grammar tables (PACK_CONTRACT 3 and 4): goal
-- verbs with their required and optional keys, the key kinds the validator
-- checks, and the upstream keys that are excluded in PACK_API 1. Data only.
--
--   Packs._Grammar.VERBS[verb] = { req = {key...}, opt = {key...}, allowed = { [key] = true } }
--   Packs._Grammar.VERB_LIST   sorted verb names
--   Packs._Grammar.KIND[key]   how a goal key is checked (see Validate.lua)
--   Packs._Grammar.EXCLUDED_*  excluded keys (error T04) by level
--   Packs._Grammar.KNOWN_GUIDE / KNOWN_STEP / KNOWN_GOAL  keys that are not unknown (T03)

local ns = _G.LoremasterLevelingGuides
local Packs = ns.Packs

local G = {}
Packs._Grammar = G

local function words(text)
	local out = {}
	for word in text:gmatch("%S+") do out[#out + 1] = word end
	return out
end

local function set(list, into)
	into = into or {}
	for i = 1, #list do into[list[i]] = true end
	return into
end

-- Keys any verb may carry (PACK_CONTRACT 3.4).
G.COMMON = set(words("t text note optional only escort key wp unmapped"))

G.VERBS = {}
G.VERB_LIST = {}

local function verb(name, req, opt)
	local spec = { req = words(req), opt = words(opt) }
	spec.allowed = set(spec.req, set(spec.opt, set(words("t text note optional only escort key wp unmapped"))))
	G.VERBS[name] = spec
	G.VERB_LIST[#G.VERB_LIST + 1] = name
end

verb("accept", "quest title", "npc npcName object objName item itemName requires minLevel qlvl crumbs closedBy map x y r")
verb("turnin", "quest title", "npc npcName object objName map x y r")
verb("complete", "quest title", "objs map x y r spots")
verb("goto", "map x y", "text r area spots")
verb("kill", "target", "quest oi count npc title map x y r spots")
verb("collect", "item itemName", "quest oi count npc npcName title map x y r spots")
verb("talk", "npc npcName", "quest oi map x y r")
verb("interact", "object objName", "quest oi title map x y r spots")
verb("use", "item itemName", "quest oi title map x y r")
verb("enter", "location", "area map x y")
verb("hearth", "location", "area")
verb("sethome", "location", "area npc npcName map x y")
verb("getfp", "location", "node area npc npcName map x y")
verb("fly", "location", "area")
verb("cast", "spell spellName", "map x y")
verb("die", "location map x y", "")
verb("level", "level", "text")
verb("wait", "seconds", "text")
verb("note", "text", "")
verb("task", "text", "map x y r key")
verb("achieve", "achievement achievementName", "criteriaId")
table.sort(G.VERB_LIST)

-- Verbs that take the quest-objective link (quest + oi) and are manual without it (T07).
G.OBJECTIVE_VERBS = set(words("kill collect talk interact use"))
G.QUEST_VERBS = set(words("accept turnin complete"))
G.AREA_VERBS = set(words("goto enter hearth sethome getfp fly"))
G.NODE_VERBS = set(words("getfp"))

-- How a goal key is checked. id = positive integer; str = displayed string; see Validate.lua.
G.KIND = {
	quest = "id", npc = "id", object = "id", item = "id", spell = "id", area = "id", node = "id",
	achievement = "id", criteriaId = "id",
	map = "map", x = "coord", y = "coord", r = "radius",
	oi = "oi", count = "count", level = "level", seconds = "seconds", minLevel = "level", qlvl = "number",
	title = "str", npcName = "str", objName = "str", itemName = "str", spellName = "str",
	location = "str", achievementName = "str", target = "str", text = "str", note = "str",
	requires = "requires", crumbs = "idset", closedBy = "idset", objs = "objs", spots = "spots",
	optional = "true", escort = "true", only = "only", key = "slug", wp = "wp", unmapped = "unmapped",
}

-- Keys whose absence of a table or wrong basic type is a type error, by kind.
G.BASIC = {
	id = "number", map = "number", coord = "number", radius = "number", oi = "number", count = "number",
	level = "number", seconds = "number", number = "number",
	str = "string", slug = "string", wp = "string",
	requires = "table", idset = "table", objs = "table", spots = "table", only = "table", unmapped = "table",
	["true"] = "boolean",
}

-- Excluded upstream keys (PACK_CONTRACT 3.2, 3.3, 3.4): error T04.
G.EXCLUDED_GUIDE = set(words([[nextChoices next category kind dungeon skillLines sections folder keywords
collects reward why pros cons names written factionLevels nextWhen legs legsGrid fresh group author version
stepsSrc stepCount groupQuests]]))
G.EXCLUDED_STEP = set(words("label along skipto via keep image section"))
G.EXCLUDED_GOAL = set(words([[z f candidates gather fromNpcs npcFaction lure logLine carriedTo limit rewards
direct repeatable endNpcs xp pre preAll preTitles parent profLine profName profRank group escortSecs
escortFail frac grind criteria spotsPacked lvl spread]]))
G.EXCLUDED_SPOT = set(words("z lvl"))

-- `from*` and `startItem*` are prefix families (3.4).
function G.IsExcludedGoalKey(key)
	if G.EXCLUDED_GOAL[key] then return true end
	if key == "from" or key:match("^from%u") then return true end
	if key:match("^startItem") then return true end
	return false
end

G.KNOWN_GUIDE = set(words([[id pack title steps modes mode faction races classes minLevel maxLevel zoneId zoneName
pitch expansion chapterKey achievementIds criteriaIds eligibility credit skip optionalGroups entry exit coverage
reviews provenance unmapped build]]))
G.KNOWN_STEP = set(words("key goals title note only when credits creditSkip connector optionalGroup chapterKey"))
G.KNOWN_GOAL = set(G.KNOWN_GOAL or {})
for key in pairs(G.KIND) do G.KNOWN_GOAL[key] = true end
G.KNOWN_GOAL.t = true
G.KNOWN_SPOT = set(words("x y r n alt"))

G.KNOWN_PACK = set(words([[addon id packApi dataSchema version title gameBuild status author website source notes
license interface gameBuildStatus locale coverage generator]]))
G.KNOWN_CATALOG = set(words("catalogSchema gameBuild generated guides chapters routes zones achievements entries"))
