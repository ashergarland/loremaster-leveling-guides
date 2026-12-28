-- Loremaster Leveling Guides: player level and maximum level.
-- There is no experience table here (none is confirmed for Retail); every
-- number comes from a client API that is read defensively. All the API names
-- below are UNVERIFIED on the target client (docs/retail/PACK_CONTRACT.md Q13):
-- each is looked up with Api.Resolve, called under pcall, and a result that is
-- missing, restricted (secret) or not a sane number is nil. Nothing is guessed.
--
--   Levels.MaxLevel() -> integer | nil        first API of MAX_LEVEL_APIS that answers
--   Levels.Player() -> { level, xp, xpMax }   a fresh table; a member is nil when unknown
--   Levels.MAX_LEVEL -> integer | nil         MaxLevel() as of the last Refresh
--   Levels.Refresh()                          runs at OnEnable and on PLAYER_LEVEL_UP
--
-- The engine extends this table later by adding functions; it never replaces it.

local _, ns = ...
local Api, Events = ns.Api, ns.Events

local Levels = ns.NewModule("Levels")
ns.Levels = Levels

Levels.MAX_LEVEL_APIS = { "GetMaxPlayerLevel", "GetMaxLevelForPlayerExpansion" }

local function readNumber(value, minimum)
	if value == nil or Api.IsSecret(value) then return nil end
	if type(value) ~= "number" or value ~= value or value < minimum then return nil end
	return value
end

local function readInteger(value, minimum)
	value = readNumber(value, minimum)
	if value and value == math.floor(value) then return value end
	return nil
end

local function call(name, ...)
	local ok, value = Api.Call(name, ...)
	if ok then return value end
	return nil
end

function Levels.MaxLevel()
	for _, name in ipairs(Levels.MAX_LEVEL_APIS) do
		local level = readInteger(call(name), 1)
		if level then return level end
	end
	return nil
end

function Levels.Player()
	return {
		level = readInteger(call("UnitLevel", "player"), 1),
		xp = readNumber(call("UnitXP", "player"), 0),
		xpMax = readNumber(call("UnitXPMax", "player"), 0),
	}
end

function Levels.Refresh()
	Levels.MAX_LEVEL = Levels.MaxLevel()
end

function Levels:OnEnable()
	Levels.Refresh()
end

Events.Register("PLAYER_LEVEL_UP", Levels, function()
	Levels.Refresh()
end)
