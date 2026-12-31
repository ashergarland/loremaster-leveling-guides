-- Loremaster Leveling Guides packs: pure validation, part 2 (PACK_CONTRACT 3, 4, 9): the
-- guide table. Shared sub-checkers (expressions, eligibility, provenance,
-- reviews, unmapped lists, `only`) are exported on Packs._V for the catalog
-- validator. Pure: no registry, no side effects, no reordering of any list.
--
--   V.validateGuide(def, ctx) -> list     ctx.pack = meta, ctx.connector = true|false|nil
--
-- Codes: G01 to G17, S01 to S10, T01 to T14 and O01 (duplicate step keys,
-- optionalGroups ids and goal keys). G02, G03 need the registry and are in Packs.lua.

local ns = _G.LoremasterLevelingGuides
local Packs = ns.Packs
local K = Packs._K
local G = Packs._Grammar
local V = Packs._V
local E, W = V.E, V.W

local floor, huge, abs = math.floor, math.huge, math.abs
local isPosInt, isList, show = V.isPosInt, V.isList, V.show

-- nil for a strictly ascending list, else "duplicate" or "not sorted" and the index.
-- Numbers compare numerically, strings by ordinal bytes (6.2.2 R-5).
function V.orderProblem(list)
	for i = 2, #list do
		local prev, value = list[i - 1], list[i]
		local c
		if type(value) == "number" then
			c = prev < value and -1 or (prev > value and 1 or 0)
		else
			c = V.ordinal(prev, value)
		end
		if c == 0 then return "duplicate", i end
		if c > 0 then return "not sorted", i end
	end
	return nil
end

-- A list of non-empty strings; returns the reason it is not, or nil.
local function stringListProblem(list)
	if not isList(list) then return "must be a list" end
	for i = 1, #list do
		if type(list[i]) ~= "string" or list[i] == "" then return "entry " .. i .. " must be a non-empty string" end
	end
	return nil
end
V.stringListProblem = stringListProblem

-- G13: the CONTRACT 5 expression in Lua form (4.3).
local FORMS = { "all", "any", "quest", "level", "achievement", "reputation", "unmapped" }

function V.checkExpr(r, e, path, where, depth)
	depth = depth or 1
	local function bad(what) V.add(r, "G13", E, path, where, what) end
	if type(e) ~= "table" then return bad("expression must be a table") end
	if depth > K.MAX_EXPR_DEPTH then return bad("expression is nested deeper than " .. K.MAX_EXPR_DEPTH .. " levels") end
	local form
	for i = 1, #FORMS do
		if e[FORMS[i]] ~= nil then form = FORMS[i] break end
	end
	if not form then return bad("unknown expression; expected all, any, quest, level, achievement, reputation or unmapped") end
	local keys = V.sortedKeys(e)
	for i = 1, #keys do
		local key = keys[i]
		if key ~= form and not (form == "quest" and key == "state") and not (form == "reputation" and (key == "minimum" or key == "below")) then
			bad("unknown key " .. show(key) .. " in a " .. form .. " expression")
		end
	end
	local value = e[form]
	if form == "all" or form == "any" then
		if not isList(value) then return bad(form .. " must be a list") end
		if form == "any" and #value == 0 then return bad("{ any = {} } is invalid; any needs at least one operand") end
		for i = 1, #value do
			V.checkExpr(r, value[i], path .. "." .. form .. "[" .. i .. "]", where, depth + 1)
		end
	elseif form == "quest" then
		if not isPosInt(value) then bad("quest must be a positive integer") end
		if not K.QUEST_STATES[e.state] then bad("quest needs state 'completed', 'active' or 'completedOrActive'") end
	elseif form == "reputation" then
		local lower = (e.minimum == 0 or isPosInt(e.minimum)) and e.below == nil
		local upper = isPosInt(e.below) and e.minimum == nil
		if not isPosInt(value) or not (lower or upper) then bad("reputation needs a faction and one standing bound") end
	elseif form == "unmapped" then
		if type(value) ~= "string" or value == "" then bad("unmapped must be a non-empty reason string") end
	elseif not isPosInt(value) then
		bad(form .. " must be a positive integer")
	end
end

-- The level constraint of a requires expression (4.4): the largest `level` leaf among the
-- conjuncts of a top-level all, or the sole level leaf; nil when there is none.
function V.levelConstraint(e)
	if type(e) ~= "table" then return nil end
	if e.level ~= nil and e.all == nil and e.any == nil then
		return isPosInt(e.level) and e.level or nil
	end
	if isList(e.all) then
		local best
		for i = 1, #e.all do
			local c = e.all[i]
			if type(c) == "table" and c.all == nil and c.any == nil and isPosInt(c.level) then
				if not best or c.level > best then best = c.level end
			end
		end
		return best
	end
	return nil
end

-- G13 (also used for catalog entries): eligibility table of 4.3.
function V.checkEligibility(r, el, path, where)
	local function bad(code, what, at) V.add(r, code, E, at or path, where, what) end
	if type(el) ~= "table" then return bad("G13", "eligibility must be a table") end
	if el.level ~= nil then
		local lv = el.level
		if type(lv) ~= "table" then
			bad("G13", "eligibility.level must be a table { min, max }", path .. ".level")
		else
			if lv.min ~= nil and not isPosInt(lv.min) then bad("G13", "eligibility.level.min must be an integer >= 1", path .. ".level.min") end
			if lv.max ~= nil and not isPosInt(lv.max) then bad("G13", "eligibility.level.max must be an integer >= 1", path .. ".level.max") end
			if isPosInt(lv.min) and isPosInt(lv.max) and lv.max < lv.min then bad("G13", "eligibility.level.max is below min", path .. ".level") end
			V.checkKeys(r, lv, { min = true, max = true }, nil, path .. ".level", where)
		end
	end
	if el.requires ~= nil then V.checkExpr(r, el.requires, path .. ".requires", where) end
	if el.chromie ~= nil then
		local c = el.chromie
		if type(c) ~= "table" then
			bad("G13", "eligibility.chromie must be a table", path .. ".chromie")
		else
			if c.expansion ~= nil and not V.isSlug(c.expansion) then bad("G13", "eligibility.chromie.expansion must be a slug", path .. ".chromie.expansion") end
			if c.optionId ~= nil and not isPosInt(c.optionId) then bad("G13", "eligibility.chromie.optionId must be a positive integer", path .. ".chromie.optionId") end
			V.checkKeys(r, c, { expansion = true, optionId = true }, nil, path .. ".chromie", where)
		end
	end
	if el.note ~= nil then
		local why = V.displayProblem(el.note)
		if why then bad("G04", "eligibility.note " .. why, path .. ".note") end
	end
	V.checkKeys(r, el, { level = true, requires = true, chromie = true, note = true }, nil, path, where)
