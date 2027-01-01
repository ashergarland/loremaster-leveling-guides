-- Loremaster Leveling Guides catalog: merged pack catalogs, search, tree, eligibility and completion
-- indicators (PACK_CONTRACT 6.4, 6.5). Personal progress and official credit are separate. Packs,
-- Guides, Engine, QuestState and Warband are read at call time (PACK_CONTRACT 7.1).
--
--   Catalog.Search(query, filter) -> { result... }     Catalog.Tree(filter?) -> table
--   Catalog.Get(kind, id)         Catalog.Entries(filter)
--   Catalog.Indicators(guideId, mode) -> { eligibility, reasons, completion, coverage, marker, verified }
-- Helpers: Routes, Guides, Eligibility(record), Matches(guideId), Badge(coverage),
--   Progress(kind, id, mode), Player(), Fold(text), Refresh().

local _, ns = ...
local Api = ns.Api

local Catalog = ns.NewModule("Catalog")
ns.Catalog = Catalog

Catalog.CONSTANTS = {
	DRAFT_MARKER = "draft: unverified",
	BADGES = { unmapped = "unmapped", draft = "draft", validated = "validated", playtested = "playtested" },
	VERIFIED = { validated = true, playtested = true },
	MODES = { leveling = true, loremaster = true },
	ENABLED_EXPANSIONS = { cataclysm = true },
	-- Private runtime approvals only. Neither draft coverage nor an entry in
	-- Chromie's menu opts a pack in. See Coordinator/README.md.
	CAMPAIGNS = {},
	CARDS = {
		{ id = "burning-crusade", title = "The Burning Crusade",
			description = "Cross the Dark Portal and battle the Burning Legion across Outland." },
		{ id = "wrath-of-the-lich-king", title = "Wrath of the Lich King",
			description = "Land on the shores of Northrend and push through the Scourge toward Icecrown." },
		{ id = "mists-of-pandaria", title = "Mists of Pandaria",
			description = "Enter the Jade Forest and uncover the ancient fears stirred by war." },
		{ id = "warlords-of-draenor", title = "Warlords of Draenor",
			description = "Build a foothold on Draenor and rally its clans against the Iron Horde." },
		{ id = "legion", title = "Legion",
			description = "Rally your class order and fight the Legion across the Broken Isles." },
		{ id = "battle-for-azeroth", title = "Battle for Azeroth",
			description = "Seek naval allies in Kul Tiras and Zandalar as war returns to Azeroth." },
		{ id = "shadowlands", title = "Shadowlands",
			description = "Answer A Chilling Summons at level 50 and enter the Maw." },
		{ id = "dragonflight", title = "Dragonflight",
			description = "Soar over the Dragon Isles and help the dragonflights reclaim their home." },
		{ id = "the-war-within", title = "The War Within",
			description = "Delve beneath Khaz Algar, from Hallowfall's light to the nerubian depths." },
		{ id = "midnight", title = "Midnight",
			description = "Defend the Sunwell as the Void closes in on the spires of Silvermoon." },
	},
	OTHER_EXPANSION = "Other",
	ROOT_ACHIEVEMENT = 4875,
	MAX_TREE_DEPTH = 6,
	-- Chromie Time option ids by expansion slug (owner capture 2026-12-19, build 12.1.7.71586). The
	-- fallback when a pack entry omits chromie.optionId; an explicit entry optionId wins.
	CHROMIE_OPTION_IDS = {
		cataclysm = 5, ["burning-crusade"] = 6, ["wrath-of-the-lich-king"] = 7, ["mists-of-pandaria"] = 8,
		["warlords-of-draenor"] = 9, legion = 10, shadowlands = 14, ["battle-for-azeroth"] = 15, dragonflight = 16,
	},
	-- Exile's Reach: Chromie Time stays locked until the whole campaign is complete (CONTRACTS 10).
	EXILES_REACH_CAMPAIGN = 212,
	CAPITAL_MAPS = { Alliance = 84, Horde = 85 },
	-- ATT starter/exiles-reach, 12.1.7.71586 ship observation and QuestPOI,
	-- and the matching starter entries. Departure is NOT a campaign terminal.
	EXILES_REACH = {
		Alliance = { first = 56775, ship = 1726, departure = 55991, welcome = 59583, capital = "Stormwind",
			shores = { 87547, 87555, 87562 } },
		Horde = { first = 59926, ship = 1727, departure = 59985, welcome = 60343, capital = "Orgrimmar",
			shores = { 90840, 90842, 90843 } },
	},
	-- Existing Mount Hyjal chapter (ach-4870-crit-39566): each capital
	-- breadcrumb leads to As Hyjal Burns, then Protect the World Tree.
	HYJAL_START = { Horde = 27721, Alliance = 27726, ride = 25316, first = 25317, map = 198 },
	-- Older packs selected the lowest waypoint ID, not the public board.
	HYJAL_BOARDS = {
		Horde = { name = "Warchief's Command Board", district = "Valley of Strength, Orgrimmar",
			action = "Mount Hyjal: Choose \"Stop the Firelord\"",
			legacy = "wp:12430357494453", map = 85, x = 49.8, y = 76.4 },
		Alliance = { name = "Hero's Call Board", district = "Trade District, Stormwind",
			legacy = "wp:41667433133788", map = 84, x = 63.1, y = 71.4 },
	},
	CHROMIE_TEXT = {
		campaign = "Finish Exile's Reach first",
		notYet = "Chromie Time is not available yet",
		unchecked = "Chromie availability could not be checked",
		wrong = "Switch timelines at Chromie",
		active = "Cataclysm is already active",
	},
}
local K = Catalog.CONSTANTS

-- Private campaign bindings. The installed pack must still supply the
-- complete, matching itinerary and its exact last personal turn-in.
do
	local pack = "llg-official-guides/"
	local connector = pack .. "connector/"
	local function bind(slug, faction, name, landing, last, quest)
		local list = K.CAMPAIGNS[slug] or {}
		K.CAMPAIGNS[slug] = list
		local binding = { route = "route:" .. name .. "-leveling", travel = landing and connector .. landing,
			complete = { guide = pack .. last, quest = quest } }
		list[faction] = binding
		return binding
	end
	for _, faction in ipairs({ "Alliance", "Horde" }) do
		local side, a = faction:lower(), faction == "Alliance"
		local city = K.CAPITAL_MAPS[faction]
		bind("burning-crusade", faction, "outland-" .. side, "outland-chromie-" .. side,
			"connector/outland-shadowmoon-" .. side, 10588)
		local north = bind("wrath-of-the-lich-king", faction, "northrend-" .. side,
			"northrend-borean-" .. side .. "-approach", "connector/northrend-icecrown-" .. side, a and 13403 or 13364)
		north.chromie = connector .. "northrend-chromie-" .. side
		local jade = bind("mists-of-pandaria", faction, "pandaria-" .. side,
			"pandaria-jade-" .. side .. "-approach", "ach-6540-crit-20435", 31354)
		jade.chromie = connector .. "pandaria-chromie-" .. side
		jade.introduction = a and { { quest = 29548, map = city } }
			or { { quest = 31853, map = city }, { quest = 29690, map = 1 } }
		local portal = bind("warlords-of-draenor", faction, "draenor-" .. side, "draenor-landing",
			"connector/draenor-justice-" .. side .. (a and "-part-35062" or "-part-35098"), a and 35169 or 35171)
		portal.chromie = connector .. "draenor-chromie-" .. side
		portal.introduction = { { quest = 34398, logOnly = true } }
		local legion = bind("legion", faction, "legion-" .. side .. "-general", nil, "ach-11124-crit-31369", 43568)
		legion.chromie, legion.handoff = connector .. "legion-chromie-" .. side, 39718
		local bfa = bind("battle-for-azeroth", faction, a and "bfa-alliance" or "bfa-horde-paku", "bfa-landing-" .. side,
			a and "ach-12496-crit-40162" or "ach-12478-crit-40024", a and 49831 or 50702)
		bfa.chromie = connector .. "bfa-chromie-" .. side
		bind("shadowlands", faction, "shadowlands-" .. side, "shadowlands-frozen-throne", "ach-13878-crit-46337", 58086)
		local dragon = bind("dragonflight", faction, "dragonflight-" .. side,
			"dragonflight-" .. side .. "-shore", "ach-16405-crit-55232", 66011)
		dragon.chromie = connector .. "dragonflight-chromie-" .. side
		local ids = a and { 65436, 66577, 65101, 66589, 72240, 66596, 67700 }
			or { 65435, 65437, 65613, 65443, 72256, 65439, 65444 }
		dragon.port = { guide = connector .. "dragonflight-" .. side .. "-port", map = a and 84 or 1,
			after = ids[5], dracthyrQuest = ids[3] }
		dragon.introduction = {}
		for i, id in ipairs(ids) do
			dragon.introduction[i] = { quest = id, map = i <= 5 and city or dragon.port.map }
		end
	end
end

-- A runtime choice, not an authored guide or a claim about pack coverage.
Catalog.LiveRoute = { id = "route:live-starter", mode = "leveling", title = "Follow starter quest log (live)" }
Catalog.LiveEntry = { id = "entry:live-starter", mode = "leveling", kind = "start", title = Catalog.LiveRoute.title,
	routes = { Catalog.LiveRoute.id }, coverage = "draft" }

------------------------------------------------------------------------------
-- Text helpers
------------------------------------------------------------------------------

-- UTF-8 two-byte Latin-1 / Latin Extended-A letters folded to ASCII.
local FOLD = {}
do
	local function add(chars, to) for ch in chars:gmatch("[%z\1-\127\194-\244][\128-\191]*") do FOLD[ch] = to end end
	add("àáâãäåāăą", "a") add("ÀÁÂÃÄÅĀĂĄ", "a") add("çćĉċč", "c") add("ÇĆĈĊČ", "c")
	add("ďđ", "d") add("ĎĐ", "d") add("èéêëēĕėęě", "e") add("ÈÉÊËĒĔĖĘĚ", "e")
	add("ĝğġģ", "g") add("ĜĞĠĢ", "g") add("ĥħ", "h") add("ìíîïĩīĭįı", "i") add("ÌÍÎÏĨĪĬĮİ", "i")
	add("ĵ", "j") add("ķ", "k") add("ĺļľŀł", "l") add("ĹĻĽĿŁ", "l") add("ñńņňŉ", "n") add("ÑŃŅŇ", "n")
	add("òóôõöøōŏő", "o") add("ÒÓÔÕÖØŌŎŐ", "o") add("ŕŗř", "r") add("ŔŖŘ", "r")
	add("śŝşš", "s") add("ŚŜŞŠ", "s") add("ţťŧ", "t") add("ŢŤŦ", "t")
	add("ùúûüũūŭůűų", "u") add("ÙÚÛÜŨŪŬŮŰŲ", "u") add("ŵ", "w") add("ýÿŷ", "y") add("ÝŶŸ", "y")
	add("źżž", "z") add("ŹŻŽ", "z")
	FOLD["ß"] = "ss" FOLD["æ"] = "ae" FOLD["Æ"] = "ae" FOLD["œ"] = "oe" FOLD["Œ"] = "oe"
end

local function fold(text)
	if type(text) ~= "string" then return "" end
	text = text:gsub("[\194-\197][\128-\191]", function(ch) return FOLD[ch] end)
	return text:lower()
end
Catalog.Fold = fold

local function covState(c)
	if type(c) == "table" then c = c.state end
	if type(c) ~= "string" then return "unmapped" end
	return c
end

local function numId(v)
	if type(v) == "number" then return v end
	if type(v) == "string" then return tonumber(v:match("(%d+)$")) end
	return nil
end

