-- Loremaster Leveling Guides Engine: guide predicates relocated from upstream Guides.lua
-- (PACK_CONTRACT 7.2): Matches, GuideMatches, GuideLevels. Adapted; see
-- Engine/UPSTREAM.md. Upstream is GPL-3.0; this file keeps that license.
--
--   Engine.Matches(only, player)   -> true | false | nil   (nil = unknown)
--   Engine.GuideMatches(g, player) -> true | false | "unknown"
--   Engine.GuideLevels(g)          -> min | nil, max | nil (nil = unknown)
-- `player` defaults to Compat.GetPlayerInfo(). A nil player field never
-- excludes and never confirms: a restricted guide is "unknown" for it.

local _, ns = ...
local Api, Compat = ns.Api, ns.Compat
local Engine = ns.Engine
local P = Engine.Own

-- The client's race file for the Forsaken is "Scourge"; guides may write "Undead".
local RACE_ALIAS = { scourge = "undead" }

local function normRace(value)
	value = value:lower()
	return RACE_ALIAS[value] or value
end

local function identity(value) return value:lower() end

-- Positive lists only (PACK_CONTRACT 3.3). Empty or absent list: true. A list
-- against an unknown value: nil.
local function listMatches(list, value, norm)
	if type(list) ~= "table" or #list == 0 then return true end
	if type(value) ~= "string" or value == "" or Api.IsSecret(value) then return nil end
	norm = norm or identity
	value = norm(value)
	for i = 1, #list do
		if type(list[i]) == "string" and norm(list[i]) == value then return true end
	end
	return false
end

local function both(a, b)
	if a == false or b == false then return false end
	if a == nil or b == nil then return nil end
	return true
end

local function playerOf(player)
	if type(player) == "table" then return player end
	return Compat.GetPlayerInfo() or {}
end

function Engine.Matches(only, player)
	if type(only) ~= "table" then return true end
	player = playerOf(player)
	local result = listMatches(only.classes, player.class)
	result = both(result, listMatches(only.races, player.race, normRace))
	return both(result, listMatches(only.factions, player.faction))
end

function Engine.GuideMatches(guide, player)
	if type(guide) ~= "table" then return false end
	player = playerOf(player)
	local result = true
	if guide.faction then
		local side = player.faction
		if type(side) ~= "string" or Api.IsSecret(side) then
			result = nil
		elseif tostring(guide.faction):lower() ~= side:lower() then
			result = false
		end
	end
	result = both(result, listMatches(guide.races, player.race, normRace))
	result = both(result, listMatches(guide.classes, player.class))
	if result == nil then return "unknown" end
	return result
end

function Engine.GuideLevels(guide)
	if type(guide) ~= "table" then return nil, nil end
	local level = type(guide.eligibility) == "table" and guide.eligibility.level or nil
	local min, max = guide.minLevel, guide.maxLevel
	if min == nil and type(level) == "table" then min = level.min end
	if max == nil and type(level) == "table" then max = level.max end
	return min, max
end

P.listMatches = listMatches
