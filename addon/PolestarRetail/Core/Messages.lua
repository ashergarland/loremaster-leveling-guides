-- Polestar Retail: internal message names.
-- Messages travel through Events.Send / Events.Listen (and ns.Fire / ns.On) and
-- never reach the client's event system. The strings are built from the
-- message prefix in Core/Constants.lua, so a rename is mechanical. The nine
-- from docs/retail/PACK_CONTRACT.md 7.3 and the two Bootstrap sends come first;
-- the last two are Core's own (a setting changed, the hidden state changed).
--
--   ns.MSG.<NAME> -> string     e.g. ns.MSG.STEP_CHANGED == "POLESTAR_RETAIL_STEP_CHANGED"
--
-- Senders send only after their own state is consistent. A module may use a
-- plain string for a message of its own; ns.MSG is not a closed list.

local _, ns = ...

local prefix = ns.Constants.MESSAGE_PREFIX

local NAMES = {
	"INITIALIZED",
	"ENABLED",
	"PACKS_CHANGED",
	"MODE_CHANGED",
	"GUIDE_CHANGED",
	"GUIDE_PANEL_HIDDEN",
	"STEP_CHANGED",
	"STEP_STATE",
	"WAYPOINT_CHANGED",
	"GUIDE_FINISHED",
	"QUEST_STATE",
	"QUEST_DIALOG",
	"PLAYTEST_DIAGNOSTIC",
	"CREDIT_CHANGED",
	"SETTING_CHANGED",
	"HIDDEN_CHANGED",
}

local MSG = {}
for _, name in ipairs(NAMES) do
	MSG[name] = prefix .. name
end

ns.MSG = MSG
