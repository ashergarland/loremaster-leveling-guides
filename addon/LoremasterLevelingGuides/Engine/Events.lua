-- Loremaster Leveling Guides Engine: event wiring. Re-evaluation is coalesced (0.2 s);
-- messages that can change what the Engine reads: QUEST_STATE, CREDIT_CHANGED,
-- MODE_CHANGED, PACKS_CHANGED. Client events (UNVERIFIED names, PACK_CONTRACT
-- 5.2): PLAYER_LEVEL_UP, zone changes, bag and bind updates, player casts.
-- The saved guide is re-adopted at OnEnable (and when packs finish loading).

local _, ns = ...
local MSG = ns.MSG
local Engine = ns.Engine
local P = Engine.Own
local C = P.C

local REFRESH_EVENTS = {
	"PLAYER_LEVEL_UP", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA",
	"PLAYER_ENTERING_WORLD", "BAG_UPDATE_DELAYED", "HEARTHSTONE_BOUND", "PLAYER_ALIVE", "UPDATE_FACTION",
	"QUEST_AUTOCOMPLETE", "QUEST_POI_UPDATE", "WAYPOINT_UPDATE",
	"GOSSIP_SHOW", "GOSSIP_CLOSED", "QUEST_GREETING", "QUEST_DETAIL", "QUEST_FINISHED",
}

function Engine.OnEnable()
	Engine.Restore()
	Engine.Refresh()
end

ns.On(MSG.QUEST_STATE, function(id, kind) P.scheduleRefresh(kind, id) end, Engine)
ns.On(MSG.CREDIT_CHANGED, function() P.scheduleRefresh("credit") end, P)
ns.On(MSG.MODE_CHANGED, function(mode)
	if C.MODES[mode] then Engine.SetMode(mode) end
end, C)
ns.On(MSG.PACKS_CHANGED, function()
	if not Engine.Restore() then P.scheduleRefresh() end
end, ns.Events)

for _, event in ipairs(REFRESH_EVENTS) do
	ns.RegisterEvent(event, function() P.scheduleRefresh(event) end, Engine)
end

-- A timeline selection need not put a quest in the log.
ns.RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(event)
	if ns.Catalog and ns.Catalog.IsChromieTrip and ns.Catalog.IsChromieTrip(P.guide) then
		P.scheduleRefresh(event)
	end
end, Engine)

ns.RegisterEvent("UNIT_SPELLCAST_SUCCEEDED", function(_, _, _, spellId)
	P.noteCast(spellId)
	P.scheduleRefresh()
end, "player")