local function prettySlug(slug)
	if type(slug) ~= "string" or slug == "" then return K.OTHER_EXPANSION end
	return (slug:gsub("%-", " "):gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

------------------------------------------------------------------------------
-- Merged index (lazy; rebuilt after PACKS_CHANGED)
------------------------------------------------------------------------------

local index, dirty = nil, true

local function catalogs()
	local out = {}
	local guides, packs = ns.Guides, ns.Packs
	if guides and guides.Catalogs then
		local ok, all = pcall(guides.Catalogs)
		if ok and type(all) == "table" then
			for packId, cat in pairs(all) do if type(cat) == "table" then out[#out + 1] = { pack = packId, cat = cat } end end
		end
	end
	if #out == 0 and packs and packs.List and packs.GetCatalog then
		local ok, list = pcall(packs.List)
		if ok and type(list) == "table" then
			for _, p in ipairs(list) do
				local okc, cat = pcall(packs.GetCatalog, p.id)
				if okc and type(cat) == "table" then out[#out + 1] = { pack = p.id, cat = cat } end
			end
		end
	end
	table.sort(out, function(a, b) return tostring(a.pack) < tostring(b.pack) end)
	return out
end

local function build()
	local ix = { guides = {}, guideOrder = {}, chapters = {}, chapterOrder = {}, routes = {}, routeOrder = {}, zones = {}, zoneOrder = {},
		achievements = {}, achOrder = {}, entries = {}, entryOrder = {}, chapterOfGuide = {}, childAch = {},
		owners = {}, campaigns = {} }
	for _, item in ipairs(catalogs()) do
		local cat = item.cat
		for _, records in ipairs({ cat.entries or {}, cat.routes or {}, cat.guides or {} }) do
			for _, record in ipairs(records) do
				if type(record) == "table" and type(record.id) == "string" then
					ix.owners[record.id] = ix.owners[record.id] == nil and item.pack or false
				end
			end
		end
		for _, g in ipairs(cat.guides or {}) do
			if type(g) == "table" and type(g.id) == "string" and not ix.guides[g.id] then ix.guides[g.id] = g ix.guideOrder[#ix.guideOrder + 1] = g.id end
		end
		for _, c in ipairs(cat.chapters or {}) do
			if type(c) == "table" and type(c.id) == "string" and not ix.chapters[c.id] then
				ix.chapters[c.id] = c ix.chapterOrder[#ix.chapterOrder + 1] = c.id
				if c.guide then ix.chapterOfGuide[c.guide] = ix.chapterOfGuide[c.guide] or c end
			end
		end
		for _, r in ipairs(cat.routes or {}) do
			if type(r) == "table" and type(r.id) == "string" and not ix.routes[r.id] then ix.routes[r.id] = r ix.routeOrder[#ix.routeOrder + 1] = r.id end
		end
		for _, z in ipairs(cat.zones or {}) do
			local key = z and (z.uiMapId or numId(z.id))
			if type(z) == "table" and key and not ix.zones[key] then ix.zones[key] = z ix.zoneOrder[#ix.zoneOrder + 1] = key end
		end
		for _, a in ipairs(cat.achievements or {}) do
			if type(a) == "table" and a.achievementId and not ix.achievements[a.achievementId] then
				ix.achievements[a.achievementId] = a ix.achOrder[#ix.achOrder + 1] = a.achievementId
				for _, crit in ipairs(a.criteria or {}) do
					if type(crit) == "table" and crit.type == 8 and crit.assetId then ix.childAch[crit.assetId] = true end
				end
			end
		end
		for _, e in ipairs(cat.entries or {}) do
			if type(e) == "table" and type(e.id) == "string" and not ix.entries[e.id] then ix.entries[e.id] = e ix.entryOrder[#ix.entryOrder + 1] = e.id end
		end
	end
	return ix
end

local function ix()
	if dirty or not index then index = build() dirty = false end
	return index
end

function Catalog.Refresh() dirty = true end
if ns.On and ns.MSG then ns.On(ns.MSG.PACKS_CHANGED, Catalog.Refresh, Catalog) end

------------------------------------------------------------------------------
-- Records
------------------------------------------------------------------------------

local function guideDef(id)
	local guides = ns.Guides
	if guides and guides.Get then
		local ok, def = pcall(guides.Get, id)
		if ok and type(def) == "table" then return def end
	end
	return nil
end

local function expansionOf(record, zone)
	if record and record.expansion then return record.expansion end
	return zone and zone.expansion or nil
end

local function zoneOf(i, id)
	if id == nil then return nil end
	return i.zones[numId(id) or id]
end

function Catalog.Get(kind, id)
	local i = ix()
	if kind == "route" and id == Catalog.LiveRoute.id then return Catalog.LiveRoute end
	if kind == "entry" and id == Catalog.LiveEntry.id then return Catalog.LiveEntry end
	if kind == "guide" then return i.guides[id]
	elseif kind == "chapter" then return i.chapters[id]
	elseif kind == "route" then return i.routes[id]
	elseif kind == "entry" then return i.entries[id]
	elseif kind == "zone" then return zoneOf(i, id)
	elseif kind == "achievement" then return i.achievements[numId(id) or id] end
	return nil
end

local function matchesFilter(rec, filter, kind)
	if type(filter) ~= "table" then return true end
	if filter.kind and filter.kind ~= kind then return false end
	if filter.mode then
		if rec.modes then
			local ok = false
			for _, m in ipairs(rec.modes) do if m == filter.mode then ok = true end end
			if not ok then return false end
		elseif rec.mode and rec.mode ~= filter.mode then return false end
	end
	if filter.faction and rec.faction and rec.faction ~= "both" and rec.faction ~= filter.faction then return false end
	if filter.expansion and rec.expansion and rec.expansion ~= filter.expansion then return false end
	if filter.zoneId and rec.zoneId and numId(rec.zoneId) ~= numId(filter.zoneId) then return false end
	if filter.coverage and covState(rec.coverage) ~= filter.coverage then return false end
	return true
end

function Catalog.Entries(filter, authoredOnly)
	local i, out = ix(), {}
	if not authoredOnly and matchesFilter(Catalog.LiveEntry, filter, "start") and Catalog.LiveStarter() then
		out[#out + 1] = Catalog.LiveEntry
	end
	for _, id in ipairs(i.entryOrder) do
		local e = i.entries[id]
		if matchesFilter(e, filter, e.kind) then out[#out + 1] = e end
	end
	return out
end

function Catalog.Routes(filter)
	local i, out = ix(), {}
	for _, id in ipairs(i.routeOrder) do
		local r = i.routes[id]
		if matchesFilter(r, filter, "route") then out[#out + 1] = r end
	end
	return out
end

function Catalog.Guides(filter)
	local i, out = ix(), {}
	for _, id in ipairs(i.guideOrder) do
		local g = i.guides[id]
		if matchesFilter(g, filter, "guide") then out[#out + 1] = g end
	end
	return out
end

function Catalog.Badge(coverage)
	return K.BADGES[covState(coverage)] or K.BADGES.unmapped
end

function Catalog.Startable(expansion, coverage)
	if covState(coverage) == "unmapped" then return false, "unmapped" end
	if not K.ENABLED_EXPANSIONS[expansion or ""] and not Catalog.Campaign(expansion, Catalog.Player().faction) then
		return false, "not available yet"
	end
	return true
end

------------------------------------------------------------------------------
-- Player and inputs (three-valued: nil is unknown)
------------------------------------------------------------------------------

function Catalog.Player()
	local compat = ns.Compat
	if compat and compat.GetPlayerInfo then
		local ok, info = pcall(compat.GetPlayerInfo)
		if ok and type(info) == "table" then return info end
	end
	return {}
end

local function tri(v)
	if type(v) == "boolean" and not Api.IsSecret(v) then return v end
	return nil
end

local function readFlag(fn, ...)
	if not fn then return nil end
	local ok, v = pcall(fn, ...)
	if ok then return tri(v) end
end

local function questActive(q)
	return readFlag(ns.QuestState and ns.QuestState.IsOnQuest or ns.Compat and ns.Compat.IsOnQuest, q)
end

local function questDone(q)
	local qs, wb = ns.QuestState, ns.Warband
	local done
	if qs and qs.IsCompleted then done = readFlag(qs.IsCompleted, q)
	else done = readFlag(wb and wb.QuestCompleted, q, "character") end
	if done and questActive(q) then return nil end -- conflicting live flags
	return done
end

local function triAll(list, n)
	local unknown = false
	for i = 1, n do local v = list[i]
		if v == false then return false end
		if v == nil then unknown = true end
	end
	if unknown then return nil end
	return true
end

local function triAny(list, n)
	local unknown = false
	for i = 1, n do local v = list[i]
		if v == true then return true end
		if v == nil then unknown = true end
	end
	if unknown then return nil end
	return false
end

-- requires expression (4.3). Returns true/false/nil and appends reasons for non-true leaves.
local function evalRequires(req, player, reasons)
	if type(req) ~= "table" then return nil end
	if req.all then
		local vals = {}
		for k, sub in ipairs(req.all) do vals[k] = evalRequires(sub, player, reasons) end
		return triAll(vals, #req.all)
	elseif req.any then
		local vals, mine = {}, {}
		for k, sub in ipairs(req.any) do vals[k] = evalRequires(sub, player, mine) end
		local v = triAny(vals, #req.any)
		if v ~= true then for _, r in ipairs(mine) do reasons[#reasons + 1] = r end end
		return v
	elseif req.quest then
		local v
		if req.state == "active" then v = questActive(req.quest)
		elseif req.state == "completedOrActive" then v = triAny({ questDone(req.quest), questActive(req.quest) }, 2)
		else v = questDone(req.quest) end
		if v ~= true then
			reasons[#reasons + 1] = { state = v == false and "unmet" or "unknown", text = "quest " .. tostring(req.quest), requirement = req }
		end
		return v
	elseif req.level then
		local v
		if type(player.level) == "number" then v = player.level >= req.level end
		if v ~= true then reasons[#reasons + 1] = { state = v == false and "unmet" or "unknown", text = "level " .. tostring(req.level) } end
		return v
	elseif req.reputation then
		local v = ns.Compat.MeetsReputation(req.reputation, req.minimum, req.below)
		if v ~= true then
			reasons[#reasons + 1] = { state = v == false and "unmet" or "unknown", text = ns.Engine.ReputationLabel(req) }
		end
		return v
	elseif req.achievement then
		local v
		local wb = ns.Warband
		if wb and wb.AchievementCompleted then
			local ok, done = pcall(wb.AchievementCompleted, req.achievement)
			if ok then v = tri(done) end
		end
		if v ~= true then reasons[#reasons + 1] = { state = v == false and "unmet" or "unknown", text = "achievement " .. tostring(req.achievement) } end
		return v
	end
	reasons[#reasons + 1] = { state = "unknown", text = req.unmapped or "unverified" }
	return nil
end

local function hasValue(list, value)
	if not list then return false end
	for _, v in ipairs(list) do if v == value then return true end end
	return false
end

-- Identity (faction, races, classes). Engine.GuideMatches when present, else local.
local function identity(def, rec, player)
	local engine = ns.Engine
	if engine and engine.GuideMatches and def then
		local ok, v = pcall(engine.GuideMatches, def, player)
		if ok and (v == true or v == false) then return v end
		if ok and v == "unknown" then return nil end
	end
	local src = def or rec or {}
	local results = {}
	local faction = src.faction or (rec and rec.faction)
	if faction and faction ~= "both" then
		if player.faction == nil then results[#results + 1] = nil
		elseif player.faction == "Neutral" then results[#results + 1] = false
		else results[#results + 1] = player.faction == faction end
		if player.faction == nil then return nil end
	end
	if type(src.races) == "table" and #src.races > 0 then
		if player.race == nil then return nil end
		results[#results + 1] = hasValue(src.races, player.race)
	end
	if type(src.classes) == "table" and #src.classes > 0 then
		if player.class == nil then return nil end
		results[#results + 1] = hasValue(src.classes, player.class)
	end
	for _, v in ipairs(results) do if v == false then return false end end
	return true
end

function Catalog.Matches(guideId)
	local i = ix()
	return identity(guideDef(guideId), i.guides[guideId], Catalog.Player())
end

local function readBoolean(name, ...)
	local ok, ret = Api.Call(name, ...)
	if not ok or type(ret) ~= "boolean" or Api.IsSecret(ret) then return nil end
	return ret
end

-- true / false / nil: Exile's Reach (campaign 212) is listed as available, so still in progress.
-- C_CampaignInfo names are UNVERIFIED (read the way the recorder reads them); nil when unreadable.
function Catalog.ExilesReachInProgress()
	local ok, list = Api.Call("C_CampaignInfo.GetAvailableCampaigns")
	if not ok or type(list) ~= "table" or Api.IsSecret(list) then return nil end
	local unknown
	for _, v in pairs(list) do
		local id = Api.Safe(v)
		if type(id) == "table" then
			id = rawget(v, "campaignID")
			if not Api.IsSecret(id) and id == nil then id = rawget(v, "id") end
		end
		if type(id) ~= "number" or Api.IsSecret(id) or id <= 0 or id ~= math.floor(id) then unknown = true
		elseif id == K.EXILES_REACH_CAMPAIGN then return true end
	end
	if unknown then return nil end
	return false
end

-- The pack's completedOrActive predicate is a resume gate. Only the actual
-- faction opener can also be picked up on a fresh, live island campaign.
local function islandPickup(start, player)
	return (player.mapId == 1409 or player.mapId == start.ship)
		and Catalog.ExilesReachInProgress() == true
		and questDone(start.first) == false and questActive(start.first) == false
		and questDone(start.departure) == false and questActive(start.departure) == false
end

function Catalog.ExilesStart(record)
	if not record then return end
	local start = K.EXILES_REACH[record.faction]
	if not start then return end
	local prefix = record.kind == "start" and "entry:" or record.mode == "leveling" and "route:"
	if not prefix then return end
	if record.id == prefix .. "start-exiles-reach-" .. record.faction:lower() then return start, "island" end
	if record.id == prefix .. "start-exiles-reach-" .. start.capital:lower() then return start, "welcome" end
end

-- Only a selected leveling route may use this transition. A readable list
-- without 212 removes a veto; the destination still needs live Chromie access.
function Catalog.ExilesExit(start)
	if questDone(start.departure) ~= true or questActive(start.departure) ~= false then
		return nil, "Check Exile's Reach departure"
	end
	local active = questActive(start.welcome)
	if active == nil then return nil, "Check the capital quest log" end
	if active then return "welcome" end
	local campaign = Catalog.ExilesReachInProgress()
	if campaign == nil then return nil, "Check Exile's Reach campaign status" end
	if campaign then return nil, K.CHROMIE_TEXT.campaign end
	return "chromie"
end

-- Retail 12.1.7.71586. Map/quest anchors: data/retail/att/derived (ATT
-- 133781b3dff337d43496b5ae66157b48e6698c71, MIT, data/retail/att/NOTICE.md);
-- race/class context: docs/retail/research/FACTS.md §2 and PACK_CONTRACT §3.6.
-- Source-reported, not playtested. These are recognition sets, not ordered
-- paths. An outbound quest alone never proves arrival or Chromie access.
local racial = {
	Orc = { maps = {461, 1}, quests = {25152, 25126, 25127, 25128, 25129, 25130, 25131, 25132, 25135, 25136, 25172}, exit = {25133} },
	Troll = { maps = {463, 1}, quests = {24607, 24750, 24758, 24764, 24770, 24776, 24782, 26272, 31159, 24814}, exit = {25073} },
	Tauren = { maps = {462, 7}, quests = {14449, 14452, 24852, 14458, 24861, 23733}, exit = {24215} },
	Scourge = { maps = {465, 18}, quests = {24959, 28608, 26799, 24960, 24961, 24970, 24971}, exit = {24972} },
	BloodElf = { maps = {467, 94}, quests = {8325, 8326, 8327, 8334, 8335, 8347, 9704, 9705}, exit = {8350} },
	Goblin = { maps = {194, 195, 196, 197, 174, 175, 176, 177, 178}, quests = {14138, 26711, 26712, 14109, 14110, 14113, 14153, 28414, 24520, 14070, 14115, 14116, 14239, 14474, 25202, 25244, 25266}, exit = {25267, 25275} },
	Human = { maps = {425, 37}, quests = {28757, 28762, 28763, 28764, 28765, 28766, 28767, 29078, 31139, 26389, 26390}, exit = {54} },
	Dwarf = { maps = {427, 27}, quests = {182, 218}, exit = {26380} },
	Gnome = { maps = {30, 469, 27}, quests = {27670, 28167, 27671, 28169, 27635, 27674, 26364}, exit = {26373} },
	NightElf = { maps = {460, 57}, quests = {28713, 28714, 28723, 28728, 28729, 28730, 28731}, exit = {14039} },
	Draenei = { maps = {468, 97}, quests = {9279, 9280, 9283, 9293, 9311, 9312}, exit = {9313} },
	Worgen = { maps = {202, 179}, quests = {14078, 14091, 14093, 14094, 24930, 24904}, exit = {26706, 28517} },
	Pandaren = { maps = {378}, quests = {30027, 30033, 30034, 30035, 30036, 30037, 30038, 29406, 29800, 31450},
		Alliance = {31450, 30987}, Horde = {31450, 31012, 31013} },
	Dracthyr = { maps = {2118, 2109, 2110, 2111}, quests = {64863, 64865, 64866, 65100},
		Alliance = {65100, 65286, 66513, 66577, 65101, 72240}, Horde = {65100, 66237, 66534, 65437, 65613, 72256} },
}
local ebon = { maps = {124}, quests = {12593, 13165, 13166}, Alliance = {13188}, Horde = {13189} }
local icecrown = { maps = {1602}, quests = {58877, 58989}, Alliance = {58902}, Horde = {58903} }
local mardum = { maps = {672, 673, 674, 675, 677, 678, 679}, quests = {40077, 40378, 38729, 38672, 40373},
	Alliance = {39689}, Horde = {39690} }
local races = {
	Alliance = {"Human", "Dwarf", "Gnome", "NightElf", "Draenei", "Worgen"},
	Horde = {"Orc", "Troll", "Tauren", "Scourge", "BloodElf", "Goblin"},
}
local allied = {
	Alliance = {"VoidElf", "LightforgedDraenei", "DarkIronDwarf", "KulTiran", "Mechagnome"},
	Horde = {"Nightborne", "HighmountainTauren", "MagharOrc", "ZandalariTroll", "Vulpera"},
}
local capitals = K.CAPITAL_MAPS
local sharedOrigins = { Earthen = 2322, Haranir = 2413, Dracthyr = 2373 }
-- These parent maps also contain ordinary non-starter play.
local openZones = { [1] = true, [7] = true, [18] = true, [27] = true, [37] = true, [57] = true, [94] = true, [97] = true }

local function starterProfile(p)
	if not p.class or not p.race or not p.level or not p.mapId then return end
	local core, ally = hasValue(races[p.faction], p.race), hasValue(allied[p.faction], p.race)
	local shared = p.race == "Pandaren" or p.race == "Dracthyr"
	if not core and not ally and not (shared and (capitals[p.faction] or p.faction == "Neutral")) then return end
	if p.class == "DEATHKNIGHT" then
		if core then return ebon end
		if ally or p.race == "Pandaren" and capitals[p.faction] then return icecrown end
	elseif p.class == "DEMONHUNTER" then
		if p.race == "NightElf" or p.race == "BloodElf" then return mardum end
	elseif p.class == "EVOKER" then
		if p.race == "Dracthyr" then return racial.Dracthyr end
	elseif p.race ~= "Dracthyr" then
		-- Short introductions need their own authored quest evidence.
		return racial[p.race]
	end
end

local function questView(id, row, point)
	local ready = readFlag(ns.Compat.ReadyForTurnIn, id)
	local title = ns.Compat.Read.string(rawget(row, "title")) or ("Quest " .. id)
	local instruction = ready and "Turn in this quest" or "Follow the quest tracker"
	if ready == false then
		for _, obj in ipairs(ns.Compat.GetQuestObjectives(id) or {}) do
			if obj.finished == false and obj.text then instruction = obj.text break end
		end
	end
	local text = ready and ("Turn in: " .. title) or (title .. ": " .. instruction)
	if point then text = text .. string.format(" (map %d: %.1f, %.1f)", point.map, point.x, point.y) end
	return { quest = id, ready = ready, waypoint = point, text = text, title = title, instruction = instruction }
end

-- A header, unrelated log row, hidden quest, or stale history bit isn't
-- starter work. For an unlisted quest only follow the player's own tracked
-- quest with a live waypoint in this start. Never set the tracked quest.
local function starterQuest(profile, exit)
	local read = ns.Compat.Read
	local ok, count = Api.Call("C_QuestLog.GetNumQuestLogEntries")
	count = ok and read.integer(count)
	if not count or count > 1000 then return nil, "Check the quest log" end
	local found, tracked = Api.Call("C_SuperTrack.GetSuperTrackedQuestID")
	tracked = found and read.id(tracked)
	local selected
	for i = 1, count do
		local got, row = Api.Call("C_QuestLog.GetInfo", i)
		if not got or Api.IsSecret(row) or type(row) ~= "table" then return nil, "Check the quest log" end
		local header = read.boolean(rawget(row, "isHeader"))
		if header == nil then return nil, "Check the quest log" end
		if not header then
			local id = read.id(rawget(row, "questID"))
			local hidden = rawget(row, "isHidden")
			local campaign = rawget(row, "campaignID")
			if not id or read.id(rawget(row, "questLogIndex")) ~= i or Api.IsSecret(hidden) or Api.IsSecret(campaign) then
				return nil, "Check the quest log"
			end
			if campaign == K.EXILES_REACH_CAMPAIGN then return nil, K.CHROMIE_TEXT.campaign end
			local known = hasValue(profile.quests, id) or hasValue(exit, id)
			if known or not hidden and id == tracked then
				if hidden or questActive(id) ~= true or questDone(id) ~= false then return nil, "Check the quest log" end
				local point = ns.Compat.NextQuestWaypoint(id)
				if known or point and hasValue(profile.maps, point.map) then
					local quest = questView(id, row, point)
					if not selected or id == tracked or selected.quest ~= tracked and quest.ready and not selected.ready then
						selected = quest
					end
				end
			end
		end
	end
	return selected
end

function Catalog.LiveStarter(saved, worldStory)
	local p = Catalog.Player()
	local profile = starterProfile(p)
	if not profile then return nil, "Starter unavailable for this character or phase" end
	local key = p.race .. ":" .. p.class
	if saved and saved ~= key then return nil, "Check starter race and class" end
	local campaign = Catalog.ExilesReachInProgress()
	if campaign ~= false then return nil, campaign and K.CHROMIE_TEXT.campaign or "Check Exile's Reach campaign status" end
	local island = K.EXILES_REACH[p.faction]
	if island and (questActive(island.first) ~= false or questActive(island.welcome) ~= false) then
		return nil, "Check the Exile's Reach introduction"
	end
	local exit = profile.exit or profile[p.faction]
	local ok, quest, why = pcall(starterQuest, profile, exit)
	if not ok or why then return nil, why or "Check the quest log" end
	if not saved and not quest and (not hasValue(profile.maps, p.mapId) or p.level >= 10 and openZones[p.mapId]) then
		return nil, "Check starter location"
	end
	local live = quest or {}
	live.key, live.faction = key, p.faction
	if quest then return live end
	live.text = "Accept a starter quest or track one on your map."
	if p.race == "Goblin" and p.mapId == 194 and questDone(24520) == true and questDone(14070) == true
		and questDone(26712) == false and questDone(26711) == false then
		live.text = "Check your partner at KTC Headquarters for Off to the Bank."
	end
	if not exit then
		live.text = "Finish the introduction and choose your faction in game"
		return live
	end
	for _, id in ipairs(exit) do
		if questDone(id) ~= true or questActive(id) ~= false or readFlag(ns.Compat.ReadyForTurnIn, id) ~= false then
			return live
		end
	end
	if p.mapId ~= capitals[p.faction] then
		live.text = "Finish the introduction and reach " .. K.EXILES_REACH[p.faction].capital
	elseif p.level < 10 then
		live.text = worldStory and "Reach level 10 to start the story" or "Reach level 10 before visiting Chromie"
	elseif worldStory then
		live.exit = true
	else
		local known, current = Api.Call("UnitChromieTimeID", "player")
		if not known or not ns.Compat.Read.integer(current) then live.text = K.CHROMIE_TEXT.unchecked
		else live.exit = true end
	end
	return live
end

-- The 11.2.7 introduction has an alternative landing, not a mandatory
-- detour for every character that finished the island.
function Catalog.ShoresIntro(start)
	if not start or questDone(start.departure) ~= true or questActive(start.departure) ~= false then return false end
	for _, id in ipairs(start.shores) do
		if questActive(id) == true then return true end
	end
	local p = Catalog.Player()
	return p.mapId == 2022 and questDone(start.shores[3]) == false and Catalog.ExilesReachInProgress() == true
end

function Catalog.StarterStage()
	local p, campaign = Catalog.Player(), Catalog.ExilesReachInProgress()
	local start = K.EXILES_REACH[p.faction]
	if start then
		if p.mapId == start.ship or p.mapId == 1409 then return "island" end
		if questActive(start.welcome) == true then
			if Catalog.ShoresIntro(start) then return nil, "Check your active introduction" end
			return "welcome"
		end
		if Catalog.ShoresIntro(start) then return "shores" end
		if campaign then
			if questDone(start.departure) == true then return nil, K.CHROMIE_TEXT.campaign end
			return "island"
		end

	end
	if campaign ~= false then return nil, campaign and K.CHROMIE_TEXT.campaign or "Check Exile's Reach campaign status" end
end

-- Only a matching pack can replace the live fallback.
function Catalog.StarterSegment(slug)
	local route = Catalog.Get("route", "route:" .. slug)
	local entry = Catalog.Get("entry", "entry:" .. slug)
	if not (route and entry and entry.kind == "start" and route.mode == "leveling"
		and route.expansion == "cataclysm" and entry.expansion == route.expansion
		and entry.faction == route.faction and hasValue(entry.routes, route.id)) then return end
	return route, entry.id
end

local function activeIn(route)
	for _, ref in ipairs(route.guides or {}) do
		for id in pairs(Catalog.Personal(ref.guide).accepts) do
			if questActive(id) == true then return true end
		end
	end
	return false
end

-- A choice only opens the branch whose entry the character satisfies.
-- Re-read all choices after a reload, never infer them from the selected card.
local function choiceStart(p, savedRoute)
	local suffix = capitals[p.faction] and p.faction:lower()
	local island = p.race == "Pandaren" and p.class ~= "DEATHKNIGHT"
	local stages
	if island then
		stages = { { "pandaren-neutral" }, suffix and { "pandaren-" .. suffix } or {} }
	elseif p.class == "DEMONHUNTER" and starterProfile(p) == mardum and suffix then
		stages = {
			{ "dh-mardum-" .. suffix },
			{ "dh-havoc-" .. suffix, "dh-vengeance-" .. suffix },
			{ "dh-vault-havoc", "dh-vault-vengeance" },
			{ "dh-forge-havoc", "dh-forge-vengeance" },
			{ "dh-exit-havoc-" .. suffix, "dh-exit-vengeance-" .. suffix },
		}
	else return end
	local root, entry = Catalog.StarterSegment("start-special-" .. stages[1][1])
	if not root then return end
	if savedRoute then
		local known = false
		for _, variants in ipairs(stages) do
			for _, slug in ipairs(variants) do
				if savedRoute == "route:start-special-" .. slug then known = true end
			end
		end
		if not known then return end
	elseif not activeIn(root) and not (island and (questActive(31450) == true
		or suffix and questActive(p.faction == "Alliance" and 30987 or 31012) == true))
		and not (not island and questActive(mardum[p.faction][1]) == true)
		and not (hasValue(island and racial.Pandaren.maps or mardum.maps, p.mapId)
			and Catalog.Eligibility(Catalog.Get("entry", entry)) == "met") then return end
	return { id = root.id, entry = entry, title = root.title, stages = stages, island = island }
end

-- The Lich King offers the first quest *inside* the original DK start.
-- This permits the pickup, not a completed quest or the Bolvar path.
local function acherusPickup(p, entry, req)
	return req.quest == 12593 and req.state == "completedOrActive" and p.level == 8
		and starterProfile(p) == ebon and p.mapId == 124
		and entry == "entry:start-special-dk-acherus-" .. p.faction:lower()
		and questActive(12593) == false and questDone(12593) == false
		and questDone(ebon[p.faction][1]) == false and Catalog.ExilesReachInProgress() == false
end

-- Short starts overlap ordinary play, including both capitals. Require the
-- character's own opening quest, not just the race, level or a visit.
function Catalog.SpecialStarter(savedRoute)
	local p = Catalog.Player()
	if not p.class or not p.race then return end
	if p.class == "DEMONHUNTER" or p.race == "Pandaren" and p.class ~= "DEATHKNIGHT" then
		return choiceStart(p, savedRoute)
	end
	if not capitals[p.faction] then return end
	local profile = starterProfile(p)
	local slug
	if p.class == "DEATHKNIGHT" then
		if profile == ebon then slug = "dk-acherus"
		elseif profile == icecrown then slug = "dk-bolvar" end
	elseif p.class == "EVOKER" then
		if p.race == "Dracthyr" then slug = "evoker" end
	elseif p.class ~= "DEMONHUNTER" then
		if p.race == "Dracthyr" then slug = "dracthyr-short"
		elseif p.race == "Earthen" or p.race == "Haranir" then slug = "allied"
		elseif hasValue(allied[p.faction], p.race) then slug = "allied" end
	end
	if not slug then return end
	local name = slug == "allied" and "start-allied-" .. p.race:lower()
		or "start-special-" .. slug .. "-" .. p.faction:lower()
	if p.race == "Earthen" then name = name .. "-" .. p.faction:lower() end
	local route, entryId = Catalog.StarterSegment(name)
	if not route or not (route.faction == p.faction or route.faction == "both" and p.race == "Haranir")
		or savedRoute and savedRoute ~= route.id then return end
	local terminal = route.endCondition
	if not terminal or terminal.type ~= "quest" then return end
	local entry = Catalog.Get("entry", entryId)
	local first = entry.eligibility and entry.eligibility.requires
	if not first or not first.quest or first.state ~= "completedOrActive" then return end
	local exited = questDone(terminal.value) == true and questActive(terminal.value) == false
	if not savedRoute then
		if exited or not (acherusPickup(p, entryId, first) or questActive(first.quest) == true or p.level and p.level <= 10 and questDone(first.quest) == true
			and (p.mapId == capitals[p.faction] or profile and hasValue(profile.maps, p.mapId)
				or p.mapId and p.mapId == sharedOrigins[p.race]) or activeIn(route)) then return end
	end
	return { id = route.id, entry = entryId, exited = exited, arrival = capitals[p.faction], title = route.title }
end

-- Reviewed starts only, not exits. Megs offers tryouts independently of
-- the bank and Sassy's errand. Gilneas accepts the Monk report for 14157 but not 24930.
local openings = {
	Goblin = { classes = {"MAGE", "PRIEST", "WARLOCK"}, maps = {194, 195, 196, 197},
		quests = {14138, 14075, 14069, 25473, 28349, 90869, 14071, 24567, 24488, 24502, 24503, 24520, 14070},
		beyond = {26712, 14109, 14113, 14115, 14116, 14239} },
	Worgen = { classes = {"MONK"}, maps = {202},
		quests = {14078, 14091, 14093, 14098, 14094, 14099, 75190, 75189, 14157}, beyond = {24930, 24904} },
}
local chip = {26711, 14110, 14153, 25202, 25244}
local kezanOrder = {14138, 14075, 14069, 25473, 28349, 90869, 14071, 26712, 14109, 14070,
	24567, 24488, 24502, 24503, 24520, 14113, 14115}
local candy = { maps = openings.Goblin.maps, beyond = {14116, 14239},
	quests = {14138, 14075, 14069, 25473, 28349, 90869, 14071, 24567, 24488, 24502, 24503, 24520,
		14070, 26712, 14109, 14113, 14115} }
local escape = { maps = openings.Goblin.maps, beyond = {14239},
	quests = {14116, 14120, 14122, 14121, 14123, 14124, 14125, 14126} }
local beach = { quests = {14239, 14474, 14014, 14019, 14473, 14248, 14021, 14031, 14233, 14234, 14235,
	14236, 14303, 14237, 14238, 14240, 14241, 14242, 14326, 14243, 14445, 14244, 14245, 27139, 24671,
	24741, 24744, 24816, 24817, 24856, 24858, 24859, 24864, 24868, 24897, 24901}, beyond = {14001} }
-- 14474 replaces 14001 for casters; these follow-ups accept either rescue.
local afterRescue = { [14014] = true, [14019] = true, [14473] = true }

local function openingFor(p)
	local opening = openings[p.race]
	if not opening or not hasValue(opening.classes, p.class) then return end
	if opening == openings.Goblin then
		-- The caster rescue keeps its own beach view through the town defense.
		if questDone(14474) == true then
			if questDone(24901) == true then return end
			return beach
		end
		local landing = questActive(14239) == true or questDone(14239) == true or questActive(14474) == true
		if (p.mapId == 174 and (landing or questDone(14126) == true))
			or (hasValue(opening.maps, p.mapId) and landing) then return beach end
	end
	if opening == openings.Goblin and questDone(14071) == true
		and (questActive(26712) == true or questDone(26712) == true) then
		if questDone(14115) == true and questDone(14113) == true and questDone(26712) == true then return escape end
		return candy
	end
	return opening
end

function Catalog.RacialFallback(p, routeId)
	return hasValue(races[p.faction], p.race) and starterProfile(p) == racial[p.race]
		and (p.race == "Goblin" or openingFor(p)) and routeId == "route:start-core-" .. p.race:lower()
end

function Catalog.RecheckRacialStarter(p, routeId, quest)
	if routeId == "route:start-core-goblin" and (hasValue(chip, quest) or quest == 26712
		or quest == 28414 or quest == 24520 or quest == 14115
		or quest == 14126 or quest == 14239 or quest == 14474 or quest == 24901) then return true end
	local opening = openingFor(p)
	if not opening or not Catalog.RacialFallback(p, routeId) then return false end
	if opening == beach then return true end
	local last = opening.quests[#opening.quests]
	return quest == last or hasValue(opening.beyond, quest) or questDone(last) == true
		or not hasValue(opening.maps, p.mapId)
end

-- Bound every engine consumer (including nearby and dialog scans) without
-- editing the registry or counting an opening as a completed connector.
function Catalog.PlayableGuide(def)
	local race = def.id and def.id:match("/connector/start%-core%-(%a+)$")
	local leaving = def.id and def.id:match("/connector/start%-core%-goblin%-escape$")
	local landing = def.id and def.id:match("/connector/start%-core%-goblin%-isles$")
	if leaving or landing then race = "goblin" end
	if not race then return def end
	local p = Catalog.Player()
	local opening = openingFor(p)
	if not opening or p.race:lower() ~= race then return def end
	if (opening == escape) ~= (leaving ~= nil) or (opening == beach) ~= (landing ~= nil) then return end
	local view = {}
	for k, v in pairs(def) do view[k] = v end
	view.steps, view.starterOpening = {}, true
	if landing then
		local wake, pods = def.steps[1], def.steps[2]
		if not wake or wake.key ~= "q14239" or not pods or pods.key ~= "q14001" then return end
		local pickup, rescue, handIn = unpack(pods.goals)
		if not pickup or pickup.t ~= "accept" or pickup.npc ~= 36600 or pickup.map ~= 174
			or not rescue or rescue.t ~= "complete"
			or not handIn or handIn.t ~= "turnin" or handIn.npc ~= 35650 or handIn.map ~= 174 then return end
		-- The caster variant shares the two NPCs, not the melee objective pin.
		-- Use its own live quest area for the rescue.
		view.steps = {wake, { key = "q14474", title = pods.title, connector = true, only = wake.only, goals = {
			{ t = "accept", quest = 14474, title = pods.title, npc = pickup.npc, map = pickup.map,
				x = pickup.x, y = pickup.y, requires = pickup.requires },
			{ t = "complete", quest = 14474, title = pods.title, map = 174,
				note = "Open floating escape pods to rescue six survivors." },
			{ t = "turnin", quest = 14474, title = pods.title, npc = handIn.npc, map = handIn.map,
				x = handIn.x, y = handIn.y },
		} }}
		if #def.steps ~= #beach.quests then return end
		for i = 3, #def.steps do
			local step = def.steps[i]
			local q = tonumber(step.key and step.key:match("^q(%d+)$"))
			if q ~= beach.quests[i] then return end
			if afterRescue[q] then
				local copy, goals = {}, {}
				for k, v in pairs(step) do copy[k] = v end
				for gi, goal in ipairs(step.goals) do
					local g = goal
					local req = goal.requires
					if goal.t == "accept" then
						if not req or req.quest ~= 14001 or req.state ~= "completed" or req.all or req.any then return end
						g = {}
						for k, v in pairs(goal) do g[k] = v end
						g.requires = { quest = 14474, state = "completed" }
					end
					goals[gi] = g
				end
				copy.goals = goals
				step = copy
			end
			view.steps[i] = step
		end
		return view
	end
	if p.race == "Goblin" then view.title = "Kezan" end
	local order = race == "goblin" and not leaving and kezanOrder or opening.quests
	local steps, n = {}, 0
	for _, step in ipairs(def.steps) do
		if not step.only or ns.Engine.Matches(step.only, p) == true then
			local q = order[n + 1]
			if not q then break end
			if not step.connector or step.key ~= "q" .. q then return end
			for _, goal in ipairs(step.goals) do
				if goal.quest ~= q then return end
			end
			if q == 90869 then
				local choice = {}
				for k, v in pairs(step) do choice[k] = v end
				choice.note = "Choose your partner with Sassy, then return to Megs."
				step = choice
			end
			steps[q], n = step, n + 1
		end
	end
	-- Keep Coach's same-visit offer first. Reinsert the reviewed parallel
	-- jobs when back at headquarters; never infer the player's partner.
	for i, q in ipairs(opening.quests) do
		if not steps[q] then return end
		view.steps[i] = steps[q]
	end
	-- Candy can show the first bank offer before its acceptance identifies
	-- the branch. Keep it out of navigation and normal pickup scans.
	if opening == openings.Goblin then view.starterOffer = steps[26712] end
	return view
end

function Catalog.StarterOffer(guide, offered)
	local step = guide and guide.starterOpening and guide.starterOffer
	if not step or not offered or not offered[26712] or offered[26711]
		or questDone(14071) ~= true or questDone(90869) ~= true then return end
	for _, q in ipairs(chip) do
		if questActive(q) ~= false or questDone(q) ~= false then return end
	end
	return step
end

-- A completed counterpart can accompany the personal Candy chain. Never
-- treat an active Chip quest, or its completion alone, as Candy progress.
local function pairedCandyCredit(q)
	if questDone(14071) ~= true or questDone(26712) ~= true then return false end
	if q == 26711 then return true end
	if q == 14110 then return questActive(14109) == true or questDone(14109) == true end
	-- Lost Isles pairs share prerequisites and an objective NPC; later quests require both.
	if q == 25202 then return questDone(25203) == true end
	if q == 25244 then return questDone(25243) == true end
	return q == 14153 and questDone(14113) == true and questDone(14109) == true
end

-- A saved live starter can be between offers, with nothing left in the log
-- to identify the authored route. Only rejoin at a proven landfall boundary.
local function resumeLandfall(p, liveKey)
	if p.race ~= "Goblin" or not p.class or liveKey ~= "Goblin:" .. p.class
		or questDone(25251) ~= true then return false end
	if p.mapId == capitals[p.faction] then return questDone(25267) == true end
	if questDone(25267) ~= false then return false end
	return p.mapId == 174 and questDone(25266) == false or p.mapId == 1 and questDone(25266) == true
end

function Catalog.RacialStarter(savedRoute, liveKey)
	local p = Catalog.Player()
	if not p.race or not hasValue(races[p.faction], p.race) then return end
	local profile = starterProfile(p)
	if not profile or profile ~= racial[p.race] then return end
	local opening = openingFor(p)
	if p.race == "Goblin" and opening ~= beach then
		if not opening and questDone(14474) ~= true
			and not hasValue({"WARRIOR", "HUNTER", "ROGUE", "SHAMAN", "MONK"}, p.class) then return end
		for _, q in ipairs(chip) do
			local done = questDone(q)
			local paired = done == true and pairedCandyCredit(q)
			if questActive(q) ~= false or (done ~= false and not paired) then return end
		end
	end
	local route, entry = Catalog.StarterSegment("start-core-" .. p.race:lower())
	if not route or route.faction ~= p.faction then return end
	local terminal = route.endCondition
	if not terminal or terminal.type ~= "quest" then return end
	if opening then
		if savedRoute and savedRoute ~= route.id or opening ~= beach and not hasValue(opening.maps, p.mapId) then return end
		-- A live alternate is unmapped. A finished alternate is a valid
		-- prerequisite of 24520, even when the vehicle quest also has credit.
		if p.race == "Goblin" and opening ~= beach and questActive(28414) ~= false then return end
		-- Retail can also flag 14001 when a caster turns in 14474.
		local rescued = opening == beach and questDone(14474) == true
		for _, q in ipairs(opening.beyond) do
			if questActive(q) ~= false or not rescued and questDone(q) ~= false then return end
		end
		local live = Catalog.LiveStarter(nil, true)
		if not live or live.exit or live.quest and not hasValue(opening.quests, live.quest) then return end
		local first = route.guides and route.guides[opening == beach and 3 or opening == escape and 2 or 1]
		local def = first and guideDef(first.guide)
		local view = def and Catalog.PlayableGuide(def)
		if not view or not view.starterOpening then return end
		if opening == openings.Goblin then
			local news, errand = questDone(24520), questDone(14070)
			if news == nil or errand == nil or news and errand then return end
		elseif questDone(opening.quests[#opening.quests]) ~= false then return end
		if not savedRoute and p.level >= 10 and opening ~= beach then
			local active = false
			for _, q in ipairs(opening.quests) do
				if questActive(q) == true then active = true break end
			end
			if not active then return end
		end
		return { id = route.id, entry = entry, opening = first.guide }
	end
	local nearby, nearbyEntry = Catalog.StarterSegment("start-nearby-" .. p.race:lower())
	if nearby and nearby.faction ~= p.faction then nearby, nearbyEntry = nil, nil end
	if savedRoute then
		if savedRoute ~= route.id and not (nearby and savedRoute == nearby.id) then return end
	else
		if not activeIn(route) and not resumeLandfall(p, liveKey) then
			if p.level >= 10 or not hasValue(profile.maps, p.mapId) then return end
			local live = Catalog.LiveStarter(nil, true)
			if not live or live.exit or live.quest then return end
		end
	end
	return {
		id = route.id, entry = entry, nearby = nearby and nearby.id, nearbyEntry = nearbyEntry,
		exited = questDone(terminal.value) == true and questActive(terminal.value) == false,
	}
end

-- The first maps in the hero introductions, not later stops in the same
-- profile. These starts are also exercised by integration/starter-cases.js.
local heroStarts = {
	[ebon] = { level = 8, map = 124 },
	[mardum] = { level = 8, map = 672 },
	[icecrown] = { level = 10, map = 1602 },
	[racial.Dracthyr] = { level = 10, map = 2109 },
}

-- A login alone isn't proof of creation. A short introduction can share
-- its map with ordinary play, so require its actual opening quest there.
function Catalog.FreshStarter()
	local p, level = Catalog.Player(), ns.Levels and ns.Levels.Player()
	if not level or level.xp ~= 0 or not p.mapId or not p.class or not p.race then return end
	local island = K.EXILES_REACH[p.faction]
	if island and (p.mapId == island.ship or p.mapId == 1409) then
		local route = Catalog.Get("route", "route:start-exiles-reach-" .. p.faction:lower())
		if p.level == 1 and route and islandPickup(island, p) then return "Exile's Reach" end
		return
	end
	local profile = (island or p.faction == "Neutral" and p.race == "Pandaren") and starterProfile(p)
	local hero = heroStarts[profile]
	if hero then
		if p.level ~= hero.level or p.mapId ~= hero.map then return end
	elseif p.level ~= (profile and 1 or 10) then return end
	if hero or not profile then
		local special = Catalog.SpecialStarter()
		if special then
			local entry = Catalog.Get("entry", special.entry)
			local first = entry and entry.eligibility and entry.eligibility.requires
			if first and acherusPickup(p, special.entry, first) then return special.title end
			if not special.exited and first and first.quest and questActive(first.quest) == true
				and questDone(first.quest) == false then return special.title end
			return
		end
	end
	if not profile or not hasValue(profile.maps, p.mapId) then return end
	for _, id in ipairs(profile.quests or {}) do
		if questActive(id) ~= false or questDone(id) ~= false then return end
	end
	for _, id in ipairs(profile.exit or profile[p.faction] or {}) do
		if questActive(id) ~= false or questDone(id) ~= false then return end
	end
	local live = Catalog.LiveStarter(nil, true)
	if live and not live.quest and not live.exit then return ns.Compat.GetMapName(p.mapId) or "Your starter area" end
end

function Catalog.HyjalEntry()
	local start, p = K.HYJAL_START, Catalog.Player()
	local banner = start[p.faction]
	if not banner then return false, "Choose your faction in game" end
	if questActive(banner) == true or questActive(start.ride) == true or questDone(start.ride) == true
		or questActive(start.first) == true or questDone(start.first) == true then return true end
	local map = p.mapId
	for _ = 1, 8 do
		if not map then break end
		if map == start.map then return true end
		map = ns.Compat.GetParentMap(map)
	end
	if questDone(banner) == true then
		return false, "Talk to Emissary Windsong in Moonglade.", start.ride
	end
	local board = K.HYJAL_BOARDS[p.faction]
	return false, "Use the " .. board.name .. " in the " .. board.district .. ".", banner, board
end

-- The live Chromie gate for a `chromie` spec { expansion, optionId }:
-- { state = true|false|nil, active, reason = "campaign"|"notYet"|"unchecked"|nil, text }.
-- state is true when the option is already active or C_PlayerInfo.CanPlayerEnterChromieTime() is true,
-- false when it is false, nil when the API is absent or unreadable. Never select for the player.
function Catalog.ChromieGate(spec)
	spec = type(spec) == "table" and spec or {}
	local option = spec.optionId or K.CHROMIE_OPTION_IDS[spec.expansion or ""]
	local wrong, outside
	if option then
		local ok, current = Api.Call("UnitChromieTimeID", "player")
		if ok and type(current) == "number" and not Api.IsSecret(current) then
			if current == option then return { state = true, active = true } end
			wrong = current > 0
			outside = current == 0
		end
	end
	local canEnter = readBoolean("C_PlayerInfo.CanPlayerEnterChromieTime")
	local campaign = Catalog.ExilesReachInProgress()
	if canEnter ~= nil and campaign == true then return { state = false, reason = "campaign", text = K.CHROMIE_TEXT.campaign } end
	if wrong then return { state = canEnter, reason = "wrong", text = K.CHROMIE_TEXT.wrong } end
	if canEnter == true then return { state = true, inactive = outside } end
	if canEnter == nil then return { state = nil, reason = "unchecked", text = K.CHROMIE_TEXT.unchecked } end
	return { state = false, reason = "notYet", text = K.CHROMIE_TEXT.notYet, outside = outside and campaign == false or nil }
end

-- The city stop is a live selection, not a second arrival receipt. Older
-- packs have just the outbound stop; keep its saved action key intact.
local capitalTrips = {
	Horde = "llg-official-guides/connector/chromie-far-watch",
	Alliance = "llg-official-guides/connector/chromie-westfall",
}

local function named(text)
	return type(text) == "string" and text:find("%S") and not text:find("[|%c]")
end

local function validTrip(def, faction, afterIntro)
	if not afterIntro and (def.faction ~= faction or #def.steps < 2) then return end
	local landing
	for n, step in ipairs(def.steps) do
		local goal = step.goals and step.goals[1]
		if not step.connector or not step.key or step.optionalGroup or step.only or step.when
			or not goal or step.goals[2] or goal.optional or goal.only or goal.t ~= "goto"
			or type(goal.map) ~= "number" or type(goal.x) ~= "number" or type(goal.y) ~= "number"
			or not named(goal.text) then return end
		if n == 1 and not afterIntro and goal.map ~= K.CAPITAL_MAPS[faction] then return end
		landing = goal
	end
	if landing.map ~= K.CAPITAL_MAPS.Horde and landing.map ~= K.CAPITAL_MAPS.Alliance then return landing end
end

local function appliesToSide(only, faction)
	return not only or not only.factions or hasValue(only.factions, faction)
end

local function approach(def, faction, map)
	local step = def.steps[1]
	local goal = step.goals and step.goals[1]
	return def.faction == faction and #def.steps == 1 and step.connector and step.key
		and not (step.optionalGroup or step.only or step.when) and goal and not step.goals[2]
		and not (goal.optional or goal.only) and goal.t == "goto" and goal.map == map
		and type(goal.x) == "number" and type(goal.y) == "number" and named(goal.text)
end

-- Only required quest connectors may precede the approved landing. A
-- port splits the city and passage pickups, not the personal quest chain.
local function capitalIntro(def, faction, quests, transfers, offset, port, atPort)
	if (not transfers or port) and def.faction ~= faction then return false end
	for _, step in ipairs(def.steps) do
		local goals = step.goals or {}
		local pickup, turnin = goals[1], goals[#goals]
		if not step.connector or step.optionalGroup or step.when or not appliesToSide(step.only, faction)
			or not pickup or pickup.t ~= "accept"
			or not pickup.quest or quests[pickup.quest] or turnin.t ~= "turnin" then return false end
		if transfers then
			local expected = transfers[offset + 1]
			if type(expected) ~= "table" or expected.quest ~= pickup.quest then return false end
			if port then
				if pickup.map ~= (atPort and port.map or K.CAPITAL_MAPS[faction]) then return false end
				if pickup.quest == port.dracthyrQuest then
					local races = step.only and step.only.races
					if offset == 0 or not races or #races ~= 1 or races[1] ~= "Dracthyr" then return false end
				elseif step.only then return false end
			end
			local logOnly = offset == 0 and expected.logOnly == true and not pickup.map and named(pickup.note)
			if expected.map ~= pickup.map or expected.logOnly and not logOnly
				or offset == 0 and not logOnly and pickup.map ~= K.CAPITAL_MAPS[faction]
				or offset > 0 and (not pickup.map or pickup.map == K.CAPITAL_MAPS[faction == "Horde" and "Alliance" or "Horde"]) then return false end
			offset = offset + 1
		elseif pickup.map ~= K.CAPITAL_MAPS[faction] then return false end
		for _, goal in ipairs(goals) do
			if goal.quest ~= pickup.quest or goal.optional or (port and goal.only)
				or not appliesToSide(goal.only, faction) then return false end
		end
		quests[pickup.quest] = true
	end
	return offset
end

-- Resolve the approved prefix against one actual pack. Refuse missing,
-- conflicting or ambiguous links rather than merging two packs' entrances.
local function campaign(i, slug, faction, approval, option)
	local stop = approval.preview or approval.complete
	if type(stop) ~= "table" or not stop.guide or not stop.quest or approval.preview and approval.complete then return end
	if approval.arrivals then
		if type(approval.arrivals) ~= "table" then return end
		for _, map in ipairs(approval.arrivals) do
			if type(map) ~= "number" or map <= 0 or map ~= math.floor(map)
				or map == K.CAPITAL_MAPS.Horde or map == K.CAPITAL_MAPS.Alliance then return end
		end
	end
	local route = i.routes[approval.route]
	local owner = route and i.owners[route.id]
	if not owner or route.mode ~= "leveling" or route.expansion ~= slug or route.faction ~= faction
		or not route.entry or route.entry.kind ~= "chromie" or route.entry.expansion ~= slug
		or Catalog.Badge(route.coverage) == "unmapped" then return end
	local entry
	for _, id in ipairs(i.entryOrder) do
		local e = i.entries[id]
		if hasValue(e.routes, route.id) then
			local spec = e.eligibility and e.eligibility.chromie
			if entry or i.owners[id] ~= owner or e.kind ~= "chromie" or e.faction ~= faction or e.expansion ~= slug
				or not spec or spec.expansion ~= slug or spec.optionId ~= option or not named(e.title)
				or Catalog.Badge(e.coverage) == "unmapped" or e.eligibility.note then return end
			entry = e
		end
	end
	if not entry then return end
	local transfers = approval.introduction
	if transfers ~= nil and (type(transfers) ~= "table" or #transfers == 0 or not approval.chromie) then return end
	-- The ordinary expedition has exactly one intervening port. Pin its
	-- position in the approved quest list and the race-restricted visit.
	local port = approval.port
	if port ~= nil and (slug ~= "dragonflight" or type(port) ~= "table" or not transfers or approval.arrivals
		or not named(port.guide) or type(port.map) ~= "number" or not port.after or not port.dracthyrQuest) then return end
	local offset = 0
	local result = { routeId = route.id, entryId = entry.id, travel = approval.travel, optionId = option,
		expansion = slug, label = entry.title, guides = {}, arrivals = approval.arrivals, quests = {}, stopQuest = stop.quest }
	local opening, introQuests = nil, {}
	for n, ref in ipairs(route.guides or {}) do
		local id = ref.guide
		local rec, def = i.guides[id], guideDef(id)
		if not rec or not def or i.owners[id] ~= owner or def.pack ~= owner or ref.optionalGroup
			or result.guides[id] or not def.steps or #def.steps == 0 or not named(def.title) then return end
		for _, record in ipairs({ rec, def }) do
			if record.expansion ~= slug or record.faction and record.faction ~= "both" and record.faction ~= faction
				or not hasValue(record.modes, "leveling") or Catalog.Badge(record.coverage) == "unmapped" then return end
		end
		if n == 1 and approval.chromie then
			if id ~= approval.chromie or id == approval.travel or not approach(def, faction, K.CAPITAL_MAPS[faction]) then return end
			result.chromie = id
			if approval.handoff then
				local gate = entry.eligibility.requires
				if slug ~= "legion" or approval.travel or not gate or gate.state ~= "completedOrActive"
					or gate.quest ~= approval.handoff or transfers then return end
				result.tripIndex, result.activeOpener, result.handoff = n, gate.quest, gate.quest
			end
		elseif id == approval.travel then
			if result.tripIndex or n > 1 and not (result.chromie or next(introQuests)) then return end
			if transfers then
				local req = entry.eligibility.requires
				if offset ~= #transfers or not req or req.state ~= (port and "completedOrActive" or "active")
					or req.quest ~= result.firstQuest then return end
				result.activeOpener = result.firstQuest
			end
			result.tripIndex = n
			result.landing = validTrip(def, faction, n > 1)
			if not result.landing then return end
			if port then
				if not result.port or result.portQuest == transfers[offset].quest or port.map == result.landing.map
					or def.faction ~= faction or #def.steps ~= 1 then return end
				local passage = guideDef(route.guides[n - 1].guide)
				local goals = passage.steps[#passage.steps].goals
				if goals[#goals].map ~= result.landing.map then return end
				result.crossing = transfers[offset].quest
			end
		elseif not result.tripIndex then
			if port and id == port.guide then
				if result.port or offset == 0 or transfers[offset].quest ~= port.after
					or not introQuests[port.dracthyrQuest] or type(transfers[offset + 1]) ~= "table"
					or not approach(def, faction, port.map) then return end
				result.port, result.portQuest, result.dracthyrQuest = id, transfers[offset + 1].quest, port.dracthyrQuest
			elseif n == 1 and approach(def, faction, K.CAPITAL_MAPS[faction]) then
				result.approach = id
			else
				offset = capitalIntro(def, faction, introQuests, transfers, offset, port, result.port)
				if not offset then return end
				result.introQuests = introQuests
				result.firstQuest = result.firstQuest or def.steps[1].goals[1].quest
				result.firstTitle = result.firstTitle or def.steps[1].goals[1].title
			end
			result.intro = result.intro or {}
			result.intro[id] = true
		else
			local zone = zoneOf(i, rec.zoneId or def.zoneId)
			if n == 2 and result.handoff then
				local first = def.steps[1].goals[1]
				if first.t ~= "accept" or first.quest ~= result.handoff then return end
			end
			if zone and zone.expansion and zone.expansion ~= slug or rec.zoneId and def.zoneId and rec.zoneId ~= def.zoneId then return end
			result.guides[id] = true
			local pickups = {}
			for _, step in ipairs(def.steps) do
				for _, goal in ipairs(step.goals or {}) do
					if goal.quest and not introQuests[goal.quest] and not step.optionalGroup and not goal.optional and appliesToSide(step.only, faction)
						and appliesToSide(goal.only, faction) then
						if goal.t == "accept" then pickups[goal.quest] = goal
						elseif goal.t == "turnin" and pickups[goal.quest] then
							opening = true
							-- A capital breadcrumb (or accepting a quest for
							-- an upcoming trip) isn't evidence of landing.
							local map = pickups[goal.quest].map
							if map and map ~= K.CAPITAL_MAPS.Horde and map ~= K.CAPITAL_MAPS.Alliance
								and (result.landing and map == result.landing.map or map == rec.zoneId) then result.quests[goal.quest] = true end
						end
					end
				end
			end
			if id == stop.guide then
				-- A changed chapter must not silently move a checked cutoff.
				local last = def.steps[#def.steps]
				local goal = last.goals and last.goals[#last.goals]
				if not opening or last.optionalGroup or not goal or goal.optional or goal.t ~= "turnin" or goal.quest ~= stop.quest
					or not appliesToSide(last.only, faction) or not appliesToSide(goal.only, faction) then return end
				if approval.preview then
					local place = zone and zone.name or def.zoneName
					local name = named(goal.title) and goal.title or def.title
					if not named(place) or not named(name) then return end
					result.preview = "Preview - Ends after " .. name .. " in " .. place
				elseif n ~= #route.guides or route.endCondition and (route.endCondition.type ~= "quest"
					or route.endCondition.value ~= stop.quest) then return end
				result.last = n
				return result
			end
		end
	end
end

function Catalog.Campaign(slug, faction)
	local approval = K.CAMPAIGNS[slug]
	local option = K.CHROMIE_OPTION_IDS[slug]
	if type(approval) ~= "table" or not option or slug == "cataclysm" or not K.CAPITAL_MAPS[faction] then return end
	approval = approval[faction]
	if type(approval) ~= "table" then return end
	local variant
	if approval.handoff then
		local class = Catalog.Player().class
		if class == "DRUID" then variant = "druid"
		elseif class == "DEMONHUNTER" then
			variant = (questActive(40815) or questDone(40815) or questDone(40375)) and "altruis" or "kayn"
		end
	elseif approval.route == "route:bfa-horde-paku-leveling" and
		(questActive(47439) or questDone(47439) or questActive(48897) or questDone(48897)) then variant = "gonk" end
	if variant then
		local branch = {}
		for field, value in pairs(approval) do branch[field] = value end
		branch.route = approval.route:gsub("%-%a+%-leveling$", "-" .. variant .. "-leveling")
		approval = branch
	end
	local i, key = ix(), slug .. ":" .. faction .. ":" .. tostring(approval.route)
	if i.campaigns[key] == nil then i.campaigns[key] = campaign(i, slug, faction, approval, option) or false end
	return i.campaigns[key] or nil
end

local function destinationProgress(path)
	for q in pairs(path.quests) do
		if questActive(q) == true or questDone(q) == true then return true end
	end
	return false
end

-- A live turn-in survives crossing maps. Only the ordinary invitation
-- branch excludes the verified Dracthyr-only visit from its turn-ins.
local function introductionDone(path, except)
	if not path.introQuests then return true end
	for q in pairs(path.introQuests) do
		if q ~= except then
			if questActive(q) ~= false then return false end
			if path.activeOpener and q ~= path.dracthyrQuest and questDone(q) ~= true then return false end
		end
	end
	return true
end

-- The island and the expedition can reach the same map. Presence can
-- veto a return to the capital, never substitute for passage credit.
function Catalog.PassageHold(path, player, gate, entered)
	if not player.race or not player.class or player.race == "Dracthyr" or player.class == "EVOKER" then
		return "Check your character's Dragon Isles introduction."
	end
	if entered and gate.reason ~= "wrong" then return end
	local start = K.EXILES_REACH[player.faction]
	if player.mapId == path.landing.map or questDone(start.shores[3]) == true or destinationProgress(path) then
		local live = questActive(path.crossing) == true
		if gate.active and introductionDone(path, live and path.crossing or nil) then return end
		return "Continue your current Waking Shores introduction or check your Dragon Isles quest log."
	end
end

-- No account credit, level, open menu or mere presence in the capital
-- proves entry. Other direct landings require explicit per-faction review.
function Catalog.Entered(path, map)
	if path.handoff then return questActive(path.handoff) == true or questDone(path.handoff) == true end
	if not introductionDone(path) then return false end
	if hasValue(path.arrivals, map) then return true end
	if ns.Engine and ns.Engine.AtLanding and ns.Engine.AtLanding(path.landing) then return true end
	return destinationProgress(path)
end

-- These journeys join the same story without the ordinary capital visit.
-- Require the player's own introduction and the same personal endpoint.
function Catalog.DragonEntry(path, player)
	if not path.port or path.expansion ~= "dragonflight" or not K.EXILES_REACH[player.faction] then return end
	local side = player.faction:lower()
	local prefix = "dragonflight-" .. side .. "-"
	local variant
	if questDone(K.EXILES_REACH[player.faction].shores[3]) and questDone(69912)
		and (questActive(69914) or questDone(69914)) then
		variant = "direct"
	elseif player.race == "Dracthyr" and questDone(side == "alliance" and 66513 or 66534)
		and (questActive(side == "alliance" and 66577 or 65437) or questDone(side == "alliance" and 66577 or 65437)) then
		variant = "ground"
	elseif questDone(69914) and (questActive(65760) or questDone(65760)) and questDone(path.crossing) == false then
		variant = "embassy"
	end
	if not variant then return end
	local i = ix()
	local id = prefix .. variant
	local route, entry = i.routes["route:" .. id .. "-leveling"], i.entries["entry:" .. id]
	if not route or not entry or not hasValue(entry.routes, route.id) or entry.faction ~= player.faction
		or route.mode ~= "leveling" or route.expansion ~= path.expansion or route.faction ~= player.faction
		or not route.endCondition or route.endCondition.value ~= path.stopQuest
		or i.owners[route.id] ~= i.owners[path.routeId] or i.owners[entry.id] ~= i.owners[route.id] then return end
	local first = variant == "direct" and "connector/dragonflight-alarm"
		or variant == "embassy" and "connector/dragonflight-hope" or "connector/" .. prefix .. "invitation"
	local actual = route.guides[1] and route.guides[1].guide
	-- Older independently versioned packs started the embassy route with the side chapter.
	local legacy = variant == "embassy" and actual == "llg-official-guides/ach-16401-crit-55241"
	if (actual ~= "llg-official-guides/" .. first and not legacy)
		or route.guides[#route.guides].guide ~= i.routes[path.routeId].guides[path.last].guide then return end
	return route.id, entry.id
end

function Catalog.IsChromieTrip(def)
	if def and def.expansion ~= "cataclysm" then
		if not K.CAMPAIGNS[def.expansion] then return false end
		local faction = K.CAPITAL_MAPS[def.faction] and def.faction or Catalog.Player().faction
		local path = Catalog.Campaign(def.expansion, faction)
		if path and path.chromie and path.chromie == def.id then return true, true end
		if path and path.port and path.port == def.id then return true, false end
		if path and path.travel == def.id then return true, not (path.intro or path.chromie) end
		return false
	end
	if not def or not def.id or def.id ~= capitalTrips[def.faction] or def.expansion ~= "cataclysm"
		or not def.steps or #def.steps ~= 2 then return false end
	local stop = def.steps[1]
	local goal = stop.connector and stop.goals and stop.goals[1]
	if goal and goal.t == "goto" and goal.map == K.CAPITAL_MAPS[def.faction] then return true, true end
	return false
end

-- Eligibility over any record that carries an `eligibility` table (guide def, route, entry).
local function combine(parts, n, reasons)
	local anyUnmet, anyUnknown = false, false
	for i = 1, n do
		local p = parts[i]
		if p == false then anyUnmet = true elseif p == nil then anyUnknown = true end
	end
	local state = anyUnmet and "unmet" or (anyUnknown and "unknown" or "met")
	local texts, missing = {}, {}
	for _, r in ipairs(reasons) do
		texts[#texts + 1] = r.state .. ": " .. r.text
		if r.requirement and r.state == "unmet" then missing[#missing + 1] = r.requirement end
	end
	return state, texts, missing
end

local function evaluate(def, rec, eligibility, requires, continuing, campaign)
	local player = Catalog.Player()
	local parts, reasons = {}, {}
	local ident = identity(def, rec, player)
	local nparts = 0
	local function add(v) nparts = nparts + 1 parts[nparts] = v end
	local src = def or rec or {}
	if src.faction or (rec and rec.faction) or (type(src.races) == "table" and #src.races > 0) or (type(src.classes) == "table" and #src.classes > 0) then
		add(ident)
		if ident ~= true then reasons[#reasons + 1] = { state = ident == false and "unmet" or "unknown", text = "character" } end
	end
	eligibility = eligibility or {}
	local lv = eligibility.level
	if type(lv) == "table" then
		if lv.min then
			local v
			if type(player.level) == "number" then v = player.level >= lv.min end
			add(v)
			if v ~= true then reasons[#reasons + 1] = { state = v == false and "unmet" or "unknown", text = "level " .. lv.min } end
		end
		if lv.max then
			local v
			if type(player.level) == "number" then v = player.level <= lv.max end
			add(v)
			if v ~= true then reasons[#reasons + 1] = { state = v == false and "unmet" or "unknown", text = "level max " .. lv.max } end
		end
	end
	local req = eligibility.requires
	if req then
		local start, segment = Catalog.ExilesStart(src)
		local fresh = src.kind == "start" and (acherusPickup(player, src.id, req) or segment == "island"
			and req.quest == start.first and req.state == "completedOrActive" and islandPickup(start, player))
		-- Only a reviewed transfer may defer its own active opener for
		-- the Chromie visit or continue after this character turned it in.
		local transfer = campaign and campaign.entryId == src.id and campaign.activeOpener == req.quest
			and req.quest and (req.state == "active" and (continuing == "visit" or questDone(req.quest) == true)
				or (campaign.port or campaign.handoff) and req.state == "completedOrActive" and continuing == "visit")
		if not fresh and not transfer then add(evalRequires(req, player, reasons)) end
	end
	if requires then add(evalRequires(requires, player, reasons)) end
	local gate = Catalog.ChromieGateOf(src)
	if gate and not (continuing == "entered" or continuing == true and gate.outside) then
		local v = gate.state
		add(v)
		if v ~= true then reasons[#reasons + 1] = { state = v == false and "unmet" or "unknown", text = gate.text } end
	end
	if type(eligibility.note) == "string" and eligibility.note ~= "" then
		add(nil)
		reasons[#reasons + 1] = { state = "unknown", text = eligibility.note }
	end
	return combine(parts, nparts, reasons)
end

-- Eligibility of a route or entry record (its own `eligibility`, plus faction).
function Catalog.Eligibility(record, continuing, campaign)
	if type(record) ~= "table" then return "unknown", { "unknown: no record" } end
	return evaluate(nil, record, record.eligibility, nil, continuing, campaign)
end

-- Chromie gate of a record: a `chromie` entry, or a guide/route whose `entry.kind` is "chromie".
function Catalog.ChromieGateOf(record)
	if type(record) ~= "table" then return nil end
	local spec = type(record.eligibility) == "table" and record.eligibility.chromie or nil
	if record.kind == "chromie" then
		return Catalog.ChromieGate({ expansion = record.expansion, optionId = spec and spec.optionId })
	end
	local entry = record.entry
	if type(entry) == "table" and entry.kind == "chromie" then
		return Catalog.ChromieGate({ expansion = entry.expansion or record.expansion, optionId = entry.optionId or (spec and spec.optionId) })
	end
	if spec then
		-- A required timeline is stronger than permission to visit the choice screen.
		local gate = Catalog.ChromieGate(spec)
		if not gate.active and gate.state then gate.state, gate.text = false, K.CHROMIE_TEXT.wrong end
		return gate
	end
	return nil
end

------------------------------------------------------------------------------
-- Completion
------------------------------------------------------------------------------

local function finish(done, total, unknown, scope)
	local state
	if total == 0 then state = "unknown"
	elseif done == total and unknown == 0 then state = "complete"
	elseif done > 0 then state = "partial"
	elseif unknown > 0 then state = "unknown"
	else state = "none" end
	return { state = state, done = done, total = total, scope = scope }
end

local function applies(only)
	if not only then return true end
	if ns.Engine and ns.Engine.Matches then return ns.Engine.Matches(only) end
	local p = Catalog.Player()
	for field, name in pairs({ factions = "faction", classes = "class", races = "race" }) do
		if only[field] and #only[field] > 0 then
			if not p[name] then return nil end
			if not hasValue(only[field], p[name]) then return false end
		end
	end
	return true
end

local function creditRefs(def, rec)
	local seen, list = {}, {}
	local function add(ref)
		local key = tostring(ref.achievementId) .. ":" .. tostring(ref.criteriaId) .. ":" .. tostring(ref.quest)
		if not seen[key] then seen[key] = true list[#list + 1] = ref end
	end
	for _, step in ipairs(def and def.steps or {}) do
		for _, c in ipairs(step.credits or {}) do if type(c) == "table" and c.achievementId then add(c) end end
	end
	if #list == 0 then
		local src = def or rec or {}
		for _, a in ipairs(src.achievementIds or (rec and rec.achievementIds) or {}) do
			local crit = src.criteriaIds or (rec and rec.criteriaIds) or {}
			if #crit > 0 then for _, c in ipairs(crit) do add({ achievementId = a, criteriaId = c }) end
			else add({ achievementId = a }) end
		end
	end
	return list
end

-- In generated guides prerequisites normally live on accepts, NOT on the chapter.
-- Only the next open action gates entry. A later accept can depend on an earlier
-- turn-in in this very guide. An accepted quest no longer needs its pickup checks.
local function alternativeTaken(step)
	-- Only a durable, authored personal exclusion can remove a quest from
	-- progress. Transient log/level conditions are not proof of an alternative.
	for _, p in ipairs(step.when or {}) do
		if p.k == "turnedin" and p.neg and p.q and #p.q > 0 then
			local all = true
			for _, q in ipairs(p.q) do
				if questDone(q) ~= true then all = false break end
			end
			if all then return true end
		end
	end
	return false
end

-- The two adjacent versions are one personal obligation. Select an
-- accepted replacement without counting its presence as a turn-in.
local function recoveryPair(primary, recovery)
	local a, b = primary.when, recovery and recovery.when
	if not a or not b or #a ~= 2 or #b ~= 2 then return end
	local q, other = primary.goals[1].quest, recovery.goals[1].quest
	if not q or not other or q == other then return end
	local function guard(p, kind, id, negative)
		return p.k == kind and p.q and #p.q == 1 and p.q[1] == id and (p.neg == true) == negative
	end
	if guard(a[1], "onquest", other, true) and guard(a[2], "turnedin", other, true)
		and guard(b[1], "onquest", other, false) and guard(b[2], "turnedin", q, true) then
		return other
	end
end

local function personal(def, skips)
	local work = { turnins = {}, accepts = {}, actions = {}, quests = {} }
	local done, unknown, total = 0, 0, 0
	local first, deferred
	local co = ns.Coordinator
	local steps = def and def.steps or {}
	local trip, startsAtChromie = Catalog.IsChromieTrip(def)
	local i = 1
	while i <= #steps do
		local step = steps[i]
		local other = recoveryPair(step, steps[i + 1])
		if other then
			i = i + 1
			if questDone(step.goals[1].quest) ~= true and (questDone(other) == true or questActive(other) == true) then
				step = steps[i]
			end
		end
		i = i + 1
		local enabled = not step.optionalGroup or (co and co.IsOptionalGroupEnabled(def.id, step.optionalGroup))
		if step.connector and ns.Engine and ns.Engine.ApproachEnabled then
			enabled = enabled and ns.Engine.ApproachEnabled(step)
		end
		local matches = applies(step.only)
		if enabled and matches ~= false and (other or not alternativeTaken(step)) then
			if matches == nil then work.unverified = true end
			local skipped = skips and ns.Engine.StepSkip(skips, def, step)
			for _, goal in ipairs(step.goals or {}) do
				local relevant = applies(goal.only)
				if not goal.optional and goal.t ~= "note" and goal.t ~= "achieve" and relevant ~= false then
					if relevant == nil then work.unverified = true end
					local q = goal.quest
					if q then
						local completed
						if not first or goal.t == "turnin" then completed = questDone(q) end
						if goal.t == "turnin" and not work.turnins[q] then
							work.turnins[q] = true
							work.quests[#work.quests + 1] = { quest = q, done = completed }
							total = total + 1
							if completed then done = done + 1 elseif completed == nil then unknown = unknown + 1 end
						elseif goal.t == "accept" then
							work.accepts[q] = true
						end
						if not completed and not first and skipped then
							deferred = true
						elseif not completed and not first then
							first = true
							if matches == true and relevant == true and completed == false then work.firstGoal = goal end
							if goal.t == "accept" and not questActive(q) then work.requires = goal.requires end
						end
					elseif not step.key then
						work.unverified = true
					elseif not (step == steps[1] and trip and startsAtChromie) then
						work.actions[step.key] = true
						if not first and matches == true and relevant == true then work.firstGoal = goal end
						first = true
					end
				end
			end
		end
	end
	for q in pairs(work.accepts) do
		if not work.turnins[q] and not questDone(q) then work.unverified = true end
	end
	work.completion = finish(done, total, unknown, "character")
	-- Skip only for selection. All required turn-ins remain in completion.
	work.deferred = deferred and not first and not work.unverified
	-- A standalone Chromie visit has no persistent action receipt: the
	-- current timeline is its only completion signal.
	local visit = trip and startsAtChromie and #steps == 1
	if work.unverified or total == 0 and not next(work.actions) and not visit then
		work.completion.state = "unknown"
		work.requires = { unmapped = "check character requirements" }
	end
	return work
end

local function warbandCompletion(def, rec)
	local refs = creditRefs(def, rec)
	local wb = ns.Warband
	local done, unknown = 0, 0
	for _, ref in ipairs(refs) do
		local v
		if wb then
			if ref.criteriaId then v = readFlag(wb.CriterionCompleted, ref.achievementId, ref.criteriaId)
			else v = readFlag(wb.AchievementCompleted, ref.achievementId) end
		end
		if v == true then done = done + 1 elseif v == nil then unknown = unknown + 1 end
	end
	return finish(done, #refs, unknown, "account")
end

function Catalog.Personal(guideId, skips)
	local rec = ix().guides[guideId]
	local def = guideDef(guideId)
	local work = personal(def, skips)
	local eligibility = (def and def.eligibility) or (rec and rec.eligibility)
	local requires = work.requires
	if def and guideId:match("/connector/start%-core%-goblin%-isles$") then
		local view = Catalog.PlayableGuide(def)
		if view and view.starterOpening then
			-- The next playable pickup is 14474, not the next raw chapter step.
			-- Keep the full chapter's completion accounting unchanged.
			requires = personal(view).requires
		end
	end
	work.eligibility, work.reasons, work.missing = evaluate(def, rec, eligibility, requires)
	-- Loose connector starts don't pass through an entry. In particular the
	-- legacy capital welcomes must never turn into unsolicited accept steps.
	local start = def and K.EXILES_REACH[def.faction]
	if start and work.accepts[start.welcome] and questDone(start.welcome) ~= true then
		if questActive(start.welcome) ~= true or questDone(start.departure) ~= true then
			work.welcomeUnavailable = true
			work.eligibility, work.reasons = "unmet", { "Resume only an active capital welcome" }
		end
	elseif start and work.accepts[start.first] and not questActive(start.first) and not questDone(start.first)
		and not islandPickup(start, Catalog.Player()) then
		work.eligibility, work.reasons = "unmet", { "Check Exile's Reach start" }
	end
	if not def or not def.steps or #def.steps == 0 then
		work.eligibility, work.reasons = "unknown", { "unknown: guide" }
	end
	return work
end

function Catalog.Indicators(guideId, mode)
	local rec, def = ix().guides[guideId], guideDef(guideId)
	local work = Catalog.Personal(guideId)
	local coverage = covState((rec and rec.coverage) or (def and def.coverage))
	return {
		eligibility = work.eligibility, reasons = work.reasons, completion = work.completion,
		firstGoal = work.firstGoal, quests = work.quests,
		warband = warbandCompletion(def, rec), coverage = coverage,
		marker = coverage == "draft" and K.DRAFT_MARKER or nil, verified = K.VERIFIED[coverage] == true,
	}
end

-- A merged catalog includes both factions. Omit only a known opposing child.
local function appliesToFaction(i, crit, faction)
	local child = crit.type == 8 and i.achievements[crit.assetId]
	if not child then return true end
	return not ((faction == "Horde" and child.faction == "Alliance")
		or (faction == "Alliance" and child.faction == "Horde"))
end

-- Chapter and achievement completion for the browser: derived from the guide / criteria.
function Catalog.Progress(kind, id, mode)
	local i = ix()
	if kind == "guide" then return Catalog.Indicators(id, mode).completion end
	if kind == "chapter" then
		local c = i.chapters[id]
		if c and c.guide then return Catalog.Indicators(c.guide, mode).completion end
		return finish(0, 0, 0, nil)
	end
	if kind == "achievement" then
		local a = i.achievements[numId(id) or id]
		local wb = ns.Warband
		if not a then return finish(0, 0, 0, "account") end
		local done, unknown, total = 0, 0, 0
		local faction = Catalog.Player().faction
		for _, crit in ipairs(a.criteria or {}) do
			if appliesToFaction(i, crit, faction) then
				total = total + 1
				local v
				if wb then
					local ok, r
					if crit.type == 8 and crit.assetId and wb.AchievementCompleted then ok, r = pcall(wb.AchievementCompleted, crit.assetId)
					elseif wb.CriterionCompleted then ok, r = pcall(wb.CriterionCompleted, a.achievementId, crit.criteriaId) end
					if ok then v = tri(r) end
				end
				if v == true then done = done + 1 elseif v == nil then unknown = unknown + 1 end
			end
		end
		return finish(done, total, unknown, "account")
	end
	return finish(0, 0, 0, nil)
end

------------------------------------------------------------------------------
-- Search
------------------------------------------------------------------------------

local function guideHaystack(g, i)
	local parts = { g.title or "", g.chapterKey or "", g.expansion or "", g.id or "" }
	local zone = zoneOf(i, g.zoneId)
	if zone then parts[#parts + 1] = zone.name or "" end
	if g.zoneId and ns.Names then
		local name = ns.Names.Lookup("zone", numId(g.zoneId))
		if name then parts[#parts + 1] = name end
	end
	for _, a in ipairs(g.achievementIds or {}) do
		local ach = i.achievements[a]
		parts[#parts + 1] = ach and ach.name or (ns.Names and ns.Names.Lookup("achievement", a)) or ""
	end
	for _, k in ipairs(g.keywords or {}) do parts[#parts + 1] = tostring(k) end
	local def = guideDef(g.id)
	if def then
		if def.zoneName then parts[#parts + 1] = def.zoneName end
		for _, step in ipairs(def.steps or {}) do
			for _, goal in ipairs(step.goals or {}) do
				if goal.title then parts[#parts + 1] = goal.title end
			end
		end
	end
	return fold(table.concat(parts, " "))
end

local function result(kind, id, title, rec, extra)
	local r = { kind = kind, id = id, title = title, coverage = covState(rec.coverage), faction = rec.faction, expansion = rec.expansion, modes = rec.modes, zoneId = numId(rec.zoneId) }
	for k, v in pairs(extra or {}) do r[k] = v end
	return r
end

local function questHits(token)
	local guides = ns.Guides
	local hits = {}
	local q = tonumber(token)
	if q and guides and guides.QuestIndex then
		local ok, list = pcall(guides.QuestIndex, q)
		if ok and type(list) == "table" then
			for _, h in ipairs(list) do if h.guide then hits[h.guide] = true end end
		end
	end
	return hits, q
end

function Catalog.Search(query, filter)
	if type(query) ~= "string" then return {} end
	local tokens = {}
	for t in fold(query):gmatch("%S+") do tokens[#tokens + 1] = t end
	local i = ix()
	local mode = type(filter) == "table" and filter.mode or nil
	local out = {}
	if #tokens == 0 then return out end

	local numeric = {}
	for k, t in ipairs(tokens) do
		if t:match("^%d+$") then numeric[k] = (questHits(t)) end
	end

	local function consider(kind, id, title, rec, hay, ids, extra)
		local best = 3
		local ftitle = fold(title)
		for k, t in ipairs(tokens) do
			local s
			local idHit = ids and ids[t]
			if numeric[k] and extra and extra.guideId and numeric[k][extra.guideId] then s = 3
			elseif idHit then s = 3
			elseif ftitle:find(t, 1, true) == 1 then s = 1
			elseif hay:find(t, 1, true) then s = 2 end
			if not s then return end
			if s < best then best = s end
		end
		local r = result(kind, id, title, rec, extra)
		if kind == "guide" then r.indicators = Catalog.Indicators(id, mode) end
		r.rank = best
		out[#out + 1] = r
	end

	for _, gid in ipairs(i.guideOrder) do
		local g = i.guides[gid]
		if matchesFilter(g, filter, "guide") then
			local ids = {}
			for _, a in ipairs(g.achievementIds or {}) do ids[tostring(a)] = true end
			if g.zoneId then ids[tostring(numId(g.zoneId))] = true end
			consider("guide", gid, g.title or gid, g, guideHaystack(g, i), ids, { guideId = gid })
		end
	end
	for _, rid in ipairs(i.routeOrder) do
		local r = i.routes[rid]
		if matchesFilter(r, filter, "route") then
			local hay = fold((r.title or "") .. " " .. (r.expansion or "") .. " " .. rid)
			for _, rg in ipairs(r.guides or {}) do
				local def = guideDef(rg.guide)
				local guide = i.guides[rg.guide]
				local zone = guide and zoneOf(i, guide.zoneId)
				if guide then hay = hay .. " " .. fold(guide.title) .. " " .. fold(zone and zone.name) end
				for _, race in ipairs(def and def.races or {}) do hay = hay .. " " .. fold(race) end
			end
			local state, reasons = Catalog.Eligibility(r)
			consider("route", rid, r.title or rid, r, hay, nil, { routeId = rid, eligibility = state, reasons = reasons })
		end
	end
	for _, eid in ipairs(i.entryOrder) do
		local e = i.entries[eid]
		if matchesFilter(e, filter, e.kind) then
			local hay = fold((e.title or "") .. " " .. (e.expansion or "") .. " " .. eid)
			for _, rid in ipairs(e.routes or {}) do
				local r = i.routes[rid]
				for _, rg in ipairs(r and r.guides or {}) do
					local def = guideDef(rg.guide)
					for _, race in ipairs(def and def.races or {}) do hay = hay .. " " .. fold(race) end
				end
			end
			local state, reasons = Catalog.Eligibility(e)
			consider(e.kind, eid, e.title or eid, e, hay, nil, { entryId = eid, eligibility = state, reasons = reasons })
		end
	end
	if not (type(filter) == "table" and filter.kind and filter.kind ~= "achievement") then
		for _, aid in ipairs(i.achOrder) do
			local a = i.achievements[aid]
			if matchesFilter(a, filter, "achievement") then
				consider("achievement", aid, a.name or ("Achievement " .. aid), a, fold((a.name or "") .. " " .. aid), { [tostring(aid)] = true }, { achievementId = aid })
			end
		end
	end

	table.sort(out, function(a, b)
		if a.rank ~= b.rank then return a.rank < b.rank end
		local ta, tb = fold(a.title), fold(b.title)
		if ta ~= tb then return ta < tb end
		return tostring(a.id) < tostring(b.id)
	end)
	return out
end

------------------------------------------------------------------------------
-- Tree: expansion -> zone -> chapter (per faction); routes, entries, achievements
------------------------------------------------------------------------------

local function chapterNode(i, guide, chapter, mode)
	local gid = guide and guide.id or (chapter and chapter.guide)
	local zoneId = (chapter and numId(chapter.zoneId)) or (guide and numId(guide.zoneId))
	local node = {
		kind = "chapter", id = chapter and chapter.id or gid, guideId = gid,
		title = (guide and guide.title) or (chapter and chapter.id) or gid,
		faction = (guide and guide.faction) or (chapter and chapter.faction) or "both",
		zoneId = zoneId, coverage = covState((guide or chapter).coverage), modes = guide and guide.modes,
		minLevel = guide and guide.levels and guide.levels.min or nil,
	}
	if gid then node.indicators = Catalog.Indicators(gid, mode) end
	return node
end

function Catalog.Tree(filter)
	local i = ix()
	local mode = type(filter) == "table" and filter.mode or nil
	local byExp, order = {}, {}
	local function expansion(slug)
		slug = slug or ""
		local node = byExp[slug]
		if not node then
			node = { kind = "expansion", id = slug, title = slug == "" and K.OTHER_EXPANSION or prettySlug(slug), zones = {}, zoneIndex = {} }
			byExp[slug] = node
			order[#order + 1] = slug
		end
		return node
	end
	local function zoneNode(exp, zoneId)
		local key = zoneId or 0
		local node = exp.zoneIndex[key]
		if not node then
			local z = zoneId and i.zones[zoneId]
			local name = z and z.name or (zoneId and ns.Names and ns.Names.Zone(zoneId)) or K.OTHER_EXPANSION
			node = { kind = "zone", id = zoneId, title = name, chapters = {} }
			exp.zoneIndex[key] = node
			exp.zones[#exp.zones + 1] = node
		end
		return node
	end
	local used = {}
	local function place(guide, chapter)
		local zone = zoneOf(i, (chapter and chapter.zoneId) or (guide and guide.zoneId))
		local exp = expansion(expansionOf(guide, zone))
		local node = chapterNode(i, guide, chapter, mode)
		if matchesFilter(node, filter, "chapter") and (not (type(filter) == "table" and filter.expansion) or exp.id == filter.expansion) then
			local zn = zoneNode(exp, node.zoneId)
			zn.chapters[#zn.chapters + 1] = node
		end
	end
	for _, cid in ipairs(i.chapterOrder) do
		local c = i.chapters[cid]
		local g = c.guide and i.guides[c.guide] or nil
		if g then used[g.id] = true end
		place(g, c)
	end
	for _, gid in ipairs(i.guideOrder) do
		if not used[gid] then place(i.guides[gid], nil) end
	end
	local expansions = {}
	for _, slug in ipairs(order) do
		local exp = byExp[slug]
		exp.zoneIndex = nil
		for _, zn in ipairs(exp.zones) do
			table.sort(zn.chapters, function(a, b)
				local la, lb = a.minLevel or math.huge, b.minLevel or math.huge
				if la ~= lb then return la < lb end
				if a.title ~= b.title then return a.title < b.title end
				return tostring(a.id) < tostring(b.id)
			end)
		end
		table.sort(exp.zones, function(a, b)
			if a.title ~= b.title then return a.title < b.title end
			return tostring(a.id) < tostring(b.id)
		end)
		if #exp.zones > 0 or not (type(filter) == "table" and (filter.expansion or filter.zoneId)) then expansions[#expansions + 1] = exp end
	end
	table.sort(expansions, function(a, b) return a.title < b.title end)

	local achievementFaction = Catalog.Player().faction
	local function achNode(aid, depth, seen)
		local a = i.achievements[aid]
		local node = { kind = "achievement", id = aid, title = a and a.name or (ns.Names and ns.Names.Achievement(aid)) or tostring(aid), children = {}, faction = a and a.faction or "both" }
		node.progress = Catalog.Progress("achievement", aid, mode)
		if a and depth < K.MAX_TREE_DEPTH and not seen[aid] then
			seen[aid] = true
			for _, crit in ipairs(a.criteria or {}) do
				if crit.type == 8 and crit.assetId and appliesToFaction(i, crit, achievementFaction) then
					node.children[#node.children + 1] = achNode(crit.assetId, depth + 1, seen)
				end
			end
			seen[aid] = nil
		end
		return node
	end
	local achievements = {}
	for _, aid in ipairs(i.achOrder) do
		if not i.childAch[aid] then achievements[#achievements + 1] = achNode(aid, 1, {}) end
	end
	table.sort(achievements, function(a, b)
		local ra, rb = a.id == K.ROOT_ACHIEVEMENT and 0 or 1, b.id == K.ROOT_ACHIEVEMENT and 0 or 1
		if ra ~= rb then return ra < rb end
		return a.title < b.title
	end)

	return {
		expansions = expansions,
		routes = Catalog.Routes(type(filter) == "table" and filter or nil),
		entries = Catalog.Entries(type(filter) == "table" and filter or nil),
		achievements = achievements,
	}
end