end

-- G11: unmapped = { { field, reason } } with non-empty strings.
function V.checkUnmappedList(r, list, path, where)
	if not isList(list) then return V.add(r, "G11", E, path, where, "unmapped must be a list of { field, reason }") end
	for i = 1, #list do
		local u = list[i]
		local at = path .. "[" .. i .. "]"
		if type(u) ~= "table" or type(u.field) ~= "string" or u.field == "" or type(u.reason) ~= "string" or u.reason == "" then
			V.add(r, "G11", E, at, where, "unmapped entry " .. i .. " must be { field, reason } with non-empty strings")
		else
			V.checkKeys(r, u, { field = true, reason = true }, nil, at, where)
		end
	end
end

-- reviews = { { reviewerKind, build, evidence } }; a null build is an absent key in Lua.
function V.checkReviews(r, reviews, path, where, code)
	if not isList(reviews) then return V.add(r, code, E, path, where, "reviews must be a list") end
	for i = 1, #reviews do
		local rv = reviews[i]
		local at = path .. "[" .. i .. "]"
		if type(rv) ~= "table" then
			V.add(r, code, E, at, where, "review " .. i .. " must be a table { reviewerKind, build, evidence }")
		else
			if type(rv.reviewerKind) ~= "string" or rv.reviewerKind == "" then
				V.add(r, code, E, at .. ".reviewerKind", where, "review " .. i .. ": reviewerKind must be a non-empty string")
			end
			if rv.build ~= nil and not V.isBuild(rv.build) then
				V.add(r, code, E, at .. ".build", where, "review " .. i .. ": build must be a build like 12.1.7.71586 or absent")
			end
			local evidence = rv.evidence
			local why
			if type(evidence) ~= "table" then why = "must be a list" else why = stringListProblem(evidence) end
			if why or #evidence == 0 then
				V.add(r, code, E, at .. ".evidence", where, "review " .. i .. ": evidence must be a non-empty list of strings")
			end
			V.checkKeys(r, rv, { reviewerKind = true, build = true, evidence = true }, nil, at, where)
		end
	end
end

-- provenance = { sources (sorted, unique), validation, records }.
-- `shapeCode` for malformed content, `sortCode` for an unsorted or duplicated sources list.
function V.checkProvenance(r, p, path, where, shapeCode, sortCode, requireRecords)
	local function bad(code, what, at) V.add(r, code, E, at or path, where, what) end
	if type(p) ~= "table" then return bad(shapeCode, "provenance is required and must be a table { sources, validation, records }") end
	local s = p.sources
	if not isList(s) or #s == 0 then
		bad(shapeCode, "provenance.sources must be a non-empty list", path .. ".sources")
	else
		local why = stringListProblem(s)
		if why then
			bad(shapeCode, "provenance.sources " .. why, path .. ".sources")
		else
			local order, at = V.orderProblem(s)
			if order then bad(sortCode, "provenance.sources is " .. order .. " at entry " .. at .. " (sorted ascending, unique)", path .. ".sources") end
			for i = 1, #s do
				if not K.PROVENANCE_SOURCES[s[i]] then
					V.add(r, "T03", W, path .. ".sources[" .. i .. "]", where, "unlisted provenance source " .. show(s[i]))
				end
			end
		end
	end
	if not K.VALIDATION[p.validation] then
		bad(shapeCode, "provenance.validation must be one of unverified, source-reported, cross-checked, reviewed, client-confirmed", path .. ".validation")
	end
	if p.records == nil then
		if requireRecords then bad(shapeCode, "provenance.records is required (an integer >= 0)", path .. ".records") end
	elseif not V.isNonNegInt(p.records) then
		bad(shapeCode, "provenance.records must be an integer >= 0", path .. ".records")
	end
	V.checkKeys(r, p, { sources = true, validation = true, records = true }, nil, path, where)
end

-- `only` on a step or goal (S04): positive token lists, no '!X'.
function V.checkOnly(r, only, path, where)
	local function bad(what, at) V.add(r, "S04", E, at or path, where, what) end
	if type(only) ~= "table" or (next(only) ~= nil and isList(only)) then return bad("only must be a table { races?, classes?, factions? }") end
	if next(only) == nil then return bad("only must name at least one of races, classes, factions") end
	for _, key in ipairs({ "races", "classes", "factions" }) do
		local list = only[key]
		if list ~= nil then
			local at = path .. "." .. key
			if not isList(list) or #list == 0 then
				bad("only." .. key .. " must be a non-empty list", at)
			else
				for i = 1, #list do
					local token = list[i]
					if type(token) == "string" and token:sub(1, 1) == "!" then
						bad("only." .. key .. " uses '" .. token .. "'; negations are excluded in PACK_API 1", at)
					else
						local status = V.tokenStatus(key, token)
						if status == "bad" then
							bad("only." .. key .. " entry " .. i .. " " .. show(token) .. " is not a valid token", at)
						elseif status == "unlisted" then
							V.add(r, "T03", W, at, where, "race token " .. show(token) .. " is not in the known list")
						end
					end
				end
			end
		end
	end
	V.checkKeys(r, only, { races = true, classes = true, factions = true }, nil, path, where)
