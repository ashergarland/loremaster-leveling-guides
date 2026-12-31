-- Loremaster Leveling Guides: Retail client adapters (ns.Compat).
-- The member list, return conventions and every UNVERIFIED client API are in
-- Compat/README.md. Rules for every member:
--   * results are true | false | nil, nil meaning unknown;
--   * every client call goes through ns.Api.Call (pcall; a missing API is nil);
--   * a secret value is never compared, indexed or returned: it becomes nil;
--   * nothing about a character (name, realm, GUID) or an NPC is read or kept.
-- This file captures only Core modules at file scope (PACK_CONTRACT 7.1).

local ns = _G.LoremasterLevelingGuides
local Api = ns.Api

local Compat = ns.NewModule("Compat")
ns.Compat = Compat

-- Message and setting names and unverified assumptions for this directory.
Compat.CONSTANTS = {
	-- PACK_CONTRACT 7.3; ns.MSG.CREDIT_CHANGED (A2) wins when it exists.
	CREDIT_CHANGED_MESSAGE = "LLG_CREDIT_CHANGED",
	-- ASSUMED name and section of the opt-in setting (PACK_CONTRACT 4.5).
	SETTINGS_SECTION = "settings",
	CREDIT_FROM_ACCOUNT_QUEST_KEY = "creditFromAccountQuest",
	-- UNVERIFIED event names (PACK_CONTRACT 5.2). Arguments are never used.
	EVENTS = {
		"CRITERIA_UPDATE",
		"CRITERIA_COMPLETE",
		"ACHIEVEMENT_EARNED",
		"QUEST_ACCEPTED",
		"QUEST_TURNED_IN",
		"QUEST_REMOVED",
		"QUEST_LOG_UPDATE",
	},
	-- Seconds a burst of events is held before one Refresh (not measured).
	REFRESH_WINDOW = 0.5,
	-- Most (achievement, criterion, quest) values Warband keeps a baseline for.
	MAX_TRACKED = 10000,
	-- UNVERIFIED, none measured: the order of UnitPosition's first two returns is settled by comparing them with
	-- the same spot read through MapToWorld. Yards by which the two orders' distances to that spot must differ
	-- (else the spot is too near the diagonal to tell),
	AXIS_MARGIN = 25,
	-- how many times nearer the order that fits must be than the other (else the evidence is too weak to decide),
	AXIS_RATIO = 4,
	-- yards within which the nearer order must land on it (else neither fits and nothing is decided),
	AXIS_FIT = 100,
	-- seconds between attempts while nothing is decided (an attempt reads the map position, which builds tables),
	AXIS_RETRY = 1,
	-- and, while the clock cannot be read, the number of asks between attempts instead.
	AXIS_RETRY_ASKS = 60,
}

local IsSecret = Api.IsSecret
local call = Api.Call

local ID_LIMIT = 2 ^ 31

---------------------------------------------------------------------------
-- Readers: each turns a client value into a checked value or nil
---------------------------------------------------------------------------

local function readNumber(value)
	if IsSecret(value) or type(value) ~= "number" then return nil end
	if value ~= value or value == math.huge or value == -math.huge then return nil end
	return value
end

local function readString(value)
	if IsSecret(value) or type(value) ~= "string" or value == "" then return nil end
	return value
end

local function readBoolean(value)
	if IsSecret(value) or type(value) ~= "boolean" then return nil end
	return value
end

local function readInteger(value, minimum)
	value = readNumber(value)
	if type(minimum) ~= "number" then minimum = 0 end
	if value == nil or value % 1 ~= 0 or value < minimum or value >= ID_LIMIT then return nil end
	return value
end

-- A positive integer id; also the check for caller-supplied arguments.
local function isId(value)
	return readInteger(value, 1) ~= nil
end

-- A map or instance id of the world: 0 is Eastern Kingdoms, so it counts.
local function readWorldId(value)
	return readInteger(value, 0)
end

-- The checked readers, for callers that read a client value themselves.
-- Each returns the value or nil; a secret value is never inspected.
Compat.Read = {
	number = readNumber,
	string = readString,
	boolean = readBoolean,
	integer = readInteger,
	id = function(value) return readInteger(value, 1) end,
}

