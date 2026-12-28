-- Loremaster Leveling Guides: primitives for feature detection and restricted values.
-- Retail can remove, rename or restrict an API between builds, and 12.x adds
-- secret values that addon code may hold but not inspect. Anything that
-- reads a game value or asks whether an API exists goes through here.
--
--   Api.Resolve("C_QuestLog.GetInfo") -> function | nil
--       Walks the dotted name with rawget: never calls the API, never trips a
--       metatable, never assumes existence. Only functions are returned.
--   Api.Has(name) -> boolean
--   Api.Call(name, ...) -> ok, results...       pcall of the resolved function;
--       ok is false (and the second value a reason) when the API is missing or errors
--   Api.IsSecret(value) -> boolean              false where issecretvalue does not exist
--   Api.Safe(value, fallback) -> value | fallback   fallback for a secret value
--   Api.SafeString(value, fallback) -> string | fallback
--
-- These run on hot paths (Nav reads them every frame), so a dotted name is split once
-- and the parts are kept; a lookup afterwards is a plain walk from _G with nothing
-- allocated. Only the split is cached: the function itself is looked up on every call,
-- so a global that is replaced, removed or restored is followed at once.

local _, ns = ...

local Api = ns.NewModule("Api")
ns.Api = Api

local type, rawget = type, rawget

-- Names are source constants in practice; a caller that builds names would otherwise
-- grow the cache without end, so past this many it splits as it always did.
local MAX_CACHED = 1024
local cached = 0
local paths = {} -- name -> { part1, part2, ..., missing = "missing: name" }

local function split(name)
	local parts = {}
	for part in string.gmatch(name, "[^.]+") do parts[#parts + 1] = part end
	return parts
end

local function pathOf(name)
	local parts = paths[name]
	if parts then return parts end
	parts = split(name)
	if cached < MAX_CACHED then
		parts.missing = "missing: " .. name
		paths[name] = parts
		cached = cached + 1
	end
	return parts
end

function Api.Resolve(name)
	if type(name) ~= "string" or name == "" then return nil end
	local parts = pathOf(name)
	local value = _G
	for i = 1, #parts do
		if type(value) ~= "table" then return nil end
		value = rawget(value, parts[i])
	end
	if type(value) == "function" then return value end
	return nil
end

function Api.Has(name)
	return Api.Resolve(name) ~= nil
end

function Api.Call(name, ...)
	local fn = Api.Resolve(name)
	if not fn then
		local parts = type(name) == "string" and paths[name]
		return false, parts and parts.missing or "missing: " .. tostring(name)
	end
	return pcall(fn, ...)
end

function Api.IsSecret(value)
	local check = Api.Resolve("issecretvalue")
	if not check then return false end
	local ok, secret = pcall(check, value)
	-- A check that fails cannot clear the value, so it is treated as secret.
	if not ok then return true end
	return secret == true
end

function Api.Safe(value, fallback)
	if Api.IsSecret(value) then return fallback end
	if value == nil then return fallback end
	return value
end

function Api.SafeString(value, fallback)
	value = Api.Safe(value, nil)
	if value == nil then return fallback end
	return tostring(value)
end
