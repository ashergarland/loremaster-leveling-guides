-- Loremaster Leveling Guides: locale. enUS only; there are no translations.
-- ns.L is the lookup every user-facing string goes through, so a translation
-- could be added later without touching callers. A key with no entry is its own
-- text, which is why the English text is the key. It never returns nil.
--
--   ns.Locale.code                "enUS"
--   ns.Locale.Get(key) -> string  the entry, or the key itself
--   ns.Locale.Lookup(key) -> string | nil   the entry only (ns.LC uses it)
--   ns.Locale.Register(entries)   { [key] = text }, for a later translation pack
--   ns.L[key] -> string           same as Get
--   ns.L(key, ...) -> string      Get(key) formatted with string.format; the plain
--                                 text when there are no arguments or the format
--                                 does not fit them
--
-- A key that is not a string reads as its tostring (nil reads as "").

local _, ns = ...

local Locale = { code = "enUS" }
ns.Locale = Locale

local entries = {}

function Locale.Register(map)
	if type(map) ~= "table" then return end
	for key, text in pairs(map) do
		if type(key) == "string" and type(text) == "string" then entries[key] = text end
	end
end

-- The entry for a key, or nil: unlike Get, a missing entry is not its own text.
function Locale.Lookup(key)
	if type(key) ~= "string" then return nil end
	return entries[key]
end

function Locale.Get(key)
	if type(key) ~= "string" then
		if key == nil then return "" end
		return tostring(key)
	end
	local text = entries[key]
	if text == nil then return key end
	return text
end

ns.L = setmetatable({}, {
	__index = function(_, key) return Locale.Get(key) end,
	__newindex = function(_, key, text) Locale.Register({ [key] = text }) end,
	__call = function(_, key, ...)
		local text = Locale.Get(key)
		if select("#", ...) == 0 then return text end
		local ok, formatted = pcall(string.format, text, ...)
		if ok then return formatted end
		return text
	end,
})