-- One boolean returned by a client API; nil unless it is a real boolean.
local function callBoolean(name, ...)
	local ok, value = call(name, ...)
	if not ok then return nil end
	return readBoolean(value)
end

function Compat.IsSecret(value)
	return IsSecret(value)
end

function Compat.Readable(value)
	if IsSecret(value) then return nil end
	return value
end

local function standing(data, factionId)
	if readInteger(data.factionID, 1) ~= factionId then return nil end
	return readInteger(data.currentStanding, -42000)
end

function Compat.MeetsReputation(factionId, minimum, below)
	if not isId(factionId) then return nil end
	if below ~= nil then
		if minimum ~= nil or not isId(below) then return nil end
	elseif readInteger(minimum, 0) == nil then return nil end
	local ok, data = call("C_Reputation.GetFactionDataByID", factionId)
	if not ok or IsSecret(data) or type(data) ~= "table" then return nil end
	local readable, value = pcall(standing, data, factionId)
	if not readable or value == nil then return nil end
	if below then return value < below end
	return value >= minimum
end

---------------------------------------------------------------------------
-- Hot-path helpers: no table, closure or iterator per call
---------------------------------------------------------------------------

-- Some readers below run every frame for some callers. Api.Call takes a dotted name, so these look the client
-- globals up directly with rawget, and check a value with Api.IsSecret's rule (an issecretvalue that fails counts as
-- secret; none at all counts as not secret) and readNumber's.
local function clientFunction(name)
	local fn = rawget(_G, name)
	if type(fn) == "function" then return fn end
	return nil
end

local function plainNumber(value)
	local check = rawget(_G, "issecretvalue")
	if type(check) == "function" then
		local ok, secret = pcall(check, value)
		if not ok or secret == true then return nil end
	end
	if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then return nil end
	return value
end

---------------------------------------------------------------------------
-- Quest state
---------------------------------------------------------------------------

local function questFlag(apiName)
	return function(questId)
		if not isId(questId) then return nil end
		return callBoolean(apiName, questId)
	end
end

Compat.IsOnQuest = questFlag("C_QuestLog.IsOnQuest")
Compat.IsComplete = questFlag("C_QuestLog.IsComplete")
Compat.ReadyForTurnIn = questFlag("C_QuestLog.ReadyForTurnIn")
Compat.IsQuestFlaggedCompleted = questFlag("C_QuestLog.IsQuestFlaggedCompleted")
Compat.IsQuestFlaggedCompletedOnAccount = questFlag("C_QuestLog.IsQuestFlaggedCompletedOnAccount")
Compat.IsCampaignQuest = questFlag("C_CampaignInfo.IsCampaignQuest")

-- A history flag and an outstanding copy of the same quest disagree. Wait
-- for a consistent log update; neither account credit nor readiness is a turn-in.
function Compat.CharacterQuestCompleted(questId)
	local done = Compat.IsQuestFlaggedCompleted(questId)
	if done == true and (Compat.IsOnQuest(questId) == true or Compat.ReadyForTurnIn(questId) == true) then return nil end
	return done
end

local function questPoint(map, x, y)
	map, x, y = readInteger(map, 1), readNumber(x), readNumber(y)
	if not map or not x or not y or x < 0 or x > 1 or y < 0 or y > 1 or (x == 0 and y == 0) then return nil end
	return { map = map, x = x * 100, y = y * 100 }
end

-- Only a visible quest start on this map is offer evidence. A quest line's
-- other members, its account credit and an empty response say nothing.
function Compat.AvailableQuestStarts(map)
	local starts = {}
	if not isId(map) then return starts end
	local ok, rows = call("C_QuestLine.GetAvailableQuestLines", map)
	if not ok or IsSecret(rows) or type(rows) ~= "table" then return starts end
	for _, row in ipairs(rows) do
		if not IsSecret(row) and type(row) == "table" and readBoolean(rawget(row, "isHidden")) == false
			and readBoolean(rawget(row, "isQuestStart")) == true and readInteger(rawget(row, "startMapID"), 1) == map then
			local id = readInteger(rawget(row, "questID"), 1)
			if id then starts[id] = true end
		end
	end
	return starts
end