end

-- "ok", "unlisted" (a race outside the ASSUMED list, T03) or "bad".
function V.tokenStatus(key, token)
	if type(token) ~= "string" then return "bad" end
	if key == "races" then
		if not token:match("^[A-Z][A-Za-z]+$") then return "bad" end
		return K.KNOWN_RACES[token] and "ok" or "unlisted"
	elseif key == "classes" then
		return token:match("^[A-Z]+$") and "ok" or "bad"
	end
	return K.FACTIONS[token] and "ok" or "bad"
end

-- A guide id of any pack: <packId>/<slug>(/<slug>)*, at most 96 characters.
function V.guideIdProblem(id)
	if type(id) ~= "string" then return "must be a string" end
	if #id > K.MAX_GUIDE_ID then return "is longer than " .. K.MAX_GUIDE_ID .. " characters" end
	local pack, rest = id:match("^([^/]+)/(.+)$")
	if not pack or #pack < K.MIN_PACK_ID or #pack > K.MAX_PACK_ID or not pack:match("^[a-z0-9][a-z0-9%-]+$") then
		return "must look like <packId>/<slug>"
	end
	for segment in (rest .. "/"):gmatch("([^/]*)/") do
		if not V.isSlug(segment) then return "has a segment that is not a lowercase kebab-case slug" end
	end
	return nil
end

----------------------------------------------------------------------------------------------------
-- goals

local function typeCode(kind, verb, key)
	if kind == "map" or kind == "coord" or kind == "radius" then return "T05" end
	if kind == "oi" then return "T08" end
	if kind == "requires" then return "G13" end
	if kind == "only" then return "S04" end
	if kind == "spots" then return "T09" end
	if verb == "achieve" and key == "criteriaId" then return "T11" end
	return "T06"
end

local function oneDecimal(value)
	local scaled = value * 10
	return abs(scaled - floor(scaled + 0.5)) <= 1e-6
end

local function checkSpots(r, spots, path, where)
	local function bad(what, at) V.add(r, "T09", E, at or path, where, what) end
	if not isList(spots) or #spots == 0 then return bad("spots must be a non-empty list of { x, y, r?, n?, alt? }") end
	for i = 1, #spots do
		local s = spots[i]
		local at = path .. "[" .. i .. "]"
		if type(s) ~= "table" then
			bad("spot " .. i .. " must be a table", at)
		else
			for _, key in ipairs({ "x", "y" }) do
				local v = s[key]
				if type(v) ~= "number" or not (v >= 0 and v <= 100) or not oneDecimal(v) then
					bad("spot " .. i .. ": " .. key .. " must be a number from 0 to 100 with at most one decimal", at .. "." .. key)
				end
			end
			if s.r ~= nil and (type(s.r) ~= "number" or not (s.r == 0 or (s.r >= 1 and s.r <= K.MAX_RADIUS))) then
				bad("spot " .. i .. ": r must be 0 or a number from 1 to " .. K.MAX_RADIUS, at .. ".r")
			end
			if s.n ~= nil and type(s.n) ~= "string" and type(s.n) ~= "number" then
				bad("spot " .. i .. ": n must be a string or a number", at .. ".n")
			end
			if s.alt ~= nil and s.alt ~= true then bad("spot " .. i .. ": alt must be true", at .. ".alt") end
			V.checkKeys(r, s, G.KNOWN_SPOT, function(k) return G.EXCLUDED_SPOT[k] end, at, where)
		end
	end
end

local function checkIdSet(r, list, key, path, where)
	if not isList(list) then return V.add(r, "T06", E, path, where, key .. " must be a list of quest ids") end
	local ok = true
	for i = 1, #list do
		if not isPosInt(list[i]) then
			V.add(r, "T06", E, path .. "[" .. i .. "]", where, key .. " entry " .. i .. " must be a positive integer")
			ok = false
		end
	end
	if ok then
		local order, at = V.orderProblem(list)
		if order then V.add(r, "G08", E, path, where, key .. " is " .. order .. " at entry " .. at .. " (sorted ascending, unique)") end
	end
end

local function checkObjs(r, objs, path, where)
	if not isList(objs) then return V.add(r, "T06", E, path, where, "objs must be a list of { text, count? }") end
	for i = 1, #objs do
		local o = objs[i]
		local at = path .. "[" .. i .. "]"
		if type(o) ~= "table" then
			V.add(r, "T06", E, at, where, "objs entry " .. i .. " must be a table { text, count? }")
		else
			local why = V.displayProblem(o.text)
			if why then V.add(r, "G04", E, at .. ".text", where, "objs entry " .. i .. " text " .. why) end
			if o.count ~= nil and not isPosInt(o.count) then V.add(r, "T06", E, at .. ".count", where, "objs entry " .. i .. " count must be an integer >= 1") end
			V.checkKeys(r, o, { text = true, count = true }, nil, at, where)
		end
	end
end

