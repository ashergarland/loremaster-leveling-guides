-- Loremaster Leveling Guides: SavedVariables and schema migration.
-- Two saved variables (names in Core/Constants.lua; both declared in the TOC):
--
--   account DB        LoremasterLevelingGuidesDB (SavedVariables): shared by every
--                     character. Schema 1: { schema = 1, settings = {}, progress = {} }
--                     plus `migrations` (names of the ns.RegisterMigration steps
--                     that ran) once one has. progress.packs and coordinator
--                     preferences live here.
--   character DB      LoremasterLevelingGuidesCharDB (SavedVariablesPerCharacter): this
--                     character's own file, { schema = 1, progress = {} }, plus
--                     `appearance` ({ scheme }) once the character picks a theme. The
--                     step ticks, skips, current guide and route position live
--                     in progress, reached through ns.CharState(). It has no
--                     migration: it is new, readers ignore keys they do not know,
--                     and a newer runtime's keys are kept. No character name or
--                     GUID is ever written to either: the file is already per
--                     character, so nothing needs one.
--
-- The client restores both globals after the files load and before
-- ADDON_LOADED; Core/Bootstrap.lua calls Init then.
--
--   SavedVars.SCHEMA                  current account schema number
--   SavedVars.Migrate(db) -> db, status
--       brings any value up to SCHEMA, one migration step at a time.
--       status = { from, to, migrated, repaired, reset, newer }. A database
--       written by a newer runtime (schema above SCHEMA) is returned
--       untouched with status.newer set: it is read, never written.
--   SavedVars.Init() -> db, status    sets both globals, ns.DB (the account
--                                     table, never a function) and ns.CharState
--   SavedVars.CharState() -> table | nil   LoremasterLevelingGuidesCharDB.progress, created
--                                     on first use; nil before Init (the
--                                     client has not restored the variable yet)
--   SavedVars.CharDB() -> table | nil      the character DB itself (migrations ledger)
--   SavedVars.Get(section, key, default), SavedVars.Set(section, key, value) -> ok, reason
--       section is "settings" or "progress" of the account DB; key is one flat key
--       (ns.Get and ns.Set in Core/Settings.lua also take a dotted path)
--   SavedVars.IsForbiddenKey(key), SavedVars.IsStorable(value)
--   SavedVars.status                  the last Init's status
--
-- A new schema adds a migrations[n] step that upgrades a schema n-1 database
-- in place, and raises SCHEMA. Steps never delete data they do not own.

local _, ns = ...
local Constants = ns.Constants
local Api = ns.Api

local SavedVars = ns.NewModule("SavedVars")
ns.SavedVars = SavedVars

local SCHEMA = 1
SavedVars.SCHEMA = SCHEMA
SavedVars.CHAR_SCHEMA = 1

local SECTIONS = { settings = true, progress = true }
SavedVars.SECTIONS = SECTIONS

local STORABLE = { boolean = true, number = true, string = true, table = true }

-- A GUID ("Player-3676-0A1B2C3D") as a key would be exactly what the file must
-- not hold. Plain names cannot be told from other words, so Core never reads a
-- name and the rest is left to the callers.
function SavedVars.IsForbiddenKey(key)
	return type(key) == "string" and key:match("^%u%l+%-%d+%-%x+") ~= nil
end

-- A value SavedVariables can write: nil (clears), a boolean, number, string or
-- table, and never a restricted (secret) value.
function SavedVars.IsStorable(value)
	if value == nil then return true end
	if not STORABLE[type(value)] then return false end
	return not Api.IsSecret(value)
end

-- Replaces a section that is missing or not a table; true when it replaced a present, invalid value.
local function ensureSections(db)
	local replaced = false
	for section in pairs(SECTIONS) do
		local value = db[section]
		if type(value) ~= "table" then
			if value ~= nil then replaced = true end
			db[section] = {}
		end
	end
	return replaced
end

local migrations = {}

migrations[1] = function(db)
	ensureSections(db)
end

function SavedVars.Migrate(db)
	local status = { from = 0, to = SCHEMA, migrated = false, repaired = false, reset = false, newer = false }
	if type(db) ~= "table" then
		db = {}
		status.reset = true
	end
	local from = tonumber(db.schema) or 0
	from = from >= 0 and math.floor(from) or 0
	status.from = from
	if from > SCHEMA then
		status.newer = true
		status.to = from
		return db, status
	end
	for version = from + 1, SCHEMA do
		migrations[version](db)
		db.schema = version
		status.migrated = true
	end
	if not status.migrated and ensureSections(db) then status.repaired = true end
	return db, status
end

-- The character DB: any table is kept as it is (unknown keys included); a
-- missing or non-table value, or a missing progress table, is made.
local function ensureCharacter()
	local db = rawget(_G, Constants.CHAR_DB_GLOBAL)
	if type(db) ~= "table" then db = {} end
	if db.schema == nil then db.schema = SavedVars.CHAR_SCHEMA end
	if type(db.progress) ~= "table" then db.progress = {} end
	_G[Constants.CHAR_DB_GLOBAL] = db
	return db
end

function SavedVars.Init()
	-- rawget: a SavedVariables global that was never saved is simply absent.
	local db, status = SavedVars.Migrate(rawget(_G, Constants.DB_GLOBAL))
	_G[Constants.DB_GLOBAL] = db
	ns.DB = db
	SavedVars.status = status
	ensureCharacter()
	return db, status
end

function SavedVars.CharDB()
	if not SavedVars.status then return nil end
	local db = rawget(_G, Constants.CHAR_DB_GLOBAL)
	if type(db) ~= "table" then db = ensureCharacter() end
	return db
end

function SavedVars.CharState()
	local db = SavedVars.CharDB()
	if not db then return nil end
	if type(db.progress) ~= "table" then db.progress = {} end
	return db.progress
end

function SavedVars.Get(section, key, default)
	local db = ns.DB
	if not SECTIONS[section] or not db then return default end
	local data = db[section]
	if type(data) ~= "table" then return default end
	local value = data[key]
	if value == nil then return default end
	return value
end

function SavedVars.Set(section, key, value)
	local db = ns.DB
	if not SECTIONS[section] then return false, "unknown section" end
	if not db then return false, "not initialised" end
	if SavedVars.status and SavedVars.status.newer then return false, "database is from a newer runtime" end
	if SavedVars.IsForbiddenKey(key) then return false, "a GUID is not stored" end
	if not SavedVars.IsStorable(value) then return false, "value cannot be stored" end
	db[section][key] = value
	return true
end