function Compat.LoggedQuestIds()
	local ok, count = call("C_QuestLog.GetNumQuestLogEntries")
	count = ok and readInteger(count)
	if not count or count > 1000 then return nil end
	local ids = {}
	for i = 1, count do
		local found, row = call("C_QuestLog.GetInfo", i)
		if not found or IsSecret(row) or type(row) ~= "table" then return nil end
		if readBoolean(rawget(row, "isHeader")) == false then
			local id = readInteger(rawget(row, "questID"), 1)
			if id then ids[id] = true end
		end
	end
	return ids
end

-- Only the map-specific API returns a pair in the requested map's frame.
function Compat.NextQuestWaypoint(questId, preferredMap, audit)
	if not isId(questId) then return nil end
	local function result(name, ok, map, x, y)
		if not Api.Has(name) then return "unavailable" end
		if not ok then return "failed" end
		if Api.IsSecret(map) or Api.IsSecret(x) or Api.IsSecret(y) then return "unreadable" end
		if x == nil and y == nil then return "empty" end
		return "invalid"
	end
	if isId(preferredMap) then
		local name = "C_QuestLog.GetNextWaypointForMap"
		local ok, x, y = call(name, questId, preferredMap)
		local point = ok and questPoint(preferredMap, x, y)
		if audit then audit.mapLookup = point and "valid" or result(name, ok, preferredMap, x, y) end
		if point then return point end
	end
	local name = "C_QuestLog.GetNextWaypoint"
	local ok, map, x, y = call(name, questId)
	local point = ok and questPoint(map, x, y) or nil
	if audit then audit.questLookup = point and "valid" or result(name, ok, map, x, y) end
	return point
end

-- The world map's own pin for a logged quest on this map. For a quest that is
-- ready to hand in, it is the "?" at the turn-in, even without a waypoint chain.
function Compat.QuestMapPin(questId, map, audit)
	if not isId(questId) or not isId(map) then return nil end
	local name = "C_QuestLog.GetQuestsOnMap"
	local ok, rows = call(name, map)
	local status
	if not Api.Has(name) then status = "unavailable"
	elseif not ok then status = "failed"
	elseif IsSecret(rows) or type(rows) ~= "table" then status = "unreadable"
	else
		status = "empty"
		for _, row in ipairs(rows) do
			if IsSecret(row) or type(row) ~= "table" then
				status = "unreadable"
			elseif readInteger(rawget(row, "questID"), 1) == questId then
				local point = questPoint(map, rawget(row, "x"), rawget(row, "y"))
				if audit then audit.pinLookup = point and "valid" or "invalid" end
				return point
			end
		end
	end
	if audit then audit.pinLookup = status end
	return nil
end

function Compat.NextQuestWaypointText(questId)
	if not isId(questId) then return nil end
	local ok, text = call("C_QuestLog.GetNextWaypointText", questId)
	if ok then return readString(text) end
	return nil
end

local function trackerRow(info, index, questId)
	if readInteger(info.questLogIndex, 1) ~= index or readInteger(info.questID, 1) ~= questId then return nil end
	if readBoolean(info.isHeader) ~= false then return nil end
	return index, readBoolean(info.isAutoComplete)
end

local function trackerIndex(questId)
	if not isId(questId) then return nil end
	local ok, index = call("C_QuestLog.GetLogIndexForQuestID", questId)
	if not ok or not isId(index) then return nil end
	local found, info = call("C_QuestLog.GetInfo", index)
	if not found or IsSecret(info) or type(info) ~= "table" then return nil end
	local readable, verified, flag = pcall(trackerRow, info, index, questId)
	if readable then return verified, flag end
	return nil
end

function Compat.QuestTrackerTurnIn(questId)
	local _, flag = trackerIndex(questId)
	return flag
end

