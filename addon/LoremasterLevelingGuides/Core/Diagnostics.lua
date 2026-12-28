-- Loremaster Leveling Guides: diagnostics for bug reports and first runs on a new build.
-- Reads the client build, locale and faction, and probes the APIs the project
-- relies on. A probe only asks whether the name resolves to a function; it
-- never calls the API and never assumes it exists. A missing API is a fact to
-- report, not an error. Every game value goes through Api.Safe first.
--
--   Diagnostics.API_PROBES      { "Qualified.name", ... } checked by Diagnostics.Probe
--   Diagnostics.Probe() -> { [name] = boolean }
--   Diagnostics.Collect() -> table      build, interface, locale, faction, api, runtime
--   Diagnostics.Lines() -> { strings }  what `/llg diag` prints
--
-- The names are probes, not a statement that every one exists on the target
-- client: the recorder and the client decide that.

local _, ns = ...
local Api = ns.Api

local Diagnostics = ns.NewModule("Diagnostics")
ns.Diagnostics = Diagnostics

Diagnostics.API_PROBES = {
	-- achievements (account-wide credit and character credit are different answers)
	"GetAchievementInfo",
	"GetAchievementNumCriteria",
	"GetAchievementCriteriaInfo",
	"GetAchievementCriteriaInfoByID",
	"GetAchievementCategory",
	"GetCategoryList",
	"GetCategoryNumAchievements",
	"GetPreviousAchievement",
	"GetNextAchievement",
	"C_AchievementInfo.IsValidAchievement",
	-- quest log and quest lines
	"C_QuestLog.GetInfo",
	"C_QuestLog.GetNumQuestLogEntries",
	"C_QuestLog.GetLogIndexForQuestID",
	"C_QuestLog.IsOnQuest",
	"C_QuestLog.IsComplete",
	"C_QuestLog.ReadyForTurnIn",
	"C_QuestLog.IsQuestFlaggedCompleted",
	"C_QuestLog.IsQuestFlaggedCompletedOnAccount",
	"C_QuestLog.GetAllCompletedQuestIDs",
	"C_QuestLog.GetQuestObjectives",
	"C_QuestLog.GetTitleForQuestID",
	"C_QuestLog.GetNextWaypoint",
	"C_QuestLog.GetZoneStoryInfo",
	"C_QuestLine.GetAvailableQuestLines",
	"C_QuestLine.GetQuestLineInfo",
	"C_QuestLine.GetQuestLineQuests",
	"C_QuestLine.RequestQuestLinesForMap",
	-- campaigns
	"C_CampaignInfo.GetCampaignID",
	"C_CampaignInfo.GetCampaignInfo",
	"C_CampaignInfo.GetCampaignChapterInfo",
	"C_CampaignInfo.GetChapterIDs",
	"C_CampaignInfo.GetAvailableCampaigns",
	"C_CampaignInfo.IsCampaignQuest",
	-- maps and waypoints
	"C_Map.GetBestMapForUnit",
	"C_Map.GetMapInfo",
	"C_Map.GetPlayerMapPosition",
	"C_Map.GetMapChildrenInfo",
	"C_Map.GetWorldPosFromMapPos",
	"C_Map.SetUserWaypoint",
	"C_Map.ClearUserWaypoint",
	"C_SuperTrack.SetSuperTrackedUserWaypoint",
	-- Chromie Time
	"C_ChromieTime.GetChromieTimeExpansionOptions",
	"C_ChromieTime.SetChromieTimeExpansionOption",
	"C_ChromieTime.CloseUI",
	"C_PlayerInfo.CanPlayerEnterChromieTime",
	"UnitChromieTimeID",
	-- add-on metadata and loading
	"C_AddOns.GetAddOnMetadata",
	"C_AddOns.IsAddOnLoaded",
	"C_AddOns.DoesAddOnExist",
	"C_AddOns.GetNumAddOns",
	-- client, player and restricted values
	"GetBuildInfo",
	"GetLocale",
	"UnitFactionGroup",
	"UnitLevel",
	"UnitRace",
	"C_Timer.After",
	"hooksecurefunc",
	"issecretvalue",
	"canaccessvalue",
	-- player level and experience (names UNVERIFIED on the target client; Core/Levels.lua)
	"UnitXP",
	"UnitXPMax",
	"GetMaxPlayerLevel",
	"GetMaxLevelForPlayerExpansion",
}

function Diagnostics.Probe()
	local result = {}
	for _, name in ipairs(Diagnostics.API_PROBES) do
		result[name] = Api.Has(name)
	end
	return result
end

local function clientBuild()
	local get = Api.Resolve("GetBuildInfo")
	if not get then return nil end
	local ok, version, build, date, interface = pcall(get)
	if not ok then return nil end
	version = Api.SafeString(version, nil)
	if not version then return nil end
	return {
		version = version,
		build = Api.SafeString(build, nil),
		date = Api.SafeString(date, nil),
		interface = tonumber(Api.Safe(interface, nil)),
	}
end

local function readFaction()
	local get = Api.Resolve("UnitFactionGroup")
	if not get then return nil end
	local ok, faction = pcall(get, "player")
	if not ok then return nil end
	return Api.SafeString(faction, nil)
end

local function readLocale()
	local get = Api.Resolve("GetLocale")
	if not get then return nil end
	local ok, locale = pcall(get)
	if not ok then return nil end
	return Api.SafeString(locale, nil)
end

function Diagnostics.Collect()
	local api = Diagnostics.Probe()
	local missing = {}
	for name, present in pairs(api) do
		if not present then missing[#missing + 1] = name end
	end
	table.sort(missing)
	return {
		runtime = { version = ns.VERSION, packApi = ns.PACK_API, schema = ns.SavedVars and ns.SavedVars.SCHEMA },
		target = { build = ns.TARGET.build, interface = ns.TARGET.interface, confirmed = ns.TARGET.confirmed },
		client = clientBuild(),
		locale = readLocale(),
		faction = readFaction(),
		secretValues = Api.Has("issecretvalue"),
		api = api,
		missing = missing,
	}
end

function Diagnostics.Lines()
	local info = Diagnostics.Collect()
	local lines = {}
	local function add(text) lines[#lines + 1] = text end
	add("runtime " .. tostring(info.runtime.version) .. ", pack API " .. tostring(info.runtime.packApi) .. ", saved schema " .. tostring(info.runtime.schema))
	local client = info.client
	if client then
		add("client " .. client.version .. " build " .. tostring(client.build) .. " interface " .. tostring(client.interface))
		local matches = client.build ~= nil and (client.version .. "." .. client.build) == info.target.build and client.interface == info.target.interface
		add("development target " .. info.target.build .. " / " .. tostring(info.target.interface) .. " (unconfirmed): " .. (matches and "matches this client" or "differs from this client"))
	else
		add("client build unavailable (GetBuildInfo)")
	end
	add("locale " .. tostring(info.locale or "unknown") .. ", faction " .. tostring(info.faction or "unknown"))
	add("secret values: " .. (info.secretValues and "issecretvalue present" or "issecretvalue absent"))
	local total = #Diagnostics.API_PROBES
	add("api probes: " .. (total - #info.missing) .. "/" .. total .. " present")
	if #info.missing > 0 then add("missing: " .. table.concat(info.missing, ", ")) end
	return lines
end
