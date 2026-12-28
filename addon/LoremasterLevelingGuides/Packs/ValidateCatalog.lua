-- Loremaster Leveling Guides packs: pure validation, part 3 (PACK_CONTRACT 6.2, 6.2.2, 6.3, 9, 9.1):
-- the catalog index, the link checks, and Packs.ValidateSet. Pure: no registry, no
-- side effects, no reordering or de-duplication of any list. The required-key sets of
-- guideEntry and routeEntry follow the pack repo schema (6.2.2 R-8).
--
--   V.validateCatalog(idx, ctx) -> list      ctx.pack = the pack meta (id prefix of guide ids)
--   V.linkCheck(args) -> list                shared by ValidateSet and finalization
--   Packs.ValidateSet(set) -> list | nil, err
--
-- Code use in a catalog: C01 shape and missing keys, C04 id form, duplicate ids and every
-- SORTED rule, G04 displayed strings, G09 coverage and reviews, G10 provenance, G11 unmapped,
-- G13 eligibility, R01 to R05 routes, O01 duplicates, T03 unknown keys.

local ns = _G.LoremasterLevelingGuides
local Packs = ns.Packs
local K = Packs._K
local V = Packs._V
local E, W = V.E, V.W

local isPosInt, isNonNegInt, isList, isSlug, show = V.isPosInt, V.isNonNegInt, V.isList, V.isSlug, V.show

local function wordSet(text)
	local set = {}
	for word in text:gmatch("%S+") do set[word] = true end
	return set
end

local KNOWN = {
	guide = wordSet("achievementIds chapterKey coverage criteriaIds eligibility expansion faction id keywords levels modes provenance quests restrictions reviews steps title unmapped zoneId"),
	chapter = wordSet("achievementId coverage guide id provenance reviews unmapped zoneId"),
	route = wordSet("coverage endCondition entry expansion faction guides id mode optionalGroups provenance restrictions reviews title unmapped"),
	zone = wordSet("achievementIds expansion id name reviews storyAchievementId uiMapId unmapped"),
	achievement = wordSet("achievementId criteria faction id name reviews unmapped"),
	entry = wordSet("coverage eligibility expansion faction id kind reviews routes title unmapped"),
}

local function slugPath(s)
	if type(s) ~= "string" or s == "" then return false end
	for segment in (s .. "/"):gmatch("([^/]*)/") do
		if not isSlug(segment) then return false end
	end
	return true
end