function Compat.QuestItem(questId)
	if not isId(questId) or Compat.IsOnQuest(questId) ~= true then return nil end
	local index = trackerIndex(questId)
	if not index then return nil end
	local ok, link, icon, _, showComplete = call("GetQuestLogSpecialItemInfo", index)
	if not ok or not readString(link) or not isId(icon) then return nil end
	local complete = Compat.IsComplete(questId)
	if complete == nil or (complete and readBoolean(showComplete) ~= true) then return nil end
	local id = tonumber(link:match("|Hitem:(%d+):") or link:match("^item:(%d+)$"))
	if not isId(id) or (Compat.GetItemCount(id) or 0) < 1 then return nil end
	-- The secure item action would equip wearable items instead of using them.
	if callBoolean("C_Item.IsEquippableItem", id) ~= false then return nil end
	local name = link:match("|h%[(.-)%]|h")
	local got, start, duration, enabled = call("GetQuestLogSpecialItemCooldown", index)
	if got and readInteger(enabled) == 1 and readNumber(start) and start >= 0 and readNumber(duration) and duration > 0 then
		return id, icon, start, duration, name
	end
	return id, icon, nil, nil, name
end

local function readObjective(list, i)
	local entry = list[i]
	if IsSecret(entry) or type(entry) ~= "table" then return nil end
	return {
		text = readString(entry.text),
		type = readString(entry.type),
		finished = readBoolean(entry.finished),
		numFulfilled = readNumber(entry.numFulfilled),
		numRequired = readNumber(entry.numRequired),
	}
end

function Compat.GetQuestObjectives(questId)
	if not isId(questId) then return nil end
	local ok, list = call("C_QuestLog.GetQuestObjectives", questId)
	if not ok or IsSecret(list) or type(list) ~= "table" then return nil end
	local out = {}
	for i = 1, #list do
		local readable, entry = pcall(readObjective, list, i)
		out[i] = readable and entry or {} -- keep later objective indices intact
	end
	return out
end

function Compat.GetQuestTitle(questId)
	if not isId(questId) then return nil end
	local ok, title = call("C_QuestLog.GetTitleForQuestID", questId)
	if not ok then return nil end
	return readString(title)
end

---------------------------------------------------------------------------
-- Player and unit
---------------------------------------------------------------------------

function Compat.GetPlayerLevel()
	local ok, level = call("UnitLevel", "player")
	if not ok then return nil end
	return readInteger(level, 1)
end

function Compat.GetPlayerFaction()
	local ok, faction = call("UnitFactionGroup", "player")
	if not ok then return nil end
	return readString(faction)
end

-- true when either source says so; false when at least one source says false and none says true.
function Compat.InCombat()
	local lockdown = callBoolean("InCombatLockdown")
	if lockdown == true then return true end
	local engaged = callBoolean("UnitAffectingCombat", "player")
	if engaged == true then return true end
	if lockdown == false or engaged == false then return false end
	return nil
end

local function bestMap(unit)
	local ok, map = call("C_Map.GetBestMapForUnit", unit)
	if not ok then return nil end
	return readInteger(map, 1)
end

function Compat.GetPlayerInfo()
	local info = {}
	info.level = Compat.GetPlayerLevel()
	info.faction = Compat.GetPlayerFaction()
	local ok, raceName, raceToken = call("UnitRace", "player")
	if ok then
		info.raceName = readString(raceName)
		info.race = readString(raceToken)
		if info.race == "EarthenDwarf" then info.race = "Earthen" end
		if info.race == "Harronir" then info.race = "Haranir" end
	end
	local classOk, _, classToken = call("UnitClass", "player")
	if classOk then info.class = readString(classToken) end
	info.mapId = bestMap("player")
	info.inCombat = Compat.InCombat()
	return info
end

function Compat.GetPlayerFacing()
	local ok, facing = call("GetPlayerFacing")
	if not ok then return nil end
	return readNumber(facing)
end

-- The player's run speed in yards per second, or nil. A hot-path reader (no table is built). UNVERIFIED:
-- GetUnitSpeed("player") returns currentSpeed, runSpeed, flightSpeed, swimSpeed in yards per second, and the second
-- is a mount's while mounted; the second is read, the others never. A speed that is not above 0 is no speed to plan
-- with, so it is nil too.
function Compat.GetRunSpeed()
	local read = clientFunction("GetUnitSpeed")
	if not read then return nil end
	local ok, _, run = pcall(read, "player")
	if not ok then return nil end
	run = plainNumber(run)
	if run == nil or run <= 0 then return nil end
	return run
end

function Compat.IsOnTaxi()
	return callBoolean("UnitOnTaxi", "player")
end

function Compat.IsFlying()
	return callBoolean("IsFlying")
