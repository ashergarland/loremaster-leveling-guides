-- Loremaster Leveling Guides uses its own addon and SavedVariables names.
-- No aliases or settings import from earlier previews.
--
--   Constants.ADDON            folder and TOC name
--   Constants.GLOBAL           the one global table (the addon table)
--   Constants.DISPLAY_NAME     player-facing name and chat prefix
--   Constants.DB_GLOBAL        account SavedVariables
--   Constants.CHAR_DB_GLOBAL   per-character SavedVariablesPerCharacter
--   Constants.SLASH            the slash command
--   Constants.SLASH_KEY        key of the SlashCmdList entry and of the SLASH_<key>n globals
--   Constants.MESSAGE_PREFIX   prefix of every internal message (Core/Messages.lua)

local _, ns = ...

local Constants = {
	ADDON = "LoremasterLevelingGuides",
	GLOBAL = "LoremasterLevelingGuides",
	DISPLAY_NAME = "Loremaster Leveling Guides",
	DB_GLOBAL = "LoremasterLevelingGuidesDB",
	CHAR_DB_GLOBAL = "LoremasterLevelingGuidesCharDB",
	SLASH = "/llg",
	SLASH_KEY = "LLG",
	MESSAGE_PREFIX = "LLG_",
}

ns.Constants = Constants
_G[Constants.GLOBAL] = ns
