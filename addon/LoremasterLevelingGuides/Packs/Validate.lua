-- Loremaster Leveling Guides packs: pure validation, part 1 (PACK_CONTRACT 9, 2.2).
-- Shared helpers for the three validators plus the pack meta validator and the
-- public `Packs.Validate` dispatcher. Nothing here reads a registry or writes
-- anything: the same input gives the same messages, in the same order.
--
--   Packs.Validate(kind, tbl [, ctx]) -> { { code, severity, path, message } } | nil, err
--       kind "pack" | "guide" | "catalog". ctx (optional, never required):
--       ctx.pack = the pack meta (guide id prefix, G17, catalog ids),
--       ctx.clientBuild = a build string to compare with, or false for "unknown"
--       (default: the client's GetBuildInfo, guarded).
--   message style: <scope> <id>: <where>: <what> (<code>)
--   severity "E" refuses the object, "W" is recorded and the object is kept.
--
-- The guide and catalog validators are in ValidateGuide.lua and ValidateCatalog.lua;
-- they are looked up when called, so this file does not depend on their order.

local ns = _G.LoremasterLevelingGuides
local Packs = ns.Packs
local K = Packs._K
local Api = ns.Api

local V = {}
Packs._V = V

local floor = math.floor
local byte, sub = string.byte, string.sub
local tsort = table.sort

local E, W = K.ERROR, K.WARNING
V.E, V.W = E, W

-- Plain ordinal (byte-wise) comparison, independent of the locale (PACK_CONTRACT 6.2.2 R-5).
function V.ordinal(a, b)
	if a == b then return 0 end
	local la, lb = #a, #b
	local n = la < lb and la or lb
	for i = 1, n do
		local x, y = byte(a, i), byte(b, i)
		if x ~= y then return x < y and -1 or 1 end
	end
	if la == lb then return 0 end
	return la < lb and -1 or 1
end

local ordinal = V.ordinal

-- The string keys of a table in ordinal order, and how many keys are not strings.
function V.sortedKeys(t)
	local keys, other = {}, 0
	for k in pairs(t) do
		if type(k) == "string" then keys[#keys + 1] = k else other = other + 1 end
	end
	tsort(keys, function(a, b) return ordinal(a, b) < 0 end)
	return keys, other
end

function V.isList(t)
	if type(t) ~= "table" then return false end
	local n = 0
	for k in pairs(t) do
		if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
		n = n + 1
	end
	return n == #t
end

function V.isInt(n)
	return type(n) == "number" and n == floor(n) and n > -9007199254740992 and n < 9007199254740992
end

function V.isPosInt(n)
	return V.isInt(n) and n >= 1
end

function V.isNonNegInt(n)
	return V.isInt(n) and n >= 0
end

function V.isSlug(s)
	return type(s) == "string" and s ~= "" and s:match("^[a-z0-9%-]+$") ~= nil
		and sub(s, 1, 1) ~= "-" and sub(s, -1) ~= "-" and not s:find("--", 1, true)
end

local function charCount(s)
	return select(2, s:gsub("[^\128-\191]", ""))
end
V.charCount = charCount

-- nil when `s` is a valid displayed string, else the reason (G04).
function V.displayProblem(s, limit)
	limit = limit or K.MAX_STRING
	if type(s) ~= "string" then return "must be a string" end
	if s == "" then return "must not be empty" end
	if charCount(s) > limit then return "is longer than " .. limit .. " characters" end
	if s:find("|", 1, true) then return "contains '|'" end
	if s:find("%c") then return "contains a control character" end
	return nil
end

function V.show(v)
	local t = type(v)
	if t == "string" then
		local s = v:gsub("[%c|]", "?")
		if #s > 40 then s = sub(s, 1, 37) .. "..." end
		return "'" .. s .. "'"
	elseif t == "number" or t == "boolean" or t == "nil" then
		return tostring(v)
	end
	return "<" .. t .. ">"
end

-- A guide, pack or catalog id as it appears in a message.
function V.idText(v)
	if type(v) ~= "string" or v == "" then return "?" end
	local s = v:gsub("[%c|]", "?")
	if #s > 120 then s = sub(s, 1, 117) .. "..." end
	return s
end

function V.report(scope, id)
	return { scope = scope, id = id, list = {}, errors = 0 }
end

-- Safety net for every message: control characters and '|' become '?' (the one literal '|' is the phrase
-- G04 quotes), and an overlong part is cut. Untrusted values should already go through V.show / V.idText.
local function clean(text, limit)
	text = tostring(text):gsub("%c", "?")
	text = text:gsub("contains '|'", "contains '\1'"):gsub("|", "?"):gsub("\1", "|")
	if #text > limit then text = sub(text, 1, limit - 3) .. "..." end
	return text
end

function V.add(r, code, severity, path, where, what)
	r.list[#r.list + 1] = {
		code = code,
		severity = severity,
		path = path ~= nil and clean(path, 160) or nil,
		message = r.scope .. " " .. r.id .. ": " .. clean(where, 160) .. ": " .. clean(what, 400) .. " (" .. code .. ")",
	}
	if severity == E then r.errors = r.errors + 1 end
end

-- Report an unknown (T03) or excluded (T04) key for every string key of `t` that is not known.
function V.checkKeys(r, t, known, excluded, path, where, unknownWhat)
	local keys, other = V.sortedKeys(t)
	for i = 1, #keys do
		local key = keys[i]
		if not known[key] then
			local at = path == "" and key or (path .. "." .. key)
			if excluded and excluded(key) then
				V.add(r, "T04", E, at, where, "excluded key " .. V.show(key))
			else
				V.add(r, "T03", W, at, where, (unknownWhat or "unknown key") .. " " .. V.show(key))
			end
		end
	end
	if other > 0 then
		V.add(r, "T03", W, path, where, other .. " non-string key(s) ignored")
	end
end

-- The client build string, or nil when it cannot be established (UNVERIFIED, Q15).
function V.clientBuild(ctx)
	if ctx and ctx.clientBuild ~= nil then
		if type(ctx.clientBuild) == "string" and ctx.clientBuild ~= "" then return ctx.clientBuild end
		return nil
	end
	local ok, version, build = Api.Call("GetBuildInfo")
	if not ok then return nil end
	if Api.IsSecret(version) or Api.IsSecret(build) then return nil end
	if (type(version) ~= "string" and type(version) ~= "number") or (type(build) ~= "string" and type(build) ~= "number") then return nil end
	version, build = tostring(version), tostring(build)
	if version == "" or build == "" then return nil end
	return version .. "." .. build
end

local function isSemver(s)
	if type(s) ~= "string" or #s > K.MAX_VERSION then return false end
	local rest = s:match("^%d+%.%d+%.%d+(.*)$")
	if rest == nil then return false end
	if rest:sub(1, 1) == "-" then
		local pre
		pre, rest = rest:match("^%-([%w%.%-]+)(.*)$")
		if not pre then return false end
	end
	if rest:sub(1, 1) == "+" then
		local build
		build, rest = rest:match("^%+([%w%.%-]+)(.*)$")
		if not build then return false end
	end
	return rest == ""
end
V.isSemver = isSemver

local function isBuild(s)
	return type(s) == "string" and s:match("^%d+%.%d+%.%d+%.%d+$") ~= nil
end
V.isBuild = isBuild

local function packIdProblem(id)
	if type(id) ~= "string" then return "must be a string" end
	if #id < K.MIN_PACK_ID or #id > K.MAX_PACK_ID or not id:match("^[a-z0-9][a-z0-9%-]+$") then
		return "does not match ^[a-z0-9][a-z0-9-]{1,31}$"
	end
	if K.RESERVED_IDS[id] then return "is reserved" end
	return nil
end
V.packIdProblem = packIdProblem

local META_STRING_KEYS = { "status", "author", "website", "source", "notes", "license" }

-- pack meta: P01 to P04, P06 to P08 (P05 needs the registry and lives in Packs.lua).
function V.validatePack(meta, ctx)
	local r = V.report("pack", V.idText(type(meta) == "table" and meta.id or nil))
	local function add(code, severity, field, what) V.add(r, code, severity, field, field, what) end
	if type(meta) ~= "table" then
		V.add(r, "P01", E, "", "meta", "must be a table")
		return r.list
	end

	local problem = packIdProblem(meta.id)
	if problem then add("P01", E, "id", "id " .. V.show(meta.id) .. " " .. problem) end

	local addon = meta.addon
	if type(addon) ~= "string" then
		add("P02", E, "addon", "required, a string (the addon folder name)")
	elseif #addon < 1 or #addon > K.MAX_ADDON or not addon:match("^[A-Za-z0-9_%-]+$") then
		add("P06", E, "addon", "addon " .. V.show(addon) .. " does not match ^[A-Za-z0-9_-]{1,64}$")
	elseif addon == "LoremasterLevelingGuides" or addon == ns.NAME then
		add("P06", E, "addon", "addon must not be the runtime's own folder")
	end

	local api = meta.packApi
	if not V.isInt(api) then
		add("P02", E, "packApi", "required, an integer")
	elseif api ~= K.PACK_API then
		if api > K.PACK_API then
			add("P03", E, "packApi", "built for pack API " .. api .. "; this runtime provides " .. K.PACK_API .. ". Update the runtime.")
		else
			add("P03", E, "packApi", "built for pack API " .. api .. "; this runtime provides " .. K.PACK_API .. ". Update the pack.")
		end
	end

	local schema = meta.dataSchema
	if not V.isInt(schema) then
		add("P02", E, "dataSchema", "required, an integer")
	elseif schema < K.DATA_MIN or schema > K.DATA_MAX then
		local range = K.DATA_MIN .. ".." .. K.DATA_MAX
		if schema > K.DATA_MAX then
			add("P04", E, "dataSchema", "data schema " .. schema .. " is outside the range " .. range .. " this runtime accepts. Update the runtime.")
		else
			add("P04", E, "dataSchema", "data schema " .. schema .. " is outside the range " .. range .. " this runtime accepts. Update the pack.")
		end
	end

	if not isSemver(meta.version) then add("P02", E, "version", "required, a semver string") end

	local title = meta.title
	if type(title) ~= "string" then
		add("P02", E, "title", "required, a string of 1 to " .. K.MAX_TITLE_PACK .. " characters")
	else
		local why = V.displayProblem(title, K.MAX_TITLE_PACK)
		if why then add("P02", E, "title", "title " .. why) end
	end

	local gameBuild = meta.gameBuild
	if not isBuild(gameBuild) then add("P02", E, "gameBuild", "required, a build like 12.1.7.71586") end

	for i = 1, #META_STRING_KEYS do
		local key = META_STRING_KEYS[i]
		local value = meta[key]
		if value ~= nil then
			if type(value) ~= "string" then
				add("P02", E, key, key .. " must be a string")
			else
				local why = V.displayProblem(value, K.META_LIMITS[key])
				if why then add("P02", E, key, key .. " " .. why) end
			end
		end
	end
	if meta.interface ~= nil and not V.isPosInt(meta.interface) then add("P02", E, "interface", "must be a positive integer") end
	if meta.gameBuildStatus ~= nil and not K.GAME_BUILD_STATUS[meta.gameBuildStatus] then
		add("P02", E, "gameBuildStatus", "must be 'confirmed' or 'unconfirmed'")
	end
	if meta.locale ~= nil and meta.locale ~= "enUS" then add("P02", E, "locale", "must be 'enUS'") end

	if meta.coverage ~= nil then
		if type(meta.coverage) ~= "table" then
			add("P02", E, "coverage", "must be a table of counts")
		else
			for _, key in ipairs({ "guides", "draft", "validated", "playtested", "unmapped" }) do
				local value = meta.coverage[key]
				if value ~= nil and not V.isNonNegInt(value) then
					V.add(r, "P02", E, "coverage." .. key, "coverage", key .. " must be an integer >= 0")
				end
			end
			V.checkKeys(r, meta.coverage, { guides = true, draft = true, validated = true, playtested = true, unmapped = true }, nil, "coverage", "coverage", "unknown key")
		end
	end
	if meta.generator ~= nil then
		if type(meta.generator) ~= "table" then
			add("P02", E, "generator", "must be a table { name, version }")
		else
			for _, key in ipairs({ "name", "version" }) do
				if meta.generator[key] ~= nil and type(meta.generator[key]) ~= "string" then
					V.add(r, "P02", E, "generator." .. key, "generator", key .. " must be a string")
				end
			end
			V.checkKeys(r, meta.generator, { name = true, version = true }, nil, "generator", "generator", "unknown key")
		end
	end

	local keys, other = V.sortedKeys(meta)
	for i = 1, #keys do
		if not Packs._Grammar.KNOWN_PACK[keys[i]] then add("P08", W, keys[i], "unknown meta key " .. V.show(keys[i])) end
	end
	if other > 0 then add("P08", W, "", other .. " non-string meta key(s) ignored") end

	if isBuild(gameBuild) then
		local client = V.clientBuild(ctx)
		if client and client ~= gameBuild then
			add("P07", W, "gameBuild", "pack data (version " .. V.show(meta.version) .. ") was generated for build " .. gameBuild
				.. "; this client is build " .. client .. "; guides may not match this client")
		end
	end
	return r.list
end

function Packs.Validate(kind, tbl, ctx)
	local fn
	if kind == "pack" then fn = V.validatePack
	elseif kind == "guide" then fn = V.validateGuide
	elseif kind == "catalog" then fn = V.validateCatalog end
	if not fn then return nil, "unknown kind " .. V.show(kind) .. " (expected 'pack', 'guide' or 'catalog')" end
	local ok, list = pcall(fn, tbl, type(ctx) == "table" and ctx or nil)
	if not ok then return nil, "internal error in validation: " .. tostring(list) end
	return list
end