end

function Compat.IsIndoors()
	return callBoolean("IsIndoors")
end

function Compat.IsSwimming()
	return callBoolean("IsSwimming")
end

function Compat.IsShiftKeyDown()
	return callBoolean("IsShiftKeyDown")
end

function Compat.IsInInstance()
	local ok, inside, kind = call("IsInInstance")
	if not ok then return nil, nil end
	inside = readBoolean(inside)
	if inside == nil then return nil, nil end
	return inside, readString(kind)
end

function Compat.GetZoneText()
	local ok, zone = call("GetZoneText")
	zone = ok and readString(zone) or nil
	if zone == nil then
		local realOk, real = call("GetRealZoneText")
		zone = realOk and readString(real) or nil
	end
	local subOk, sub = call("GetSubZoneText")
	sub = subOk and readString(sub) or nil
	return zone, sub
end

function Compat.GetBindLocation()
	local ok, location = call("GetBindLocation")
	if not ok then return nil end
	return readString(location)
end

function Compat.GetAreaName(areaId)
	if not isId(areaId) then return nil end
	local ok, name = call("C_Map.GetAreaInfo", areaId)
	if not ok then return nil end
	return readString(name)
end

function Compat.GetItemCount(itemId, includeBank)
	if not isId(itemId) then return nil end
	local ok, count = call("C_Item.GetItemCount", itemId, includeBank == true)
	if not ok then return nil end
	return readInteger(count, 0)
end

---------------------------------------------------------------------------
-- Maps and positions
---------------------------------------------------------------------------

-- A map record with checked fields, or nil: { mapID, name, mapType, parentMapID }.
local function mapInfo(uiMapId)
	if not isId(uiMapId) then return nil end
	local ok, info = call("C_Map.GetMapInfo", uiMapId)
	if not ok or IsSecret(info) or type(info) ~= "table" then return nil end
	return {
		mapID = readInteger(info.mapID, 1),
		name = readString(info.name),
		mapType = readInteger(info.mapType, 0),
		parentMapID = readInteger(info.parentMapID, 0),
	}
end

function Compat.GetMapName(uiMapId)
	local info = mapInfo(uiMapId)
	return info and info.name or nil
end

-- The x, y of a Vector2D-like value, read through GetXY or the x and y fields.
local function readXY(vector)
	if IsSecret(vector) or type(vector) ~= "table" then return nil end
	local x, y
	local getXY = vector.GetXY
	if type(getXY) == "function" then
		local ok, gx, gy = pcall(getXY, vector)
		if ok then x, y = gx, gy end
	end
	if x == nil and y == nil then x, y = vector.x, vector.y end
	x, y = readNumber(x), readNumber(y)
	if x == nil or y == nil then return nil end
	return x, y
end

local function newVector(x, y)
	local ok, vector = call("CreateVector2D", x, y)
	if not ok or IsSecret(vector) or type(vector) ~= "table" then return nil end
	return vector
end

function Compat.GetPlayerMapPosition()
	local map = bestMap("player")
	if not map then return nil end
	local ok, position = call("C_Map.GetPlayerMapPosition", map, "player")
	if not ok then return nil end
	local x, y = readXY(position)
	if x == nil or (x == 0 and y == 0) then return nil end
	return map, x * 100, y * 100
end

function Compat.GetPlayerMapId()
	return bestMap("player")
end

function Compat.MapToWorld(uiMapId, x, y)
	if not isId(uiMapId) then return nil end
	x, y = readNumber(x), readNumber(y)
	if x == nil or y == nil then return nil end
	local vector = newVector(x / 100, y / 100)
	if not vector then return nil end
	local ok, instance, position = call("C_Map.GetWorldPosFromMapPos", uiMapId, vector)
	if not ok then return nil end
	instance = readWorldId(instance)
	local wx, wy = readXY(position)
	if instance == nil or wx == nil then return nil end
	return instance, wx, wy
end

