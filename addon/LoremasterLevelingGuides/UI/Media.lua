-- Loremaster Leveling Guides UI: Media. The one place that spells the media root and the
-- fallback textures; every texture path in the addon is built by Media.Path
-- (Nav's Arrow, the Map pins and this panel included).
--
--   Media.Path(relative) -> "Interface\AddOns\LoremasterLevelingGuides\UI\Media\<relative>"
--       relative uses backslashes and no extension, like upstream ("Nav\arrow", "UI\icon-kill");
--       nil or "" gives nil. Forward slashes are normalised to backslashes.
--   Media.Fallback(name) -> a Blizzard built-in texture for a name this folder does not ship
--   Media.ROOT, Media.WHITE

local _, ns = ...

local Media = {}
ns.Media = Media

-- Follow the addon folder name (Core/Constants.lua ADDON).
local ADDON_FOLDER = ns.Constants and ns.Constants.ADDON or "LoremasterLevelingGuides"
Media.ROOT = "Interface\\AddOns\\" .. ADDON_FOLDER .. "\\UI\\Media\\"
Media.WHITE = "Interface\\Buttons\\WHITE8X8"

local FALLBACKS = {
	white = Media.WHITE,
	close = "Interface\\Buttons\\UI-Panel-MinimizeButton-Up",
}

function Media.Path(relative)
	if type(relative) ~= "string" or relative == "" then return nil end
	relative = relative:gsub("/", "\\"):gsub("^\\+", "")
	return Media.ROOT .. relative
end

function Media.Fallback(name)
	return FALLBACKS[name] or Media.WHITE
end
