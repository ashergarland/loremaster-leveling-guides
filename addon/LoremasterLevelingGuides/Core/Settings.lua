-- Loremaster Leveling Guides: settings, defaults and migrations over the account DB.
-- Settings live in ns.DB.settings, a tree addressed by a dotted path
-- ("nav.arrowScale"); the account DB's progress section is addressed the same
-- way. Nothing here reads a game value, and no key is a character name or GUID.
--
--   Settings.Get(section, path, default)         stored value, else the registered
--                                                default, else `default`
--   Settings.Set(section, path, value) -> ok, reason
--       sends ns.MSG.SETTING_CHANGED(path, value, section) when the value changed;
--       nil clears. Refused before the DB is ready, for a DB written by a newer
--       runtime, for a GUID-shaped path segment, for a value SavedVariables cannot
--       hold (function, restricted value) and across a value that is not a group.
--   Settings.RegisterDefaults(section, tbl)      section is "settings" or "progress"
--       (tbl is that whole section), or any other name: a group of settings
--       (RegisterDefaults("nav", { arrowScale = 1 }) is nav.arrowScale). Missing
--       keys only: a stored value is never overwritten, and the first
--       registration of a key wins. Filled into the DB once it is ready, and the
--       registry stays the fallback of Get (a DB from a newer runtime is read
--       but never written).
--   Settings.RegisterMigration(name, fn, opts?) -> true | false, reason
--       fn(data, ran, holder) runs ONCE per DB, recorded in holder.migrations
--       before it runs (a failing migration is not retried). Account scope
--       (default): data = ns.DB.settings, holder = ns.DB. opts.scope =
--       "character": data = the character's progress table, holder =
--       LoremasterLevelingGuidesCharDB. `ran` is a table of the names recorded before this
--       pass. All run at Settings.Apply in registration order, before defaults
--       are filled; one registered later runs at once.
--   Settings.Apply()                             Bootstrap calls it after SavedVars.Init
--   Settings.Default(section, path)              a copy of the registered default
--   Settings.ready                               true after Apply
--   ns.Get / ns.Set                              Core/Services.lua: both call shapes
--   /llg get [key], /llg set <key> <value>       slash access (settings section only)

local _, ns = ...
local Events, SavedVars = ns.Events, ns.SavedVars
local SLASH = ns.Constants.SLASH

local Settings = ns.NewModule("Settings")
ns.Settings = Settings
Settings.ready = false

local SECTIONS = SavedVars.SECTIONS
local MAX_DEPTH = 12
local LIST_LIMIT = 40

local defaults = { settings = {}, progress = {} }
local migrationOrder, migrationByName = {}, {}