function Compat.WorldToMap(instanceId, wx, wy, uiMapId)
	instanceId = readWorldId(instanceId)
	wx, wy = readNumber(wx), readNumber(wy)
	if instanceId == nil or wx == nil or wy == nil or not isId(uiMapId) then return nil end
	local vector = newVector(wx, wy)
	if not vector then return nil end
	local ok, map, position = call("C_Map.GetMapPosFromWorldPos", instanceId, vector, uiMapId)
	if not ok or readInteger(map, 1) ~= uiMapId then return nil end
	local x, y = readXY(position)
	if x == nil then return nil end
	return x * 100, y * 100
end

-- UnitPosition's first, second and fourth returns exactly as given: first, second, instanceId; or nil when the API
-- is missing, raised, or any of the three is secret or not a number (the instance, an integer from 0). It holds no
-- axis meaning (see WorldAxisOrder), so it is for telling whether the player moved. A hot-path reader: it builds no
-- table. The third return is never read.
function Compat.PlayerSpot()
	local read = clientFunction("UnitPosition")
	if not read then return nil end
	local ok, first, second, _, instance = pcall(read, "player")
	if not ok then return nil end
	first, second, instance = plainNumber(first), plainNumber(second), plainNumber(instance)
	if first == nil or second == nil or instance == nil then return nil end
	if instance % 1 ~= 0 or instance < 0 or instance >= ID_LIMIT then return nil end
	return first, second, instance
end

-- The order of UnitPosition's first two returns against MapToWorld's wx, wy. UNVERIFIED, no evidence from the client:
-- they may be wx, wy or wy, wx, so the order is read from the client and never assumed.
-- `order` is "xy" (first return = wx, second = wy) or "yx" (first = wy, second = wx) once decided. While it is not,
-- `tried` is the clock of the last attempt (nil when it could not be read), `asks` the asks since that attempt
-- (counted only while there is no clock to measure the wait by) and `started` whether there was an attempt at all.
local axis = { order = nil, tried = nil, asks = 0, started = false }

-- The one place that interprets the evidence: (first, second) are UnitPosition's, (wx, wy) the same spot through
-- MapToWorld. "xy" when first, second land on it, "yx" when second, first do, nil when neither lands within
-- AXIS_FIT yards, or the other order is not at least AXIS_MARGIN yards and AXIS_RATIO times further (a spot near the
-- diagonal, where the two orders give nearly one place, or evidence too weak to tell).
local function judgeAxes(first, second, wx, wy)
	local direct = math.sqrt((first - wx) ^ 2 + (second - wy) ^ 2)
	local swapped = math.sqrt((second - wx) ^ 2 + (first - wy) ^ 2)
	local near, far, order = direct, swapped, "xy"
	if swapped < direct then near, far, order = swapped, direct, "yx" end
	local constants = Compat.CONSTANTS
	if near > constants.AXIS_FIT or far - near < constants.AXIS_MARGIN or far < near * constants.AXIS_RATIO then return nil end
	return order
end

-- The client clock in seconds, or nil when it cannot be read.
local function clock()
	local get = clientFunction("GetTime")
	if not get then return nil end
	local ok, now = pcall(get)
	if not ok then return nil end
	return plainNumber(now)
end

