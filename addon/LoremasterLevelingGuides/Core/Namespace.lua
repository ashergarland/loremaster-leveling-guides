-- Loremaster Leveling Guides runtime: the addon table, version contract and module registry.
-- The addon table the client hands every file (`...`) is the only global the
-- runtime creates (Constants.GLOBAL, set by Core/Constants.lua); modules hang
-- off it. Retail-only: no Forever client, data addon or companion addon is
-- assumed.
--
--   ns.VERSION        runtime semver, read from the TOC (## Version)
--   ns.PACK_API       integer, the pack format version this runtime accepts
--   ns.TARGET         the client the runtime is developed against (unconfirmed)
--   ns.NewModule(name) -> module       (error on a duplicate or invalid name)
--   ns.GetModule(name) -> module | nil
--   ns.ModuleNames()   -> { names in load order }
--   ns.Print(...)      chat output with the runtime's prefix
--
-- A module may define OnInitialize and OnEnable, called as module:OnInitialize(ns)
-- (SavedVariables are ready; ADDON_LOADED for this addon) and module:OnEnable(ns)
-- (PLAYER_LOGIN). Core/Bootstrap.lua calls them in load order and keeps one
-- module's error from stopping the rest.

local ADDON_NAME, ns = ...
local Constants = ns.Constants

ns.NAME = ADDON_NAME or Constants.ADDON
ns.DISPLAY_NAME = Constants.DISPLAY_NAME
ns.PACK_API = 1

-- Unconfirmed until a recorder capture reports the same values (baseline.json).
ns.TARGET = { build = "12.1.7.71586", interface = 120107, confirmed = false }

local function metadata(field)
	local addons = rawget(_G, "C_AddOns")
	local get = type(addons) == "table" and rawget(addons, "GetAddOnMetadata")
	if type(get) ~= "function" then return nil end
	local ok, value = pcall(get, ns.NAME, field)
	if ok and type(value) == "string" and value ~= "" then return value end
	return nil
end

ns.VERSION = metadata("Version") or "0.0.0-unknown"

local modules, order = {}, {}

function ns.NewModule(name)
	if type(name) ~= "string" or name == "" then error("module name must be a non-empty string", 2) end
	if modules[name] then error("module already registered: " .. name, 2) end
	local module = { name = name }
	modules[name] = module
	order[#order + 1] = name
	return module
end

function ns.GetModule(name)
	return modules[name]
end

function ns.ModuleNames()
	local out = {}
	for i = 1, #order do out[i] = order[i] end
	return out
end

function ns.Print(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	print(ns.DISPLAY_NAME .. ": " .. table.concat(parts, " "))
end