local function split(path)
	if type(path) ~= "string" or path == "" then return nil end
	local segments = {}
	for segment in path:gmatch("[^%.]+") do segments[#segments + 1] = segment end
	if #segments == 0 or table.concat(segments, ".") ~= path then return nil end
	return segments
end

local function copy(value, depth)
	if type(value) ~= "table" then return value end
	if depth > MAX_DEPTH then return nil end
	local result = {}
	for k, v in pairs(value) do result[k] = copy(v, depth + 1) end
	return result
end

-- Copies the keys of `source` that `target` lacks; a group meeting a group merges.
local function fillMissing(target, source, depth)
	if depth > MAX_DEPTH then return end
	for key, value in pairs(source) do
		local existing = target[key]
		if existing == nil then
			target[key] = copy(value, depth + 1)
		elseif type(existing) == "table" and type(value) == "table" then
			fillMissing(existing, value, depth + 1)
		end
	end
end

local function walk(root, segments)
	for i = 1, #segments do
		if type(root) ~= "table" then return nil end
		root = root[segments[i]]
	end
	return root
end

local function writable()
	local status = SavedVars.status
	return ns.DB ~= nil and not (status and status.newer)
end

function Settings.Default(section, path)
	if not SECTIONS[section] then return nil end
	local segments = split(path)
	if not segments then return nil end
	return copy(walk(defaults[section], segments), 0)
end

function Settings.Get(section, path, default)
	if not SECTIONS[section] then return default end
	local segments = split(path)
	if not segments then return default end
	local db = ns.DB
	if db and type(db[section]) == "table" then
		local value = walk(db[section], segments)
		if value ~= nil then return value end
	end
	local value = walk(defaults[section], segments)
	if value ~= nil then return value end
	return default
end

function Settings.Set(section, path, value)
	if not SECTIONS[section] then return false, "unknown section" end
	local db = ns.DB
	if not db then return false, "not initialised" end
	if not writable() then return false, "database is from a newer runtime" end
	local segments = split(path)
	if not segments then return false, "invalid key" end
	for i = 1, #segments do
		if SavedVars.IsForbiddenKey(segments[i]) then return false, "a GUID is not stored" end
	end
	if not SavedVars.IsStorable(value) then return false, "value cannot be stored" end
	if type(db[section]) ~= "table" then db[section] = {} end
	local node = db[section]
	for i = 1, #segments - 1 do
		local child = node[segments[i]]
		if child == nil then
			if value == nil then return true end
			child = {}
			node[segments[i]] = child
		elseif type(child) ~= "table" then
			return false, "'" .. segments[i] .. "' is not a group"
		end
		node = child
	end
	local last = segments[#segments]
	if node[last] == value then return true end
	node[last] = value
	Events.Send(ns.MSG.SETTING_CHANGED, path, value, section)
	return true
end

local function fillDefaults()
	if not writable() then return end
	for section in pairs(SECTIONS) do
		if type(ns.DB[section]) ~= "table" then ns.DB[section] = {} end
		fillMissing(ns.DB[section], defaults[section], 0)
	end
end

function Settings.RegisterDefaults(section, tbl)
	if type(section) ~= "string" or section == "" then return false, "section must be a string" end
	if type(tbl) ~= "table" then return false, "defaults must be a table" end
	local root = defaults.settings
	if SECTIONS[section] then
		root = defaults[section]
	else
		local segments = split(section)
		if not segments then return false, "invalid group name" end
		for i = 1, #segments do
			local child = root[segments[i]]
			if child == nil then
				child = {}
				root[segments[i]] = child
			elseif type(child) ~= "table" then
				return false, "'" .. segments[i] .. "' is not a group"
			end
			root = child
		end
	end
	fillMissing(root, tbl, 0)
	if Settings.ready then fillDefaults() end
	return true
end

local function snapshot(ledger)
	local ran = {}
	if type(ledger) == "table" then
		for name, done in pairs(ledger) do
			if done then ran[name] = true end
		end
	end
	return ran
end

local function holderFor(scope)
	if scope == "character" then return SavedVars.CharDB() end
	if not writable() then return nil end
	return ns.DB
end

local function runMigration(entry, ran)
	local holder = holderFor(entry.scope)
	if not holder then return false end
	if type(holder.migrations) ~= "table" then holder.migrations = {} end
	local ledger = holder.migrations
	if ledger[entry.name] then return false end
	local before = ran or snapshot(ledger)
	ledger[entry.name] = true
	local data
	if entry.scope == "character" then
		data = SavedVars.CharState()
	else
		if type(holder.settings) ~= "table" then holder.settings = {} end
		data = holder.settings
	end
	Events.SafeCall(entry.fn, data, before, holder)
	return true
end

function Settings.RegisterMigration(name, fn, opts)
	if type(name) ~= "string" or name == "" then return false, "RegisterMigration: name must be a string" end
	if type(fn) ~= "function" then return false, "RegisterMigration: fn must be a function" end
	if migrationByName[name] then return false, "RegisterMigration: " .. name .. " is registered already" end
	local scope = type(opts) == "table" and opts.scope == "character" and "character" or "account"
	local entry = { name = name, fn = fn, scope = scope }
	migrationByName[name] = entry
	migrationOrder[#migrationOrder + 1] = entry
	if Settings.ready and runMigration(entry) then Events.Send(ns.MSG.SETTING_CHANGED, "", nil, "settings") end
	return true
end

function Settings.Apply()
	Settings.ready = true
	local accountRan = snapshot(ns.DB and ns.DB.migrations)
	local charDB = SavedVars.CharDB()
	local charRan = snapshot(charDB and charDB.migrations)
	for _, entry in ipairs(migrationOrder) do
		runMigration(entry, entry.scope == "character" and charRan or accountRan)
	end
	fillDefaults()
end

-- ---- /llg get, /llg set -------------------------------------------------------

local function valueText(value)
	if type(value) == "string" then return '"' .. value .. '"' end
	return tostring(value)
end

local function collect(node, prefix, out, depth)
	if type(node) ~= "table" or depth > MAX_DEPTH then return end
	for key, value in pairs(node) do
		local path = prefix == "" and tostring(key) or (prefix .. "." .. tostring(key))
		if type(value) == "table" then
			collect(value, path, out, depth + 1)
		else
			out[path] = true
		end
	end
end

local function leafPaths(prefix)
	local set = {}
	local segments = prefix ~= "" and split(prefix) or {}
	if not segments then return {} end
	local db = ns.DB
	if db and type(db.settings) == "table" then collect(walk(db.settings, segments), prefix, set, 0) end
	collect(walk(defaults.settings, segments), prefix, set, 0)
	local paths = {}
	for path in pairs(set) do paths[#paths + 1] = path end
	table.sort(paths)
	return paths
end

local function listSettings(prefix)
	local paths = leafPaths(prefix)
	if #paths == 0 then
		ns.Print("no settings" .. (prefix ~= "" and (" under '" .. prefix .. "'") or ""))
		return
	end
	for i = 1, math.min(#paths, LIST_LIMIT) do
		ns.Print(paths[i] .. " = " .. valueText(Settings.Get("settings", paths[i])))
	end
	if #paths > LIST_LIMIT then
		ns.Print("... " .. (#paths - LIST_LIMIT) .. " more (" .. SLASH .. " get <group> lists one group)")
	end
end

local TRUE_WORDS = { ["true"] = true, on = true, yes = true, ["1"] = true }
local FALSE_WORDS = { ["false"] = true, off = true, no = true, ["0"] = true }

local function parseValue(text, expected)
	if expected == "boolean" then
		local word = text:lower()
		if TRUE_WORDS[word] then return true end
		if FALSE_WORDS[word] then return false end
		return nil, "expected on or off"
	elseif expected == "number" then
		local number = tonumber(text)
		if number == nil or number ~= number then return nil, "expected a number" end
		return number
	end
	return (text:gsub('^"(.*)"$', "%1"))
end

ns.Commands.Register("get", function(rest)
	if not SavedVars.status then return ns.Print("settings are not ready yet") end
	local key = rest:match("^(%S+)") or ""
	if key == "" then return listSettings("") end
	local value = Settings.Get("settings", key)
	if value == nil then return ns.Print("no setting '" .. key .. "'") end
	if type(value) == "table" then return listSettings(key) end
	ns.Print(key .. " = " .. valueText(value))
end, "show one setting, a group of them, or all (get [key])")

ns.Commands.Register("set", function(rest)
	if not SavedVars.status then return ns.Print("settings are not ready yet") end
	local key, text = rest:match("^(%S+)%s*(.-)$")
	if not key or text == "" then return ns.Print("usage: " .. SLASH .. " set <key> <value>") end
	local current = Settings.Get("settings", key)
	if current == nil then return ns.Print("no setting '" .. key .. "' (" .. SLASH .. " get lists them)") end
	if type(current) == "table" then return ns.Print("'" .. key .. "' is a group; set one of its settings") end
	local value, reason = parseValue(text, type(current))
	if value == nil then return ns.Print("cannot set '" .. key .. "': " .. reason) end
	local ok, why = Settings.Set("settings", key, value)
	if not ok then return ns.Print("cannot set '" .. key .. "': " .. tostring(why)) end
	ns.Print(key .. " = " .. valueText(value))
end, "change a setting (set <key> <value>)")