-- One attempt: the unit spot and the map position of the same moment must be in the same instance (the map's
-- world position is in that instance's coordinates) and then judgeAxes decides.
local function calibrateAxes()
	local first, second, instance = Compat.PlayerSpot()
	if first == nil then return nil end
	local map, x, y = Compat.GetPlayerMapPosition()
	if map == nil then return nil end
	local world, wx, wy = Compat.MapToWorld(map, x, y)
	if world == nil or world ~= instance then return nil end
	return judgeAxes(first, second, wx, wy)
end

-- Whether an undecided order is to be tried again now (`now` is the clock, nil when it cannot be read): the first ask
-- always is; then once AXIS_RETRY seconds have passed (a clock that went backwards counts as passed, so it never
-- holds an attempt back for good), or, with no clock reading to measure from, every AXIS_RETRY_ASKS asks.
local function attemptDue(now)
	if not axis.started then return true end
	local tried = axis.tried
	if now ~= nil and tried ~= nil then
		return now < tried or now - tried >= Compat.CONSTANTS.AXIS_RETRY
	end
	axis.asks = axis.asks + 1
	return axis.asks >= Compat.CONSTANTS.AXIS_RETRY_ASKS
end

-- "xy", "yx", or nil while it cannot be told (UnitPosition or the map position unreadable or in another instance,
-- a spot too near the diagonal, a position that fits neither order). The decision is kept for the session
-- (ResetWorldAxisOrder drops it); while there is none, an attempt is made at most every AXIS_RETRY seconds, so a
-- caller that asks every frame builds tables once a second at worst, and nothing is ever guessed. A hot-path reader
-- once decided.
function Compat.WorldAxisOrder()
	local order = axis.order
	if order ~= nil then return order end
	local now = clock()
	if not attemptDue(now) then return nil end
	axis.started, axis.tried, axis.asks = true, now, 0
	axis.order = calibrateAxes()
	return axis.order
end

-- Forgets the decision: the next WorldAxisOrder() reads the client again at once.
function Compat.ResetWorldAxisOrder()
	axis.order, axis.tried, axis.asks, axis.started = nil, nil, 0, false
end

-- A UnitPosition pair (as PlayerSpot gives it) in MapToWorld's order: wx, wy; or nil when the order is not decided
-- (WorldAxisOrder) or either value is not a readable number. Builds no table.
function Compat.UnitToWorld(first, second)
	first, second = plainNumber(first), plainNumber(second)
	if first == nil or second == nil then return nil end
	local order = Compat.WorldAxisOrder()
	if order == "xy" then return first, second end
	if order == "yx" then return second, first end
	return nil
end

-- The player's map position from a UnitPosition reading (PlayerSpot's three values): uiMapId, x, y with x, y in
-- percent like GetPlayerMapPosition, or nil when the order is not decided, the reading is unusable, or the client has
-- no map for the player or answers for another. It builds the client's vectors, so it is not for every frame.
function Compat.SpotToMap(first, second, instance)
	instance = readWorldId(instance)
	if instance == nil then return nil end
	local wx, wy = Compat.UnitToWorld(first, second)
	if wx == nil then return nil end
	local map = bestMap("player")
	if map == nil then return nil end
	local x, y = Compat.WorldToMap(instance, wx, wy, map)
	if x == nil then return nil end
	return map, x, y
end

-- The player's world position: instanceId, wx, wy, source. `source` is
--   "unit": UnitPosition's reading, put in MapToWorld's order by WorldAxisOrder (builds no table);
--   "map":  the map position through MapToWorld, which needs no axis order; used while the order is undecided;
--   "raw":  UnitPosition's first two returns exactly as given, only when the order is undecided and the map position
--           is not readable; the axis order of such a pair is UNVERIFIED and unknown, so a caller that mixes it with
--           MapToWorld coordinates must check `source`.
-- nil when neither UnitPosition nor the map position is readable.
function Compat.GetPlayerWorldPosition()
	local first, second, instance = Compat.PlayerSpot()
	if first ~= nil then
		local order = Compat.WorldAxisOrder()
		if order == "xy" then return instance, first, second, "unit" end
		if order == "yx" then return instance, second, first, "unit" end
	end
	local map, x, y = Compat.GetPlayerMapPosition()
	if map then
		local world, wx, wy = Compat.MapToWorld(map, x, y)
		if world ~= nil then return world, wx, wy, "map" end
	end
	if first ~= nil then return instance, first, second, "raw" end
	return nil
end

-- Enum.UIMapType values (UNVERIFIED): Cosmic 0, World 1, Continent 2, Zone 3.
local CONTINENT_TYPE, ZONE_TYPE = 2, 3

function Compat.GetParentMap(uiMapId)
	local info = isId(uiMapId) and mapInfo(uiMapId)
	local parent = info and info.parentMapID
	if parent and parent ~= 0 and parent ~= uiMapId then return parent end
end

function Compat.GetContinentMap(uiMapId)
	if not isId(uiMapId) then return nil end
	local map = uiMapId
	for _ = 1, 12 do
		local info = mapInfo(map)
		if not info then return nil end
		if info.mapType == CONTINENT_TYPE then return info.mapID or map end
		local parent = info.parentMapID
		if not parent or parent == 0 or parent == map then return nil end
		map = parent
	end
	return nil
end

function Compat.IsWideMap(uiMapId)
	local info = mapInfo(uiMapId)
	if not info or info.mapType == nil then return nil end
	return info.mapType < ZONE_TYPE
end