local function goalValue(r, kind, key, value, path, where)
	local at = path .. "." .. key
	if kind == "id" then
		if not isPosInt(value) then V.add(r, "T06", E, at, where, key .. " must be a positive integer") end
	elseif kind == "map" then
		if not isPosInt(value) then V.add(r, "T05", E, at, where, "map must be a positive integer") end
	elseif kind == "coord" then
		if not (value >= 0 and value <= 100) then
			V.add(r, "T05", E, at, where, key .. " must be from 0 to 100")
		elseif not oneDecimal(value) then
			V.add(r, "T05", E, at, where, key .. " has more than one decimal")
		end
	elseif kind == "radius" then
		if not (value >= 1 and value <= K.MAX_RADIUS) then V.add(r, "T05", E, at, where, "r must be from 1 to " .. K.MAX_RADIUS) end
	elseif kind == "oi" then
		if not isPosInt(value) then V.add(r, "T08", E, at, where, "oi must be an integer >= 1") end
	elseif kind == "count" or kind == "level" then
		if not isPosInt(value) then V.add(r, "T06", E, at, where, key .. " must be an integer >= 1") end
	elseif kind == "seconds" then
		if not (value >= 1 and value <= K.MAX_WAIT) then V.add(r, "T06", E, at, where, "seconds must be from 1 to " .. K.MAX_WAIT) end
	elseif kind == "number" then
		if value ~= value or abs(value) == huge then V.add(r, "T06", E, at, where, key .. " must be a finite number") end
	elseif kind == "str" then
		local why = V.displayProblem(value)
		if why then V.add(r, "G04", E, at, where, key .. " " .. why) end
	elseif kind == "slug" then
		if not V.isSlug(value) then V.add(r, "T06", E, at, where, key .. " must be a lowercase kebab-case slug") end
	elseif kind == "wp" then
		if not (value:match("^wp:%d+$") and #value <= 18) then V.add(r, "T06", E, at, where, "wp must look like wp:<digits>") end
	elseif kind == "true" then
		if value ~= true then V.add(r, "T06", E, at, where, key .. " must be true when present") end
	elseif kind == "unmapped" then
		local why = stringListProblem(value)
		if why then V.add(r, "T06", E, at, where, "unmapped " .. why) end
	elseif kind == "requires" then
		V.checkExpr(r, value, at, where)
	elseif kind == "idset" then
		checkIdSet(r, value, key, at, where)
	elseif kind == "objs" then
		checkObjs(r, value, at, where)
	elseif kind == "spots" then
		checkSpots(r, value, at, where)
	elseif kind == "only" then
		V.checkOnly(r, value, at, where)
	end
end

local function hasUnmappedMap(g)
	if type(g.unmapped) ~= "table" then return false end
	for i = 1, #g.unmapped do
		if g.unmapped[i] == "map" then return true end
	end
	return false
end

local function checkGoal(r, st, g, si, gi, stepWhere)
	local path = "steps[" .. si .. "].goals[" .. gi .. "]"
	local where = stepWhere .. ": goal " .. gi
	local function add(code, severity, key, what)
		V.add(r, code, severity, key and (path .. "." .. key) or path, where, what)
	end
	if type(g) ~= "table" then return add("T02", E, nil, "goal must be a table") end
	local verb = g.t
	if verb == nil then return add("T01", E, "t", "missing verb 't'") end
	local spec = type(verb) == "string" and G.VERBS[verb] or nil
	if not spec then return add("T01", E, "t", "unknown verb " .. show(verb)) end

	local required = {}
	for i = 1, #spec.req do required[spec.req[i]] = true end

	for i = 1, #spec.req do
		local key = spec.req[i]
		if g[key] == nil then add("T02", E, key, "missing required key '" .. key .. "' for '" .. verb .. "'") end
	end

	local keys = V.sortedKeys(g)
	for i = 1, #keys do
		local key = keys[i]
		local kind = G.KIND[key]
		local value = g[key]
		if key == "t" then
			-- checked above
		elseif spec.allowed[key] then
			local basic = G.BASIC[kind]
			if type(value) ~= basic then
				if required[key] then
					add("T02", E, key, "key '" .. key .. "' must be a " .. basic)
				else
					add(typeCode(kind, verb, key), E, key, "key '" .. key .. "' must be a " .. basic)
				end
			else
				goalValue(r, kind, key, value, path, where)
			end
		elseif kind then
			if key == "area" or key == "node" then
				add("T11", E, key, "'" .. key .. "' is not taken by '" .. verb .. "'")
			else
				add("T03", W, key, "key '" .. key .. "' is not used by '" .. verb .. "'")
			end
		elseif G.IsExcludedGoalKey(key) then
			add("T04", E, key, "excluded key " .. show(key))
		else
			add("T03", W, key, "unknown key " .. show(key))
		end
	end

	-- map, x and y come together or not at all (T05); required ones were reported above.
	if spec.allowed.map and not required.map then
		local have, missing = 0, {}
		for _, key in ipairs({ "map", "x", "y" }) do
			if g[key] ~= nil then have = have + 1 else missing[#missing + 1] = key end
		end
		if have > 0 and have < 3 then add("T05", E, nil, "map, x and y must all be given or all omitted (missing " .. table.concat(missing, ", ") .. ")") end
	end

	if spec.allowed.oi and g.oi ~= nil and g.quest == nil then add("T08", E, "oi", "oi needs a quest") end
	if G.OBJECTIVE_VERBS[verb] then
		local linked = g.quest ~= nil and g.oi ~= nil
		if verb == "collect" then
			if g.count == nil and not linked then add("T07", W, nil, "collect has no count and no quest + oi; it is a manual tick") end
		elseif not linked then
			add("T07", W, nil, "'" .. verb .. "' has no quest + oi; it is a manual tick")
		end
	end
	if g.spots ~= nil and g.map == nil then add("T09", E, "spots", "spots need the goal's map") end

	if verb == "accept" and isPosInt(g.minLevel) and g.requires ~= nil then
		local constraint = V.levelConstraint(g.requires)
		if constraint ~= g.minLevel then
			add("T10", W, "minLevel", "minLevel " .. g.minLevel .. " differs from the level constraint of requires (" .. tostring(constraint) .. ")")
		end
	elseif verb == "accept" and isPosInt(g.minLevel) then
		add("T10", W, "minLevel", "minLevel " .. g.minLevel .. " has no requires level to match")
	end

	local q = g.quest
	if isPosInt(q) then
		if verb == "accept" then
			if st.accepted[q] then
				add("T13", W, "quest", "quest " .. q .. " is accepted twice (first in step " .. st.accepted[q][1] .. ", goal " .. st.accepted[q][2] .. ")")
			else
				st.accepted[q] = { si, gi }
			end
		elseif (verb == "turnin" or verb == "complete" or G.OBJECTIVE_VERBS[verb]) and not st.accepted[q] and not st.unaccepted[q] then
			st.unaccepted[q] = true
			add("T12", W, "quest", "quest " .. q .. " has no earlier accept in this guide")
		end
		if verb == "accept" or verb == "turnin" then
			local list = st.located[q]
			if not list then
				list = { located = false, goals = {} }
				st.located[q] = list
				st.questOrder[#st.questOrder + 1] = q
			end
			if g.map ~= nil then list.located = true end
			list.goals[#list.goals + 1] = { path = path, where = where, hasMap = g.map ~= nil, unmapped = hasUnmappedMap(g) }
		end
	end
	return nil
end

----------------------------------------------------------------------------------------------------
-- steps

local function checkWhen(r, when, path, where)
	local function bad(what, at) V.add(r, "S04", E, at or path, where, what) end
	if not isList(when) or #when == 0 then return bad("when must be a non-empty list of predicates") end
	for i = 1, #when do
		local p = when[i]
		local at = path .. "[" .. i .. "]"
		if type(p) ~= "table" then
			bad("when predicate " .. i .. " must be a table", at)
		else
			local k = p.k
			if k == "level" then
				if not K.WHEN_OPS[p.op] then bad("when predicate " .. i .. ": op must be <, <=, > or >=", at .. ".op") end
				if not V.isNonNegInt(p.n) then bad("when predicate " .. i .. ": n must be an integer >= 0", at .. ".n") end
				V.checkKeys(r, p, { k = true, op = true, n = true, neg = true }, nil, at, where)
			elseif k == "onquest" or k == "complete" or k == "turnedin" then
				local q = p.q
				local ok = isList(q) and #q > 0
				if ok then
					for j = 1, #q do
						if not isPosInt(q[j]) then ok = false end
					end
				end
				if not ok then bad("when predicate " .. i .. ": q must be a non-empty list of quest ids", at .. ".q") end
				V.checkKeys(r, p, { k = true, q = true, neg = true }, nil, at, where)
			else
				bad("when predicate " .. i .. ": kind " .. show(k) .. " is excluded or unknown", at .. ".k")
			end
			if p.neg ~= nil and p.neg ~= true then bad("when predicate " .. i .. ": neg must be true when present", at .. ".neg") end
		end
	end
end

local function creditProblems(scope, credits)
	-- true when some credit can only ever resolve nil in `scope` (4.5)
	for i = 1, #credits do
		local c = credits[i]
		if type(c) == "table" then
			if scope == "character" and c.quest == nil then return true end
			if scope ~= "character" and c.criteriaId == nil and c.quest ~= nil then return true end
		end
	end
	return false
end

local function checkStep(r, st, step, si, def)
	local path = "steps[" .. si .. "]"
	local where = "step " .. si
	if type(step) == "table" and type(step.key) == "string" and step.key ~= "" then
		where = where .. " (" .. V.idText(step.key) .. ")"
	end
	local function add(code, severity, key, what)
		V.add(r, code, severity, key and (path .. "." .. key) or path, where, what)
	end
	if type(step) ~= "table" then return add("S02", E, nil, "step must be a table") end

	local key = step.key
	if key == nil then
		add("S02", E, "key", "missing step key")
	elseif not V.isSlug(key) then
		add("S02", E, "key", "key " .. show(key) .. " must be a lowercase kebab-case slug")
	elseif st.stepKeys[key] then
		add("S02", E, "key", "duplicate key " .. show(key) .. " (first used by step " .. st.stepKeys[key] .. ")")
		add("O01", E, "key", "step key " .. show(key) .. " is not unique")
	else
		st.stepKeys[key] = si
	end

	for _, name in ipairs({ "title", "note" }) do
		if step[name] ~= nil then
			local why = V.displayProblem(step[name])
			if why then add("G04", E, name, name .. " " .. why) end
		end
	end
	if step.chapterKey ~= nil and not V.isSlug(step.chapterKey) then add("G08", E, "chapterKey", "chapterKey must be a lowercase kebab-case slug") end
	if step.only ~= nil then V.checkOnly(r, step.only, path .. ".only", where) end
	if step.when ~= nil then checkWhen(r, step.when, path .. ".when", where) end

	local goals = step.goals
	local allOptional, goalCount = true, 0
	local stepQuests, goalKeys, hasAchieve = {}, {}, false
	if not isList(goals) or #goals == 0 then
		add("S03", E, "goals", "goals must be a non-empty list")
	else
		goalCount = #goals
		if goalCount > K.MAX_GOALS then add("S03", W, "goals", goalCount .. " goals; more than " .. K.MAX_GOALS .. " is unusual (soft limit)") end
		for gi = 1, goalCount do
			local g = goals[gi]
			checkGoal(r, st, g, si, gi, where)
			if type(g) == "table" then
				if g.optional ~= true then allOptional = false end
				if g.t == "achieve" then hasAchieve = true end
				if (g.t == "accept" or g.t == "turnin" or g.t == "complete") and isPosInt(g.quest) then stepQuests[g.quest] = true end
				if type(g.key) == "string" and V.isSlug(g.key) then
					if goalKeys[g.key] then
						V.add(r, "O01", E, path .. ".goals[" .. gi .. "].key", where .. ": goal " .. gi, "goal key " .. show(g.key) .. " is not unique in the step")
					else
						goalKeys[g.key] = gi
					end
				end
			else
				allOptional = false
			end
		end
	end

	local connector = step.connector
	if connector ~= nil and connector ~= true then add("S05", E, "connector", "connector must be true when present") end
	if connector == true and step.credits ~= nil then add("S05", E, "credits", "a connector step must not carry credits") end

	local credits = step.credits
	local validCredits = false
	if credits ~= nil then
		if not isList(credits) or #credits == 0 then
			add("S07", E, "credits", "credits must be a non-empty list")
		else
			validCredits = true
			st.anyCredits = true
			for ci = 1, #credits do
				local c = credits[ci]
				local at = "credits[" .. ci .. "]"
				if type(c) ~= "table" then
					add("S07", E, at, "credits entry " .. ci .. " must be a table")
					validCredits = false
				else
					if not isPosInt(c.achievementId) then add("S07", E, at .. ".achievementId", "credits entry " .. ci .. ": achievementId must be a positive integer") end
					if c.criteriaId ~= nil and not isPosInt(c.criteriaId) then add("S07", E, at .. ".criteriaId", "credits entry " .. ci .. ": criteriaId must be a positive integer") end
					if c.quest ~= nil and not isPosInt(c.quest) then add("S07", E, at .. ".quest", "credits entry " .. ci .. ": quest must be a positive integer") end
					if c.criteriaId == nil and c.quest == nil and not hasAchieve then
						add("S07", E, at, "credits entry " .. ci .. " needs criteriaId or quest (an { achievementId } ref is valid only in an achieve goal)")
					end
					if isPosInt(c.quest) and not stepQuests[c.quest] then
						add("S07", E, at .. ".quest", "credits entry " .. ci .. ": quest " .. c.quest .. " has no accept, turnin or complete goal in this step")
					end
					V.checkKeys(r, c, { achievementId = true, criteriaId = true, quest = true }, nil, path .. "." .. at, where)
				end
			end
			if goalCount > 0 and allOptional then add("S08", E, "credits", "a step with credits needs at least one goal that is not optional") end
		end
	end

	local skipFlag = step.creditSkip
	if skipFlag ~= nil then
		if skipFlag ~= true then
			add("S09", E, "creditSkip", "creditSkip must be true when present")
		elseif connector == true then
			add("S09", E, "creditSkip", "a connector step must not set creditSkip")
		elseif credits == nil then
			add("S09", E, "creditSkip", "creditSkip needs credits")
		elseif validCredits then
			st.creditSkipSteps[#st.creditSkipSteps + 1] = { si = si, where = where, path = path, credits = credits }
		end
	end

	local group = step.optionalGroup
	if group ~= nil then
		if not V.isSlug(group) then
			add("S06", E, "optionalGroup", "optionalGroup must be a slug")
		elseif not st.declaredGroups[group] then
			add("S06", E, "optionalGroup", "optionalGroup " .. show(group) .. " is not declared in the guide's optionalGroups")
		end
	end

	V.checkKeys(r, step, G.KNOWN_STEP, function(k) return G.EXCLUDED_STEP[k] end, path, where)
end

----------------------------------------------------------------------------------------------------
-- the guide

local function modeList(def)
	if type(def.mode) == "string" and K.MODES[def.mode] then return { def.mode } end
	if isList(def.modes) then return def.modes end
	return {}
end

-- The key that defines an entry or exit kind (4.9); the other keys shown there are optional context.
local ENTRY_KEY = { level = "level", quest = "quest", zone = "map" }

local function checkEntryExit(r, kind, value, def, where)
	local function bad(what, at, code) V.add(r, code or "G16", E, at or kind, where, what) end
	if type(value) ~= "table" then return bad(kind .. " must be a table { kind = ... }") end
	local allowed = kind == "exit" and K.EXIT_KINDS or K.ENTRY_KINDS
	local k = value.kind
	if type(k) ~= "string" or not (allowed[k] or (kind == "exit" and K.ENTRY_KINDS[k])) then
		bad(kind .. ".kind " .. show(k) .. " is not valid", kind .. ".kind")
	end
	if value.level ~= nil and not isPosInt(value.level) then bad(kind .. ".level must be an integer >= 1", kind .. ".level") end
	if value.quest ~= nil and not isPosInt(value.quest) then bad(kind .. ".quest must be a positive integer", kind .. ".quest") end
	if value.map ~= nil and not isPosInt(value.map) then bad(kind .. ".map must be a positive integer", kind .. ".map") end
	for _, axis in ipairs({ "x", "y" }) do
		local v = value[axis]
		if v ~= nil and (type(v) ~= "number" or not (v >= 0 and v <= 100)) then bad(kind .. "." .. axis .. " must be a number from 0 to 100", kind .. "." .. axis) end
	end
	if value.expansion ~= nil and not V.isSlug(value.expansion) then bad(kind .. ".expansion must be a slug", kind .. ".expansion") end
	local needed = ENTRY_KEY[k]
	if needed and value[needed] == nil then bad(kind .. " of kind '" .. k .. "' needs '" .. needed .. "'", kind .. "." .. needed) end
	if value.note ~= nil then
		local why = V.displayProblem(value.note)
		if why then V.add(r, "G04", E, kind .. ".note", where, kind .. ".note " .. why) end
	end
	if k == "guide" then
		local problem = V.guideIdProblem(value.guide)
		if problem then
			bad(kind .. ".guide " .. problem, kind .. ".guide")
		elseif value.guide == def.id then
			bad(kind .. ".guide refers to the guide itself", kind .. ".guide", "G15")
		end
	elseif value.guide ~= nil then
		V.add(r, "T03", W, kind .. ".guide", where, kind .. ".guide is ignored unless kind is 'guide'")
	end
	V.checkKeys(r, value, { kind = true, level = true, quest = true, map = true, x = true, y = true, expansion = true, guide = true, note = true }, nil, kind, where)
end

local function checkBuild(r, build, pack, where)
	local function bad(what, at) V.add(r, "G16", E, at or "build", where, what) end
	if type(build) ~= "table" then return bad("build must be a table { gameBuild, generator, dataSchema }") end
	if not V.isBuild(build.gameBuild) then
		bad("build.gameBuild is required, a build like 12.1.7.71586", "build.gameBuild")
	elseif pack and V.isBuild(pack.gameBuild) and build.gameBuild ~= pack.gameBuild then
		V.add(r, "G17", W, "build.gameBuild", where, "build.gameBuild " .. build.gameBuild .. " differs from the pack's gameBuild " .. pack.gameBuild)
	end
	if build.dataSchema ~= nil and not isPosInt(build.dataSchema) then bad("build.dataSchema must be a positive integer", "build.dataSchema") end
	if build.generator ~= nil then
		local g = build.generator
		if type(g) ~= "table" or (g.name ~= nil and type(g.name) ~= "string") or (g.version ~= nil and type(g.version) ~= "string") then
			bad("build.generator must be a table { name, version } of strings", "build.generator")
		else
			V.checkKeys(r, g, { name = true, version = true }, nil, "build.generator", where)
		end
	end
	V.checkKeys(r, build, { gameBuild = true, generator = true, dataSchema = true }, nil, "build", where)
end

local function checkIdList(r, list, key, where)
	if not isList(list) then return V.add(r, "G08", E, key, where, key .. " must be a list of positive integers") end
	local ok = true
	for i = 1, #list do
		if not isPosInt(list[i]) then
			V.add(r, "G08", E, key .. "[" .. i .. "]", where, key .. " entry " .. i .. " must be a positive integer")
			ok = false
		end
	end
	if ok then
		local order, at = V.orderProblem(list)
		if order then V.add(r, "G08", E, key, where, key .. " is " .. order .. " at entry " .. at .. " (sorted ascending, unique)") end
	end
end

local function checkTokenList(r, list, key, where)
	if not isList(list) or #list == 0 then return V.add(r, "G06", E, key, where, key .. " must be a non-empty list of tokens") end
	local ok = true
	for i = 1, #list do
		local status = V.tokenStatus(key, list[i])
		if status == "bad" then
			V.add(r, "G06", E, key .. "[" .. i .. "]", where, key .. " entry " .. i .. " " .. show(list[i]) .. " is not a valid token")
			ok = false
		elseif status == "unlisted" then
			V.add(r, "T03", W, key .. "[" .. i .. "]", where, "race token " .. show(list[i]) .. " is not in the known list")
		end
	end
	if ok then
		local order, at = V.orderProblem(list)
		if order then V.add(r, "G08", E, key, where, key .. " is " .. order .. " at entry " .. at .. " (sorted ascending, unique)") end
	end
end

function V.validateGuide(def, ctx)
	local pack = ctx and type(ctx.pack) == "table" and ctx.pack or nil
	local r = V.report("guide", V.idText(type(def) == "table" and def.id or nil))
	if type(def) ~= "table" then
		V.add(r, "G01", E, "", "guide", "def must be a table")
		return r.list
	end
	local function add(code, severity, path, what) V.add(r, code, severity, path, path == "" and "guide" or path, what) end

	-- G01 ids
	local packId = def.pack
	if type(packId) ~= "string" then
		add("G01", E, "pack", "pack must be the pack id string")
	elseif pack and type(pack.id) == "string" and packId ~= pack.id then
		add("G01", E, "pack", "pack " .. show(packId) .. " is not the registering pack " .. show(pack.id))
	end
	local problem = V.guideIdProblem(def.id)
	if problem then
		add("G01", E, "id", "id " .. show(def.id) .. " " .. problem)
	elseif type(packId) == "string" and def.id:sub(1, #packId + 1) ~= packId .. "/" then
		add("G01", E, "id", "id " .. show(def.id) .. " does not start with its pack " .. show(packId .. "/"))
	elseif type(packId) == "string" then
		local connectorPrefix = packId .. "/" .. K.CONNECTOR_SEGMENT .. "/"
		local isConnectorId = def.id:sub(1, #connectorPrefix) == connectorPrefix
		if ctx and ctx.connector == true and not isConnectorId then
			add("G01", E, "id", "a connector guide id must look like " .. V.idText(packId) .. "/connector/<slug>")
		elseif ctx and ctx.connector == false and isConnectorId then
			add("G01", E, "id", "ids under " .. V.idText(packId) .. "/connector/ are for connector guides")
		end
	end

	-- G04 strings
	if def.title == nil then
		add("G04", E, "title", "title is required")
	else
		local why = V.displayProblem(def.title, K.MAX_GUIDE_TITLE)
		if why then add("G04", E, "title", "title " .. why) end
	end
	for _, name in ipairs({ "zoneName", "pitch" }) do
		if def[name] ~= nil then
			local why = V.displayProblem(def[name])
			if why then add("G04", E, name, name .. " " .. why) end
		end
	end

	-- G05 modes
	if (def.mode ~= nil) == (def.modes ~= nil) then
		add("G05", E, "modes", "exactly one of 'mode' and 'modes' is required")
	elseif def.mode ~= nil then
		if type(def.mode) ~= "string" or not K.MODES[def.mode] then add("G05", E, "mode", "mode " .. show(def.mode) .. " must be 'leveling' or 'loremaster'") end
	else
		local modes = def.modes
		if not isList(modes) or #modes < 1 or #modes > 2 then
			add("G05", E, "modes", "modes must be a list of 1 or 2 modes")
		else
			local ok = true
			for i = 1, #modes do
				if type(modes[i]) ~= "string" or not K.MODES[modes[i]] then
					add("G05", E, "modes[" .. i .. "]", "mode " .. show(modes[i]) .. " must be 'leveling' or 'loremaster'")
					ok = false
				end
			end
			if ok then
				local order, at = V.orderProblem(modes)
				if order == "duplicate" then
					add("G05", E, "modes", "modes has a duplicate at entry " .. at)
				elseif order then
					add("G08", E, "modes", "modes is not sorted at entry " .. at .. " (sorted ascending, unique)")
				end
			end
		end
	end

	-- G06 faction, races, classes
	if def.faction ~= nil and not K.FACTIONS[def.faction] then add("G06", E, "faction", "faction must be 'Alliance' or 'Horde' (absent means either)") end
	if def.races ~= nil then checkTokenList(r, def.races, "races", "races") end
	if def.classes ~= nil then checkTokenList(r, def.classes, "classes", "classes") end

	-- G07 levels
	for _, name in ipairs({ "minLevel", "maxLevel" }) do
		if def[name] ~= nil and not isPosInt(def[name]) then add("G07", E, name, name .. " must be an integer >= 1") end
	end
	if isPosInt(def.minLevel) and isPosInt(def.maxLevel) and def.maxLevel < def.minLevel then add("G07", E, "maxLevel", "maxLevel is below minLevel") end

	-- G08 metadata
	if def.zoneId ~= nil and not isPosInt(def.zoneId) then add("G08", E, "zoneId", "zoneId must be a positive integer") end
	if def.expansion ~= nil and not V.isSlug(def.expansion) then add("G08", E, "expansion", "expansion must be a lowercase kebab-case slug") end
	if def.chapterKey ~= nil and not V.isSlug(def.chapterKey) then add("G08", E, "chapterKey", "chapterKey must be a lowercase kebab-case slug") end
	if def.achievementIds ~= nil then checkIdList(r, def.achievementIds, "achievementIds", "achievementIds") end
	if def.criteriaIds ~= nil then checkIdList(r, def.criteriaIds, "criteriaIds", "criteriaIds") end

	-- G09 coverage and reviews
	local coverage = def.coverage
	if not K.COVERAGE[coverage] then
		add("G09", E, "coverage", "coverage " .. show(coverage) .. " must be 'draft', 'validated' or 'playtested' ('unmapped' is never a guide state)")
	end
	if def.reviews ~= nil then V.checkReviews(r, def.reviews, "reviews", "reviews", "G09") end
	if (coverage == "validated" or coverage == "playtested") and not (isList(def.reviews) and #def.reviews > 0) then
		add("G09", E, "reviews", "coverage '" .. coverage .. "' needs a non-empty reviews list")
	end

	-- G10, G11
	V.checkProvenance(r, def.provenance, "provenance", "provenance", "G10", "G08", false)
	if def.unmapped ~= nil then V.checkUnmappedList(r, def.unmapped, "unmapped", "unmapped") end

	-- G13 eligibility
	if def.eligibility ~= nil then V.checkEligibility(r, def.eligibility, "eligibility", "eligibility") end

	-- G14 optionalGroups
	local declared = {}
	if def.optionalGroups ~= nil then
		local groups = def.optionalGroups
		if not isList(groups) then
			add("G14", E, "optionalGroups", "optionalGroups must be a list of { id, title?, reason? }")
		else
			for i = 1, #groups do
				local gr = groups[i]
				local at = "optionalGroups[" .. i .. "]"
				if type(gr) ~= "table" or not V.isSlug(gr.id) then
					add("G14", E, at, "optionalGroups entry " .. i .. " needs an id that is a lowercase kebab-case slug")
				else
					if declared[gr.id] then
						add("G14", E, at .. ".id", "optionalGroups id " .. show(gr.id) .. " is declared twice")
						add("O01", E, at .. ".id", "optionalGroups id " .. show(gr.id) .. " is not unique")
					end
					declared[gr.id] = true
					for _, name in ipairs({ "title", "reason" }) do
						if gr[name] ~= nil then
							local why = V.displayProblem(gr[name])
							if why then add("G04", E, at .. "." .. name, "optionalGroups entry " .. i .. " " .. name .. " " .. why) end
						end
					end
					V.checkKeys(r, gr, { id = true, title = true, reason = true }, nil, at, "optionalGroups")
				end
			end
		end
	end

	-- G16 entry, exit, build; G15 self reference
	if def.entry ~= nil then checkEntryExit(r, "entry", def.entry, def, "entry") end
	if def.exit ~= nil then checkEntryExit(r, "exit", def.exit, def, "exit") end
	if def.build ~= nil then checkBuild(r, def.build, pack, "build") end

	-- steps
	local st = {
		accepted = {}, unaccepted = {}, located = {}, questOrder = {}, stepKeys = {},
		declaredGroups = declared, creditSkipSteps = {}, anyCredits = false,
	}
	local steps = def.steps
	if not isList(steps) or #steps == 0 then
		add("S01", E, "steps", "steps must be a non-empty list")
	else
		if #steps > K.MAX_STEPS then add("S01", W, "steps", #steps .. " steps; more than " .. K.MAX_STEPS .. " is unusual (soft limit)") end
		for si = 1, #steps do checkStep(r, st, steps[si], si, def) end
	end

	-- T14: located quests need a stated reason for every missing location
	for i = 1, #st.questOrder do
		local q = st.questOrder[i]
		local info = st.located[q]
		if info.located then
			for j = 1, #info.goals do
				local goal = info.goals[j]
				if not goal.hasMap and not goal.unmapped then
					V.add(r, "T14", W, goal.path, goal.where, "quest " .. q .. " has located goals but this goal has no map and no unmapped = { \"map\" }")
				end
			end
		end
	end

	-- G12 skip and credit
	local modes = modeList(def)
	local levelingOnly = #modes == 1 and modes[1] == "leveling"
	if def.skip ~= nil and not K.SKIP[def.skip] then add("G12", E, "skip", "skip must be 'done' or 'credit'") end
	if def.credit ~= nil and not K.CREDIT[def.credit] then add("G12", E, "credit", "credit must be 'character' or 'account'") end
	if def.skip == "credit" and not st.anyCredits then add("G12", E, "skip", "skip = 'credit' needs at least one step with credits") end
	if levelingOnly and def.skip == "credit" then add("G12", E, "skip", "skip = 'credit' is not allowed in a leveling-only guide") end
	if levelingOnly and def.credit == "account" then add("G12", E, "credit", "credit = 'account' is not allowed in a leveling-only guide") end

	-- S10: creditSkip steps whose credits can only resolve nil (only meaningful outside leveling-only guides)
	if not levelingOnly and def.skip ~= "done" then
		local scope = K.CREDIT[def.credit] and def.credit or "account"
		for i = 1, #st.creditSkipSteps do
			local info = st.creditSkipSteps[i]
			if creditProblems(scope, info.credits) then
				V.add(r, "S10", W, info.path .. ".creditSkip", info.where, "creditSkip can never fire: at least one credit can only resolve nil in the '" .. scope .. "' credit scope")
			end
		end
	end

	V.checkKeys(r, def, G.KNOWN_GUIDE, function(k) return G.EXCLUDED_GUIDE[k] end, "", "guide")
	return r.list
end
