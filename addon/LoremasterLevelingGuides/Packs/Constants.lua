-- Loremaster Leveling Guides packs: the Packs module table and every constant the loader
-- shares (docs/retail/PACK_CONTRACT.md sections 2, 3, 9). One place for names,
-- patterns, limits, reserved ids, message names and storage keys.
--
--   ns.Packs                    the module (Validate, ValidateSet, RegisterPack, ... in the later files)
--   Packs.PACK_API              number, what this runtime accepts (a pack that edits the copy changes nothing)
--   Packs.DATA_SCHEMA           { min, max }, the accepted dataSchema range (same: private copies decide)
--   Packs._K                    internal constants for the other Packs files (not a public surface)
--
-- The version contract (research/VERSIONING.md section 3): packApi must equal
-- PACK_API; dataSchema must lie inside DATA_SCHEMA.min..max; gameBuild is
-- compared as a warning only. Files of this directory capture only Core
-- modules and earlier Packs files at file scope (PACK_CONTRACT 7.1); everything
-- owned by a later directory is read inside functions.

local ns = _G.LoremasterLevelingGuides

local Packs = ns.NewModule("Packs")
ns.Packs = Packs

local PACK_API = ns.PACK_API
if type(PACK_API) ~= "number" then PACK_API = 1 end

-- dataSchema 1 is the first and only accepted shape; a bump follows research/VERSIONING.md section 3.
local DATA_MIN, DATA_MAX = 1, 1
local reserved = type(ns.DATA_SCHEMA) == "table" and ns.DATA_SCHEMA or nil
if reserved and type(reserved.min) == "number" and type(reserved.max) == "number" and reserved.min <= reserved.max then
	DATA_MIN, DATA_MAX = reserved.min, reserved.max
end
ns.DATA_SCHEMA = { min = DATA_MIN, max = DATA_MAX }

Packs.PACK_API = PACK_API
Packs.DATA_SCHEMA = { min = DATA_MIN, max = DATA_MAX }

local K = {}
Packs._K = K

K.PACK_API = PACK_API
K.DATA_MIN = DATA_MIN
K.DATA_MAX = DATA_MAX

-- Names of the messages and storage the loader uses; ns.MSG.PACKS_CHANGED wins when Core provides it.
K.MSG_PACKS_CHANGED = "LLG_PACKS_CHANGED"
K.COMMAND = "packs"
K.PROGRESS_SECTION = "progress"
K.PROGRESS_KEY = "packs"

-- Severity literals of a problem entry (the contract names E and W without spelling the value).
K.ERROR = "E"
K.WARNING = "W"

-- These include upstream IDs reserved by the pack contract, not addon aliases.
K.RESERVED_IDS = {
	["polestar"] = true,
	["polestar-retail"] = true,
	["retail"] = true,
	["core"] = true,
	["guides"] = true,
	["forever"] = true,
	["lookup"] = true,
	["draft"] = true,
	["imported"] = true,
	["polestar-experimental"] = true,
}

-- Limits (PACK_CONTRACT 2.2, 3.2, 3.3, 9). 600 steps and 24 goals are soft limits (ASSUMED, Q11).
K.MAX_PACK_ID = 32
K.MIN_PACK_ID = 2
K.MAX_ADDON = 64
K.MAX_TITLE_PACK = 64
K.MAX_VERSION = 64
K.MAX_GUIDE_ID = 96
K.MAX_GUIDE_TITLE = 96
K.MAX_STRING = 400
K.MAX_STEPS = 600
K.MAX_GOALS = 24
K.MAX_WAIT = 3600
K.MAX_RADIUS = 500
K.MAX_EXPR_DEPTH = 16
K.MAX_GUIDE_ERRORS = 100
K.MAX_STORED_PROBLEMS = 200
K.MAX_PRINTED = 3
K.MAX_LISTED = 10
K.PRINT_TEXT = 220

-- Session caps (ASSUMED, not in PACK_CONTRACT): a pack registered beyond MAX_PACKS is refused as "pack-limit"
-- (no section 9 code exists for it); MAX_REFUSED refused records stay listed; only MAX_PRINTED_REFUSALS refusal
-- notices reach the chat per session, then one line says the rest are suppressed.
K.MAX_PACKS = 64
K.MAX_REFUSED = 50
K.MAX_PRINTED_REFUSALS = 5

-- Optional pack meta string limits (PACK_CONTRACT 2.2).
K.META_LIMITS = { author = 64, website = 200, source = 200, notes = 200, license = 200, status = 64 }

-- The pack-id slot of a guide id for connector guides: "<pack>/connector/<slug>" (PACK_CONTRACT 4.8).
K.CONNECTOR_SEGMENT = "connector"

K.MODES = { leveling = true, loremaster = true }
K.FACTIONS = { Alliance = true, Horde = true }
K.COVERAGE = { draft = true, validated = true, playtested = true }
K.VALIDATION = {
	["unverified"] = true,
	["source-reported"] = true,
	["cross-checked"] = true,
	["reviewed"] = true,
	["client-confirmed"] = true,
}
-- Catalog vocabulary (6.2.2 R-3): routes, entries and achievements say "both"; a guideEntry omits faction instead.
K.CATALOG_FACTIONS = { Alliance = true, Horde = true, both = true }
K.CATALOG_COVERAGE = { unmapped = true, draft = true, validated = true, playtested = true }
K.CATALOG_ENTRY_KINDS = { chromie = true, start = true }
-- CONTRACTS 5 provenance sources; a value outside the list is warning T03, never an error.
K.PROVENANCE_SOURCES = { recorder = true, att = true, manual = true, ["blizzard-api"] = true, other = true }
K.CREDIT = { character = true, account = true }
K.SKIP = { done = true, credit = true }
K.QUEST_STATES = { completed = true, active = true, completedOrActive = true }
K.WHEN_OPS = { ["<"] = true, ["<="] = true, [">"] = true, [">="] = true }
K.ENTRY_KINDS = { start = true, level = true, quest = true, zone = true, chromie = true, guide = true }
K.EXIT_KINDS = { guide = true, level = true, ["end"] = true }
K.END_CONDITIONS = { level = true, achievement = true, quest = true }
K.GAME_BUILD_STATUS = { confirmed = true, unconfirmed = true }

-- ASSUMED list (PACK_CONTRACT 3.6, Q4): a token outside it is warning T03, never an error.
K.KNOWN_RACES = {}
for race in ([[Human Dwarf NightElf Gnome Draenei Worgen Pandaren Orc Scourge Tauren Troll BloodElf Goblin
VoidElf LightforgedDraenei DarkIronDwarf KulTiran Mechagnome Nightborne HighmountainTauren MagharOrc
ZandalariTroll Vulpera Dracthyr Earthen Haranir]]):gmatch("%S+") do
	K.KNOWN_RACES[race] = true
end