local function idForm(prefix, id)
	return type(id) == "string" and id:sub(1, #prefix) == prefix and slugPath(id:sub(#prefix + 1))
end

-- A field scope: `add(code, severity, key|nil, what)` reports on `path[.key]` inside `where`.
-- `shape` is the code for malformed or missing keys (C01; R02 for the route shape).
local function scope(r, e, path, where, shape)
	local s = { r = r, e = e, path = path, where = where, shape = shape or "C01" }
	function s.add(code, severity, key, what)
		V.add(r, code, severity, key and (path .. "." .. key) or path, where, what)
	end
	return s
end

local function need(s, key, code)
	if s.e[key] == nil then
		s.add(code or s.shape, E, key, "required key '" .. key .. "' is missing")
		return false
	end
	return true
end

local function posInt(s, key, required)
	local v = s.e[key]
	if v == nil then
		if required then need(s, key) end
		return
	end
	if not isPosInt(v) then s.add(s.shape, E, key, key .. " must be a positive integer") end
end

local function nonNeg(s, key)
	local v = s.e[key]
	if v ~= nil and not isNonNegInt(v) then s.add(s.shape, E, key, key .. " must be an integer >= 0") end
end

local function slug(s, key)
	local v = s.e[key]
	if v ~= nil and not isSlug(v) then s.add(s.shape, E, key, key .. " must be a lowercase kebab-case slug") end
end

local function text(s, key, required, limit)
	local v = s.e[key]
	if v == nil then
		if required then need(s, key) end
		return
	end
	if type(v) ~= "string" then return s.add(s.shape, E, key, key .. " must be a string") end
	local why = V.displayProblem(v, limit)
	if why then s.add("G04", E, key, key .. " " .. why) end
end

local function enum(s, key, set, required, hint, extra)
	local v = s.e[key]
	if v == nil then
		if required then need(s, key) end
		return
	end
	if type(v) ~= "string" or not set[v] then s.add(s.shape, E, key, key .. " " .. show(v) .. " must be " .. hint .. (extra or "")) end
end

-- A SORTED set of integers (9.1, 6.2.2 R-5): positive, unique, ascending numerically.
local function intSet(s, key)
	local list = s.e[key]
	if list == nil then return end
	if not isList(list) then return s.add(s.shape, E, key, key .. " must be a list of positive integers") end
	local ok = true
	for i = 1, #list do
		if not isPosInt(list[i]) then
			ok = false
			s.add(s.shape, E, key .. "[" .. i .. "]", key .. " entry " .. i .. " must be a positive integer")
		end
	end
	if ok then
		local order, at = V.orderProblem(list)
		if order then s.add("C04", E, key, key .. " is " .. order .. " at entry " .. at .. " (sorted ascending, unique)") end
	end
end

local function coverage(s, allowUnmapped)
	local c = s.e.coverage
	local set = allowUnmapped and K.CATALOG_COVERAGE or K.COVERAGE
	if not set[c] then
		local hint = allowUnmapped and "'unmapped', 'draft', 'validated' or 'playtested'" or "'draft', 'validated' or 'playtested' ('unmapped' is never a guide state)"
		s.add("G09", E, "coverage", "coverage " .. show(c) .. " must be " .. hint)
	elseif (c == "validated" or c == "playtested") and not (isList(s.e.reviews) and #s.e.reviews > 0) then
		s.add("G09", E, "reviews", "coverage '" .. c .. "' needs a non-empty reviews list")
	end
end

local function provenance(s)
	V.checkProvenance(s.r, s.e.provenance, s.path .. ".provenance", s.where, "G10", "C04", true)
end

-- reviews and unmapped: required lists on some entry kinds (6.2.2 R-2), checked whenever present.
local function lists(s, reviewsRequired, unmappedRequired)
	local e = s.e
	if reviewsRequired and e.reviews == nil then s.add("G09", E, "reviews", "reviews is required (a list, possibly empty)") end
	if unmappedRequired and e.unmapped == nil then s.add("G11", E, "unmapped", "unmapped is required (a list, possibly empty)") end
	if e.reviews ~= nil then V.checkReviews(s.r, e.reviews, s.path .. ".reviews", s.where, "G09") end
	if e.unmapped ~= nil then V.checkUnmappedList(s.r, e.unmapped, s.path .. ".unmapped", s.where) end
end

local function eligibility(s)
	if s.e.eligibility ~= nil then V.checkEligibility(s.r, s.e.eligibility, s.path .. ".eligibility", s.where) end
end

-- R-7: restrictions is accepted and ignored. Only its type and the three timeline members are
-- looked at; null is an absent key in Lua, so "all three present" cannot be checked.
local function restrictions(s)
	local value = s.e.restrictions
	if value == nil then return end
	if type(value) ~= "table" then return s.add(s.shape, E, "restrictions", "restrictions must be a table") end
	local timeline = value.timeline
	if timeline == nil then return end
	if type(timeline) ~= "table" then return s.add(s.shape, E, "restrictions.timeline", "restrictions.timeline must be a table") end
	for _, member in ipairs({ "added", "removed", "unobtainablePhase" }) do
		local v = timeline[member]
		if v ~= nil and (type(v) ~= "string" or v == "") then
			s.add(s.shape, E, "restrictions.timeline." .. member, "restrictions.timeline." .. member .. " must be a non-empty string or absent")
		end
	end
end

local function knownKeys(s, kind)
	V.checkKeys(s.r, s.e, KNOWN[kind], nil, s.path, s.where)
end

-- A guide id of this pack: a foreign prefix cannot resolve, so it is C02 when the pack is known.
local function packGuideId(s, key, ctx, required, code)
	local id = s.e[key]
	if id == nil then
		if required then need(s, key) end
		return
	end
	local problem = V.guideIdProblem(id)
	if problem then
		s.add(code or s.shape, E, key, key .. " " .. show(id) .. " " .. problem)
	elseif ctx.packId and id:sub(1, #ctx.packId + 1) ~= ctx.packId .. "/" then
		s.add("C02", E, key, key .. " " .. show(id) .. " does not belong to pack " .. show(ctx.packId))
	end
end

----------------------------------------------------------------------------------------------------
-- entries

local function guideEntry(r, e, path, where, ctx)
	local s = scope(r, e, path, where)
	if need(s, "id") then
		local id = e.id
		local problem = V.guideIdProblem(id)
		if problem then
			s.add("C04", E, "id", "guide id " .. show(id) .. " " .. problem)
		elseif ctx.packId and id:sub(1, #ctx.packId + 1) ~= ctx.packId .. "/" then
			s.add("C02", E, "id", "guide id " .. show(id) .. " does not belong to pack " .. show(ctx.packId))
		end
	end
	text(s, "title", true, K.MAX_GUIDE_TITLE)

	local modes = e.modes
	if modes == nil then
		need(s, "modes")
	elseif not isList(modes) or #modes == 0 then
		s.add("C01", E, "modes", "modes must be a non-empty list")
	else
		local ok = true
		for i = 1, #modes do
			if type(modes[i]) ~= "string" or not K.MODES[modes[i]] then
				ok = false
				s.add("C01", E, "modes[" .. i .. "]", "mode " .. show(modes[i]) .. " must be 'leveling' or 'loremaster'")
			end
		end
		if ok then
			local order, at = V.orderProblem(modes)
			if order then s.add("C04", E, "modes", "modes is " .. order .. " at entry " .. at .. " (sorted ascending, unique)") end
		end
	end

	if e.faction == "both" then
		s.add("C01", E, "faction", "a guide entry omits faction for 'both' (PACK_CONTRACT 3.6)")
	else
		enum(s, "faction", K.FACTIONS, false, "'Alliance' or 'Horde' (absent means either)")
	end
	need(s, "coverage", "G09")
	if e.coverage ~= nil then coverage(s, false) end
	if e.provenance == nil then s.add("G10", E, "provenance", "provenance is required") else provenance(s) end
	lists(s, true, true)

	slug(s, "expansion")
	slug(s, "chapterKey")
	posInt(s, "zoneId")
	intSet(s, "achievementIds")
	intSet(s, "criteriaIds")
	nonNeg(s, "quests")
	nonNeg(s, "steps")
	if e.levels ~= nil then
		local lv = e.levels
		if type(lv) ~= "table" then
			s.add("C01", E, "levels", "levels must be a table { min, max }")
		else
			local ls = scope(r, lv, path .. ".levels", where)
			posInt(ls, "min")
			posInt(ls, "max")
			if isPosInt(lv.min) and isPosInt(lv.max) and lv.max < lv.min then ls.add("C01", E, "max", "levels.max is below min") end
			V.checkKeys(r, lv, { min = true, max = true }, nil, path .. ".levels", where)
		end
	end
	if e.keywords ~= nil then
		if not isList(e.keywords) then
			s.add("C01", E, "keywords", "keywords must be a list of strings")
		else
			for i = 1, #e.keywords do
				local why = V.displayProblem(e.keywords[i])
				if why then s.add("G04", E, "keywords[" .. i .. "]", "keywords entry " .. i .. " " .. why) end
			end
		end
	end
	eligibility(s)
	restrictions(s)
	knownKeys(s, "guide")
end

local function chapterEntry(r, e, path, where, ctx)
	local s = scope(r, e, path, where)
	if need(s, "id") and not (type(e.id) == "string" and isSlug(e.id:match("^chapter:(.+)$"))) then
		s.add("C04", E, "id", "chapter id " .. show(e.id) .. " must look like chapter:<slug> with no slash")
	end
	need(s, "coverage", "G09")
	if e.coverage ~= nil then coverage(s, true) end
	if e.provenance == nil then s.add("G10", E, "provenance", "provenance is required") else provenance(s) end
	lists(s, true, true)
	posInt(s, "zoneId")
	posInt(s, "achievementId")
	packGuideId(s, "guide", ctx, false)
	knownKeys(s, "chapter")
end

local function routeEntryShape(s, value, key)
	local at = s.path .. "." .. key
	if type(value) ~= "table" then return s.add("R02", E, key, key .. " must be a table { kind = ... } (PACK_CONTRACT 4.9)") end
	local es = scope(s.r, value, at, s.where, "R02")
	if type(value.kind) ~= "string" or not K.ENTRY_KINDS[value.kind] then
		es.add("R02", E, "kind", key .. ".kind " .. show(value.kind) .. " is not a valid entry kind")
	end
	posInt(es, "level")
	posInt(es, "quest")
	posInt(es, "map")
	for _, axis in ipairs({ "x", "y" }) do
		local v = value[axis]
		if v ~= nil and (type(v) ~= "number" or not (v >= 0 and v <= 100)) then es.add("R02", E, axis, axis .. " must be a number from 0 to 100") end
	end
	slug(es, "expansion")
	text(es, "note", false)
	if value.guide ~= nil then
		local problem = V.guideIdProblem(value.guide)
		if problem then es.add("R02", E, "guide", "guide " .. show(value.guide) .. " " .. problem) end
	end
	V.checkKeys(s.r, value, { kind = true, level = true, quest = true, map = true, x = true, y = true, expansion = true, guide = true, note = true }, nil, at, s.where)
end

local function routeEntry(r, e, path, where, ctx)
	local s = scope(r, e, path, where, "R02")
	if need(s, "id", "C01") and not idForm("route:", e.id) then
		s.add("C04", E, "id", "route id " .. show(e.id) .. " must look like route:<slug>")
	end
	-- R01: a route needs a title; the displayed-string rules still apply to it
	local title = e.title
	if type(title) ~= "string" or title == "" then
		s.add("R01", E, "title", "route title is missing or empty")
	else
		local why = V.displayProblem(title)
		if why then s.add("G04", E, "title", "title " .. why) end
	end
	enum(s, "mode", K.MODES, true, "a single 'leveling' or 'loremaster' (a both-mode route is two records)")
	enum(s, "faction", K.CATALOG_FACTIONS, false, "'Alliance', 'Horde' or 'both'")
	slug(s, "expansion")
	if e.entry ~= nil then routeEntryShape(s, e.entry, "entry") end
	if e.endCondition ~= nil then
		local ec = e.endCondition
		if type(ec) ~= "table" then
			s.add("R02", E, "endCondition", "endCondition must be a table { type, value }")
		else
			local cs = scope(r, ec, path .. ".endCondition", where, "R02")
			enum(cs, "type", K.END_CONDITIONS, true, "'level', 'achievement' or 'quest'")
			posInt(cs, "value", true)
			V.checkKeys(r, ec, { type = true, value = true }, nil, path .. ".endCondition", where)
		end
	end
	need(s, "coverage", "G09")
	if e.coverage ~= nil then coverage(s, true) end
	if e.provenance == nil then s.add("G10", E, "provenance", "provenance is required") else provenance(s) end
	lists(s, false, true)
	restrictions(s)

	local declared = {}
	local groups = e.optionalGroups
	if groups == nil then
		need(s, "optionalGroups")
	elseif not isList(groups) then
		s.add("R02", E, "optionalGroups", "optionalGroups must be a list of { id, title?, reason? }")
	else
		for i = 1, #groups do
			local g = groups[i]
			local at = path .. ".optionalGroups[" .. i .. "]"
			if type(g) ~= "table" or not isSlug(g.id) then
				V.add(r, "R02", E, at, where, "optionalGroups entry " .. i .. " needs an id that is a lowercase kebab-case slug")
			else
				if declared[g.id] then
					V.add(r, "O01", E, at .. ".id", where, "optionalGroups id " .. show(g.id) .. " is not unique")
				end
				declared[g.id] = true
				local gs = scope(r, g, at, where, "R02")
				text(gs, "title", false)
				text(gs, "reason", false)
				V.checkKeys(r, g, { id = true, title = true, reason = true }, nil, at, where)
			end
		end
	end

	local guides = e.guides
	if guides == nil then
		need(s, "guides")
	elseif not isList(guides) then
		s.add("R02", E, "guides", "guides must be a list of { guide, optionalGroup? }")
	else
		local seen = {}
		for i = 1, #guides do
			local g = guides[i]
			local at = path .. ".guides[" .. i .. "]"
			if type(g) ~= "table" then
				V.add(r, "R02", E, at, where, "guides entry " .. i .. " must be a table { guide, optionalGroup? }")
			else
				local problem = V.guideIdProblem(g.guide)
				if problem then
					V.add(r, "R02", E, at .. ".guide", where, "guides entry " .. i .. ": guide " .. show(g.guide) .. " " .. problem)
				elseif seen[g.guide] then
					V.add(r, "R04", E, at .. ".guide", where, "guide " .. show(g.guide) .. " appears more than once (first at entry " .. seen[g.guide] .. ")")
					V.add(r, "O01", E, at .. ".guide", where, "route guide " .. show(g.guide) .. " is not unique")
				else
					seen[g.guide] = i
				end
				if g.optionalGroup ~= nil then
					if not isSlug(g.optionalGroup) then
						V.add(r, "R02", E, at .. ".optionalGroup", where, "guides entry " .. i .. ": optionalGroup must be a slug")
					elseif not declared[g.optionalGroup] then
						V.add(r, "R05", E, at .. ".optionalGroup", where, "optionalGroup " .. show(g.optionalGroup) .. " is not declared in this route's optionalGroups")
					end
				end
				V.checkKeys(r, g, { guide = true, optionalGroup = true }, nil, at, where)
			end
		end
	end
	knownKeys(s, "route")
end

local function zoneEntry(r, e, path, where)
	local s = scope(r, e, path, where)
	posInt(s, "uiMapId", true)
	if need(s, "id") then
		if type(e.id) ~= "string" or not e.id:match("^zone:%d+$") then
			s.add("C04", E, "id", "zone id " .. show(e.id) .. " must look like zone:<uiMapId>")
		elseif isPosInt(e.uiMapId) and e.id ~= "zone:" .. string.format("%d", e.uiMapId) then
			s.add("C04", E, "id", "zone id " .. e.id .. " does not match uiMapId " .. string.format("%d", e.uiMapId))
		end
	end
	text(s, "name", false)
	slug(s, "expansion")
	intSet(s, "achievementIds")
	posInt(s, "storyAchievementId")
	lists(s, false, false)
	knownKeys(s, "zone")
end

local function achievementEntry(r, e, path, where)
	local s = scope(r, e, path, where)
	posInt(s, "achievementId", true)
	if need(s, "id") then
		if type(e.id) ~= "string" or not e.id:match("^ach:%d+$") then
			s.add("C04", E, "id", "achievement id " .. show(e.id) .. " must look like ach:<n>")
		elseif isPosInt(e.achievementId) and e.id ~= "ach:" .. string.format("%d", e.achievementId) then
			s.add("C04", E, "id", "achievement id " .. e.id .. " does not match achievementId " .. string.format("%d", e.achievementId))
		end
	end
	text(s, "name", false)
	enum(s, "faction", K.CATALOG_FACTIONS, false, "'Alliance', 'Horde' or 'both'")
	if e.criteria ~= nil then
		if not isList(e.criteria) then
			s.add("C01", E, "criteria", "criteria must be a list of { criteriaId, ... }")
		else
			for i = 1, #e.criteria do
				local c = e.criteria[i]
				local at = path .. ".criteria[" .. i .. "]"
				if type(c) ~= "table" then
					V.add(r, "C01", E, at, where, "criteria entry " .. i .. " must be a table")
				else
					local cs = scope(r, c, at, where)
					posInt(cs, "criteriaId", true)
					nonNeg(cs, "type")
					nonNeg(cs, "assetId")
					posInt(cs, "quest")
					text(cs, "name", false)
					V.checkKeys(r, c, { criteriaId = true, type = true, assetId = true, name = true, quest = true }, nil, at, where)
				end
			end
		end
	end
	lists(s, false, false)
	knownKeys(s, "achievement")
end

local function entryRecord(r, e, path, where)
	local s = scope(r, e, path, where)
	if need(s, "id") and not idForm("entry:", e.id) then
		s.add("C04", E, "id", "entry id " .. show(e.id) .. " must look like entry:<slug>")
	end
	enum(s, "kind", K.CATALOG_ENTRY_KINDS, true, "'chromie' or 'start'")
	text(s, "title", true)
	need(s, "coverage", "G09")
	if e.coverage ~= nil then coverage(s, true) end
	enum(s, "faction", K.CATALOG_FACTIONS, false, "'Alliance', 'Horde' or 'both'")
	slug(s, "expansion")
	eligibility(s)
	if e.routes ~= nil then
		if not isList(e.routes) then
			s.add("C01", E, "routes", "routes must be a list of route ids")
		else
			for i = 1, #e.routes do
				if not idForm("route:", e.routes[i]) then s.add("C01", E, "routes[" .. i .. "]", "routes entry " .. i .. " must look like route:<slug>") end
			end
		end
	end
	lists(s, false, false)
	knownKeys(s, "entry")
end

local ARRAYS = {
	{ key = "guides", check = guideEntry },
	{ key = "chapters", check = chapterEntry },
	{ key = "routes", check = routeEntry },
	{ key = "zones", check = zoneEntry },
	{ key = "achievements", check = achievementEntry },
	{ key = "entries", check = entryRecord },
}

local function checkArray(r, idx, spec, ctx)
	local key = spec.key
	local arr = idx[key]
	if arr == nil then return V.add(r, "C01", E, key, key, "'" .. key .. "' is required, a list") end
	if not isList(arr) then return V.add(r, "C01", E, key, key, "'" .. key .. "' must be a list") end
	local seen, prev = {}, nil
	for i = 1, #arr do
		local e = arr[i]
		local path = key .. "[" .. i .. "]"
		local id = type(e) == "table" and type(e.id) == "string" and e.id or nil
		if type(e) ~= "table" then
			V.add(r, "C01", E, path, path, "entry " .. i .. " must be a table")
		else
			local where = path .. (id and (" (" .. V.idText(id) .. ")") or "")
			spec.check(r, e, path, where, ctx)
			if id then
				if seen[id] then
					V.add(r, "C04", E, path .. ".id", where, "duplicate id " .. show(id) .. " (first at entry " .. seen[id] .. ")")
				else
					seen[id] = i
					if prev and V.ordinal(prev, id) > 0 then
						V.add(r, "C04", E, path .. ".id", where, "id " .. show(id) .. " is out of order after " .. show(prev) .. " (entry arrays are sorted by id, ordinal)")
					end
					prev = id
				end
			end
		end
	end
end

function V.validateCatalog(idx, ctx)
	local pack = ctx and type(ctx.pack) == "table" and ctx.pack or nil
	local packId = pack and type(pack.id) == "string" and pack.id or nil
	local r = V.report("catalog", V.idText(packId))
	if type(idx) ~= "table" then
		V.add(r, "C01", E, "", "catalog", "index must be a table")
		return r.list
	end
	local function add(code, key, what) V.add(r, code, E, key, key, what) end

	if idx.catalogSchema ~= 1 then add("C01", "catalogSchema", "catalogSchema must be 1, got " .. show(idx.catalogSchema)) end
	if not V.isBuild(idx.gameBuild) then add("C01", "gameBuild", "gameBuild is required, a build like 12.1.7.71586") end
	if idx.generated ~= true then add("C01", "generated", "generated must be true") end

	local arrayCtx = { packId = packId }
	for i = 1, #ARRAYS do checkArray(r, idx, ARRAYS[i], arrayCtx) end

	V.checkKeys(r, idx, Packs._Grammar.KNOWN_CATALOG, nil, "", "catalog")
	return r.list
end

----------------------------------------------------------------------------------------------------
-- link checks (shared by Packs.ValidateSet and finalization)

-- args: pack (meta), defs (the pack's guides, connectors included), catalog (table or nil),
-- mode "set" (the set is the only resolver, so ids of other packs are not checked) or
-- "registry" (resolve(id) -> boolean answers for any pack).
function V.linkCheck(a)
	local list = {}
	local function append(r)
		for i = 1, #r.list do list[#list + 1] = r.list[i] end
	end
	local packId = type(a.pack) == "table" and type(a.pack.id) == "string" and a.pack.id or nil
	local prefix = packId and (packId .. "/") or nil
	local registry = a.mode == "registry"

	local own, order = {}, {}
	for i = 1, #a.defs do
		local d = a.defs[i]
		if type(d) == "table" and type(d.id) == "string" and own[d.id] == nil then
			own[d.id] = d
			order[#order + 1] = d.id
		end
	end
	local function isOwn(id) return prefix ~= nil and id:sub(1, #prefix) == prefix end
	local function exists(id)
		if own[id] then return true end
		return registry and a.resolve ~= nil and a.resolve(id) == true
	end
	local where = registry and "the registry" or "the set"

	for i = 1, #order do
		local d = own[order[i]]
		local r = V.report("guide", V.idText(d.id))
		for _, key in ipairs({ "entry", "exit" }) do
			local v = d[key]
			if type(v) == "table" and v.kind == "guide" and type(v.guide) == "string" and v.guide ~= d.id and not V.guideIdProblem(v.guide) then
				if not exists(v.guide) and (registry or isOwn(v.guide)) then
					V.add(r, "G15", W, key .. ".guide", key .. ".guide", "guide " .. show(v.guide) .. " is not in " .. where .. " (the pack may be absent)")
				end
			end
		end
		append(r)
	end

	local cat = a.catalog
	if type(cat) ~= "table" then return list end
	local r = V.report("catalog", V.idText(packId))
	local entryIds = {}

	if isList(cat.guides) then
		for i = 1, #cat.guides do
			local e = cat.guides[i]
			if type(e) == "table" and type(e.id) == "string" then
				entryIds[e.id] = true
				if isOwn(e.id) then
					local path = "guides[" .. i .. "]"
					local at = path .. " (" .. V.idText(e.id) .. ")"
					local def = own[e.id]
					if not def then
						V.add(r, "C02", E, path .. ".id", at, "guideEntry id " .. show(e.id) .. " does not resolve to a guide of pack " .. show(packId))
					elseif type(e.coverage) == "string" and def.coverage ~= e.coverage then
						V.add(r, "C05", E, path .. ".coverage", at, "coverage " .. show(e.coverage) .. " differs from the guide's " .. show(def.coverage))
					end
				end
			end
		end
	end
	if isList(cat.chapters) then
		for i = 1, #cat.chapters do
			local e = cat.chapters[i]
			if type(e) == "table" and type(e.guide) == "string" and isOwn(e.guide) then
				local path = "chapters[" .. i .. "]"
				local at = path .. (type(e.id) == "string" and (" (" .. V.idText(e.id) .. ")") or "")
				local def = own[e.guide]
				if not def then
					V.add(r, "C02", E, path .. ".guide", at, "chapter guide " .. show(e.guide) .. " does not resolve to a guide of pack " .. show(packId))
				elseif type(e.coverage) == "string" and def.coverage ~= e.coverage then
					V.add(r, "C05", E, path .. ".coverage", at, "coverage " .. show(e.coverage) .. " differs from the guide's " .. show(def.coverage))
				end
			end
		end
	end
	if isList(cat.routes) then
		for i = 1, #cat.routes do
			local e = cat.routes[i]
			if type(e) == "table" and isList(e.guides) then
				local path = "routes[" .. i .. "]"
				local at = path .. (type(e.id) == "string" and (" (" .. V.idText(e.id) .. ")") or "")
				for j = 1, #e.guides do
					local g = e.guides[j]
					local id = type(g) == "table" and g.guide or nil
					if type(id) == "string" and not V.guideIdProblem(id) and (registry or isOwn(id)) and not exists(id) then
						V.add(r, "R03", E, path .. ".guides[" .. j .. "].guide", at, "guide " .. show(id) .. " does not resolve to a guide in " .. where)
					end
				end
			end
		end
	end
	if isList(cat.guides) then
		for i = 1, #order do
			if not entryIds[order[i]] then
				V.add(r, "C03", W, "guides", "guides", "guide " .. show(order[i]) .. " has no guideEntry in the catalog")
			end
		end
	end
	append(r)
	return list
end

----------------------------------------------------------------------------------------------------
-- Packs.ValidateSet

local function asList(value, name)
	if value == nil then return {} end
	if not isList(value) then return nil, "set." .. name .. " must be a list" end
	return value
end

local function validateSet(set)
	local guides, err = asList(set.guides, "guides")
	if not guides then return nil, err end
	local connectors
	connectors, err = asList(set.connectors, "connectors")
	if not connectors then return nil, err end
	if set.catalog ~= nil and type(set.catalog) ~= "table" then return nil, "set.catalog must be a table or nil" end

	local out = {}
	local function append(items)
		for i = 1, #items do out[#out + 1] = items[i] end
	end
	local meta = set.pack
	local base = { pack = type(meta) == "table" and meta or nil, clientBuild = set.clientBuild }

	append(V.validatePack(meta, base))
	local packId = type(meta) == "table" and type(meta.id) == "string" and meta.id or nil

	local defs = {}
	local shared = V.report("set", V.idText(packId))
	local firstSeen = {}
	local function member(def, i, field, connector)
		append(V.validateGuide(def, { pack = base.pack, connector = connector }))
		if type(def) == "table" and type(def.id) == "string" then
			local at = field .. "[" .. i .. "]"
			if firstSeen[def.id] then
				V.add(shared, "O01", E, at .. ".id", at .. " (" .. V.idText(def.id) .. ")", "duplicate guide id (first at " .. firstSeen[def.id] .. ")")
			else
				firstSeen[def.id] = at
			end
		end
		defs[#defs + 1] = def
	end
	for i = 1, #guides do member(guides[i], i, "guides", false) end
	for i = 1, #connectors do member(connectors[i], i, "connectors", true) end
	append(shared.list)

	if set.catalog ~= nil then append(V.validateCatalog(set.catalog, base)) end
	append(V.linkCheck({ pack = meta, defs = defs, catalog = set.catalog, mode = "set" }))
	return out
end

function Packs.ValidateSet(set)
	if type(set) ~= "table" then return nil, "set must be a table { pack, guides, catalog, connectors }" end
	local ok, list, err = pcall(validateSet, set)
	if not ok then return nil, "internal error in validation: " .. tostring(list) end
	if not list then return nil, err end
	return list
end
