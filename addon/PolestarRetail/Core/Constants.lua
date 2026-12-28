-- The display name is independent of the installed folder, saved variables,
-- and pack identifiers, which preserve compatibility with earlier previews.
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
	ADDON = "PolestarRetail",
	GLOBAL = "PolestarRetail",
	DISPLAY_NAME = "Loremaster Leveling Guides",
	DB_GLOBAL = "PolestarRetailDB",
	CHAR_DB_GLOBAL = "PolestarRetailCharDB",
	SLASH = "/llg",
	SLASH_KEY = "POLESTARRETAIL",
	MESSAGE_PREFIX = "POLESTAR_RETAIL_",
}

ns.Constants = Constants
_G[Constants.GLOBAL] = ns
