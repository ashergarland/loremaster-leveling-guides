-- Loremaster Leveling Guides Engine: per-goal completion rules (PACK_CONTRACT 5.3, 5.4).
-- P.goalState(ctx, step, goal, gi) -> { done, unknown, blocked, manual,
-- optional, inapplicable, passive, have, need }.
--   unknown: the state cannot be read (API missing, secret value); the goal is
--            not done, never skips a step.
--   manual:  only the player's tick completes it.
-- ctx = { guideId, gs (per-guide state), reached, stepKey }.
-- `reached` is true when every earlier step is resolved; only then do
-- location goals latch. All client names UNVERIFIED (see README).

local _, ns = ...
local Api, Compat, Warband = ns.Api, ns.Compat, ns.Warband
local Engine = ns.Engine
local P = Engine.Own
local QS = ns.QuestState
local C = P.C

P.waits = {} -- "<guide>|<step>#<goal>" -> { done = bool }; timers do not survive reload

function P.goalKey(goal, gi)
	if type(goal.key) == "string" and goal.key ~= "" then return goal.key end
	return tostring(gi)
end

function P.tickKey(stepKey, goal, gi)
	return stepKey .. "#" .. P.goalKey(goal, gi)
end

local function sameText(a, b)
	if type(a) ~= "string" or type(b) ~= "string" or Api.IsSecret(a) or Api.IsSecret(b) then return false end
	return a:lower() == b:lower()
end

-- Target place name of an enter / hearth / fly / sethome goal.
local function placeName(goal)
	if goal.area ~= nil then
		local name = Compat.GetAreaName(goal.area)
		if name then return name end
	end
	return goal.location
end

local function latch(ctx, key, hit)
	if ctx.gs.latch[key] then return true end
	if hit and ctx.reached then ctx.gs.latch[key] = true end
	return hit
end

local function near(goal, radius)
	local d = P.distance(goal.map, goal.x, goal.y)
	if d == nil then return nil end
	return d <= radius
end

local function nearAny(goal, radius)
	local result = near(goal, radius)
	if result == true or type(goal.spots) ~= "table" then return result end
	for _, s in ipairs(goal.spots) do
		local d = P.distance(goal.map, s.x, s.y)
		if d ~= nil and d <= (s.r or radius) then return true end
		if d == nil and result == false then result = nil end
	end
	return result
end

-- A world-distance projection across phased maps is not a landing.
function Engine.AtLanding(goal)
	return Compat.GetPlayerMapId() == goal.map and nearAny(goal, goal.r or C.ARRIVE_YARDS) == true
end

local function inPlace(name)
	if type(name) ~= "string" then return nil end
	local zone, sub = Compat.GetZoneText()
	if zone == nil and sub == nil then return nil end
	return sameText(zone, name) or sameText(sub, name)
end

-- The entrance and captain share a map. Latch the approach, never the turn-in.
local BARROW_DENS = { t = "goto", map = 198, x = 52.5, y = 17.3, area = 5032, text = "Hyjal Barrow Dens entrance" }
local function barrowDens(ctx, key, goal, r)
	local on, map = QS.IsOnQuest(goal.quest), Compat.GetPlayerMapId()
	local flying = Compat.IsFlying() or Compat.IsOnTaxi()
	key = key .. ":entrance"
	if ctx.reached and (r.done or on == false or flying or (map and map ~= BARROW_DENS.map)) then
		ctx.gs.latch[key] = nil
	end
	if r.done or on ~= true or r.pendingTurnIn or r.tracker then return end
	local inside = map == BARROW_DENS.map and not flying
		and (inPlace(placeName(BARROW_DENS)) or Engine.AtLanding(BARROW_DENS))
	if latch(ctx, key, inside) then
		r.direction = "In the large chamber, take the ramp down to Captain Saynna Stormrunner."
	else
		r.entrance = BARROW_DENS
		r.direction = "Enter the Hyjal Barrow Dens east of the Ruins of Lar'donir."
	end
end

-- Acherus has two floors on map 124. Object and floor references: Engine/README.md.
local RACK = { t = "complete", map = 124, x = 47.79, y = 27.73, r = 3, text = "Weapon rack" }
local FORGE = { t = "complete", map = 124, x = 47.82, y = 27.42, r = 3, text = "Runeforge" }
local PRISON = { t = "complete", map = 124, x = 48.11, y = 29.60, r = 3, text = "Soul prison" }
local PAD = { t = "goto", map = 124, x = 50.51, y = 33.38, r = 2, text = "Glowing teleporter" }
local HALL = { map = 124, x = 50.15, y = 32.51, r = 8 }
local CAULDRON = { t = "complete", map = 124, x = 57.9, y = 61.8, text = "Empty Cauldron" }
local CHAIN = { t = "complete", map = 124, x = 62.1, y = 60.2, text = "Iron Chain" }

local STORMWIND_PORTAL = { t = "goto", map = 23, x = 83.6, y = 51.1, text = "Portal to Stormwind" }
local ANDUIN = { t = "turnin", quest = 13188, npc = 107574, map = 84, x = 85.9, y = 31.7,
	title = "Where Kings Walk", text = "King Anduin Wrynn" }

local function acherus(ctx, key, goal, r)
	local q = goal.quest
	if q == 13188 then
		if goal.t == "turnin" and not r.done and QS.IsOnQuest(q) == true then
			local map = Compat.GetPlayerMapId()
			r.finisher = ANDUIN
			if map == STORMWIND_PORTAL.map then
				r.entrance = STORMWIND_PORTAL
				r.direction = "Take the Stormwind portal on the platform southeast of Mograine."
			else
				r.interaction = ANDUIN
				r.direction = "Deliver the letter to King Anduin Wrynn in Stormwind Keep."
			end
		end
		return
	end
	if q == 13165 then
		if goal.t == "turnin" and not r.done and QS.IsOnQuest(q) == true and Compat.GetPlayerMapId() == 124 then
			r.direction = "Cast Death Gate and click the portal to Acherus. Report to Highlord Darion Mograine."
		end
		return
	end
	if q ~= 12593 and q ~= 12619 and q ~= 12842 and q ~= 12848 and q ~= 12657
		and q ~= 12733 and q ~= 12698 and q ~= 12716 and q ~= 12727 and q ~= 12754 and q ~= 12801 then return end
	if goal.map ~= 124 then return end
	if q == 12593 and goal.t == "accept" then
		r.direction = "Speak to the Lich King on the balcony."
		return
	end
	local on = QS.IsOnQuest(q)
	if q == 12727 and not r.done and not r.blocked and not r.unknown
		and ((goal.t == "accept" and on == false) or (goal.t == "complete" and on == true)) then
		r.direction = "Stay in Koltira's shield and fight the acolytes. Valroth comes downstairs to you. Kill him and loot his remains."
		return
	end
	key = key .. ":hall"
	if q == 12657 and ctx.reached and (r.done or on == false) then ctx.gs.latch[key] = nil end
	if r.done or on ~= true or r.tracker or Compat.GetPlayerMapId() ~= 124 then return end
	if q == 12619 and goal.t == "complete" then
		local count = Compat.GetItemCount(38607)
		if count == nil then
			r.direction = "Loot a sword from a weapon rack, then use it beside a runeforge."
		elseif count > 0 then
			r.interaction, r.direction = FORGE, "Use the Battle-Worn Sword beside the runeforge."
		else
			r.interaction, r.direction = RACK, "Take a Battle-Worn Sword from the weapon rack along the wall."
		end
	elseif q == 12842 and goal.t == "turnin" and r.pendingTurnIn and QS.ReadyForTurnIn(q) == false then
		r.interaction, r.direction = FORGE, "At the forge, open Runeforging and apply a rune to your weapon."
	elseif q == 12848 and goal.t == "complete" then
		r.interaction, r.direction = PRISON, "Click the skull behind a chained initiate, then defeat them."
	elseif q == 12716 and goal.t == "complete" and r.tasks and not r.unknown then
		local a, b, skulls = r.tasks[1], r.tasks[2], r.tasks[3]
		if #r.tasks ~= 3 or a.need ~= 1 or b.need ~= 1 or skulls.need ~= 10 then return end
		if a.finished == false then
			r.interaction, r.direction = CAULDRON, "Take the Empty Cauldron inside the inn."
		elseif a.finished and b.finished == false then
			r.interaction, r.direction = CHAIN, "Take the Iron Chain at the forge."
		elseif a.finished and b.finished and skulls.finished == false then
			r.direction = "Loot Crusader Skulls from Scarlet Crusaders in New Avalon."
		end
	elseif q == 12801 and goal.t == "complete" then
		r.direction = "Tell Mograine you're ready, then wait for the battle to start. It can take several minutes."
	elseif q == 12754 and goal.t == "complete" then
		r.direction = "When the minimap says Scarlet Overlook, click Makeshift Cover. Wait for the Scarlet Courier, then kill and loot him."
	elseif q == 12698 and goal.t == "complete" then
		r.direction = "Use the Gift on Scarlet Miners. If you keep getting ghosts, bring ghouls to Gothik one at a time."
	elseif q == 12733 and goal.t == "complete" and r.tasks and not r.unknown then
		r.searchTarget = "Death Knight Initiate"
		if r.have == 0 and QS.IsCompleted(12687) == true then
			r.direction = "Right-click a Death Knight Initiate by the tents to duel. None around? Fly up to Acherus and back."
		else
			r.direction = "Right-click a friendly Death Knight Initiate by the tents or north of camp to duel."
		end
	elseif q == 12657 and goal.t == "turnin" and not r.pendingTurnIn then
		local ok, _, _, z, instance = Api.Call("UnitPosition", "player")
		local height = ok and Compat.Read.id(instance) == 609 and Compat.Read.number(z)
		local downstairs
		if height and height > 360 and height < 440 then
			downstairs = height < 400
			if not downstairs and ctx.reached then ctx.gs.latch[key] = nil end
		else
			downstairs = Engine.AtLanding(HALL) or Engine.AtLanding(goal)
		end
		if latch(ctx, key, downstairs) then
			r.direction = "Speak to Highlord Darion Mograine in the Hall of Command."
		else
			r.entrance, r.direction = PAD, "Stand on the glowing purple teleporter behind the Lich King."
		end
	end
end

local MEGS = { t = "turnin", quest = 90869, npc = 34874, map = 194, x = 58.3, y = 76.4,
	title = "It's All in the Image", text = "Megs Dreadshredder" }

-- Match named personal tasks, not DB2 indices or the first area pin.
local function stop(text, x, y, note)
	return { t = "complete", map = 194, x = x, y = y, text = text, note = note }
end

local KEZAN = {
	[14071] = {
		stop("Izzy", 58, 85.9, "Drive the Hot Rod to Izzy by the pool."),
		stop("Gobber", 60.4, 49.3, "Drive the Hot Rod to Gobber at the highway junction."),
		stop("Ace", 47.8, 38.1, "Drive the Hot Rod to Ace at the gas station."),
	},
	[14070] = {
		stop("Bruno", 45.3, 74.8, "Beat down Bruno Flameretardant."),
		stop("Frankie", 36.8, 70, "Beat down Frankie Gearslipper."),
		stop("Jack the Hammer", 35.1, 77.9, "Beat down Jack the Hammer."),
		stop("Sudsy", 41.7, 81.9, "Beat down Sudsy Magee."),
	},
	[14109] = {
		stop("Hip New Outfit", 37.7, 55.5, "Buy the Hip New Outfit from Szabo."),
		stop("Shiny Bling", 34.8, 45.8, "Buy Shiny Bling from Gappy Silvertooth."),
		stop("Cool Shades", 40.3, 45.8, "Buy Cool Shades from Missa Spekkies."),
	},
	[14123] = {
		stop("Falcon", 16.1, 46, "Pick up Maldy's Falcon."),
		stop("Goblin Lisa", 12.8, 35.2, "Pick up The Goblin Lisa."),
		stop("Ultimate Bomb", 20, 30.8, "Pick up The Ultimate Bomb."),
	},
}

local function kezan(goal, r)
	local q = goal.quest
	if r.done or goal.map ~= 194 or QS.IsOnQuest(q) ~= true or Compat.GetPlayerMapId() ~= 194 then return end
	if q == 90869 and goal.t == "turnin" and not goal.npc and not goal.object and QS.ReadyForTurnIn(q) == true then
		r.finisher, r.interaction = MEGS, MEGS
		return
	end
	if goal.t ~= "complete" or not KEZAN[q] then return end
	for _, point in ipairs(KEZAN[q]) do
		for _, task in ipairs(r.tasks or {}) do
			if task.finished == false and task.need == 1 and task.text
				and task.text:find("%f[%a]" .. point.text .. "%f[%A]") then
				r.interaction, r.direction = point, point.note
				r.objective, r.objectiveIndex = task.text, task.objectiveIndex
				r.have, r.need = task.have, task.need
				return
			end
		end
	end
	r.liveOnly = true
	if q == 14071 and r.objective and r.objective:find("Keys to the Hot Rod", 1, true) then
		r.direction = "Use the Keys to the Hot Rod."
	end
end

local function questObjective(goal, r)
	local q, oi = goal.quest, goal.oi
	if QS.IsCompleted(q) == true or QS.IsComplete(q) == true or QS.ReadyForTurnIn(q) == true then
		r.done = true
		return
	end
	local on = QS.IsOnQuest(q)
	local list = on == true and QS.Objectives(q) or nil
	local o = list and list[oi]
	if o then
		if o.finished == true then r.done = true end
		if type(o.have) == "number" and type(o.need) == "number" and not Api.IsSecret(o.have) and not Api.IsSecret(o.need) then
			r.have, r.need = o.have, o.need
			if o.have >= o.need and o.need > 0 then r.done = true end
		end
		return
	end
	if on == true then
		r.unknown = true -- in the log, objectives unreadable
	elseif on == nil or QS.IsCompleted(q) == nil then
		r.unknown = true
	end
end

-- The offline library sometimes has only pickup and turn-in data. Present
-- a live unfinished task instead of sending the player back to the giver.
local function liveObjective(step, goal, r)
	local q = goal.quest
	if r.done or r.inapplicable or QS.IsOnQuest(q) ~= true then return end
	local ready = QS.ReadyForTurnIn(q)
	if ready == true then
		if goal.t == "turnin" then
			r.tracker = Compat.QuestTrackerTurnIn(q)
			if r.tracker == false and not goal.map then r.direction = Compat.NextQuestWaypointText(q) end
		end
		return
	end
	-- A log snapshot can be empty or fully checked before the hand-in is ready.
	if goal.t == "turnin" then
		r.pendingTurnIn = true
		if ready == nil then r.unknown = true end
	end
	if QS.IsComplete(q) == true then return end
	local indexed = {}
	if goal.t == "turnin" then
		for _, g in ipairs(step.goals) do
			if g.quest == q then
				if g.t == "complete" then return end
				if g.oi then indexed[g.oi] = true end
			end
		end
	end
	local list, tasks, first, pending = QS.Objectives(q), {}, nil, 0
	local fallback = string.format(C.TEXT.complete, goal.title or P.name("quest", q) or C.TEXT.something)
	if not list then r.unknown = true end
	for i, o in ipairs(list or {}) do
		if not indexed[i] then
			o.objectiveIndex = i
			tasks[#tasks + 1] = o
			if not o.text then r.missingTaskLabel = fallback end
			if o.finished ~= true then
				pending = pending + 1
				first = first or o
			end
		end
	end
	if not first and list and next(indexed) then return end
	r.direction = Compat.NextQuestWaypointText(q)
	if q == 14021 and goal.t == "complete" and ready == false then
		r.direction = "If your Frightened Miner dies, ask Foreman Dampwick for another."
	elseif q == 24744 and goal.t == "complete" and goal.map == 174 and ready == false and not r.unknown
		and first and #tasks == 1 and first.type == "item" and first.text and first.finished == false
		and first.have == 0 and first.need == 1 then
		r.searchTarget = "Mechachicken"
		r.direction = "Kill Mechachicken, then pick up the egg."
	end
	if first then
		r.tasks, r.multiple = tasks, #list > 1
		r.objective = first.text or fallback
		if first.finished == nil then r.unknown = true end
		if first.have and first.need then r.have, r.need = first.have, first.need end
		-- Quest-wide coordinates do not identify a log row, even when the
		-- direction happens to match its text. Keep counts on the rows.
		if pending > 1 then r.questWideLabel = r.direction or fallback end
	elseif goal.t == "turnin" and (not list or r.direction) then
		r.objective = fallback
	end
	-- Empty log snapshots are neither an extra hunt nor proof of readiness.
	-- A live quest waypoint may still give a useful direction.
	if goal.t == "turnin" and not r.objective then r.questWideLabel = fallback end
end

local function waitState(ctx, key, goal, r)
	local w = P.waits[ctx.guideId .. "|" .. key]
	if w and w.done then r.done = true return end
	if not Api.Has("C_Timer.After") or type(goal.seconds) ~= "number" then
		r.manual, r.unknown = true, true
	end
end

local function simple(goal, t, r)
	if t == "accept" then
		local on, comp = QS.IsOnQuest(goal.quest), QS.IsCompleted(goal.quest)
		if on == true or comp == true or QS.ReadyForTurnIn(goal.quest) == true then r.done = true return end
		if on == nil or comp == nil then r.unknown = true end
		local access = Engine.EvalRequires(goal.requires)
		if access == false then r.blocked = true elseif access == nil then r.unknown = true end
	elseif t == "turnin" then
		local comp = QS.IsCompleted(goal.quest)
		if comp == true then r.done = true elseif comp == nil then r.unknown = true end
	elseif t == "complete" then
		local q = goal.quest
		local a, b, c = QS.IsComplete(q), QS.ReadyForTurnIn(q), QS.IsCompleted(q)
		if a == true or b == true or c == true then r.done = true
		elseif a == nil or b == nil or c == nil then r.unknown = true end
	elseif t == "level" then
		local level = QS.Level()
		if level == nil or type(goal.level) ~= "number" then r.unknown = true
		elseif level >= goal.level then r.done = true end
	elseif t == "achieve" then
		r.passive = true
		r.accountCredit = Warband and Warband.Credited({ achievementId = goal.achievement, criteriaId = goal.criteriaId }, "account")
		r.unknown = r.accountCredit == nil
	else
		return false
	end
	return true
end

local function located(ctx, key, goal, t, r)
	local hit
	if t == "goto" or t == "die" then
		hit = nearAny(goal, t == "die" and C.DEATH_YARDS or goal.r or C.ARRIVE_YARDS)
		if goal.area ~= nil and hit ~= true then hit = inPlace(placeName(goal)) or hit end
	elseif t == "sethome" then
		local bind = Compat.GetBindLocation()
		local name = placeName(goal)
		if bind == nil then
			r.manual = true
			hit = nil
		else
			hit = name ~= nil and sameText(bind, name)
		end
	else
		hit = inPlace(placeName(goal))
	end
	if latch(ctx, key, hit == true) then r.done = true elseif hit == nil then r.unknown = true end
end

local KRAKEN_DOCK = { t = "goto", map = 84, x = 18.6, y = 26.2, text = "Stormwind Harbor: the Kraken" }
local OUTLAND_INTRO = {
	Alliance = { quest = 60120, mage = "Honor Hold Mage", location = "the Wizard's Sanctum in Stormwind's Mage District", city = "Stormwind" },
	Horde = { quest = 60123, mage = "Thrallmar Mage", location = "Pathfinder's Den, the Orgrimmar portal room", city = "Orgrimmar" },
}

local function outlandTrip(ctx, key, goal, chromie, intro, r)
	-- The portal objective and the landing can arrive in separate updates.
	r.done = latch(ctx, key, Compat.GetPlayerMapId() == goal.map)
	if r.done then return end

	local quest = intro.quest
	local cue = { quest = quest }
	r.travelCue, r.liveOnly = cue, true
	local on, completed = QS.IsOnQuest(quest), QS.IsCompleted(quest)
	local objectives = on == true and QS.Objectives(quest)
	local mage = objectives and objectives[1]
	if completed == true or (mage and mage.finished == true) then
		cue.title = "Go through the Dark Portal"
		cue.map = on == true and 17 or nil
		r.direction = "Cross the Dark Portal in the Blasted Lands to Outland, not Draenor."
	elseif on == false and completed == false then
		cue.title = "Accept Burning Crusade: To Outland!"
		r.entrance = { t = "goto", map = chromie.map, x = chromie.x, y = chromie.y, text = cue.title }
		r.direction = "Accept the quest from Chromie at the " .. intro.city .. " Embassy."
	elseif mage and mage.finished == false then
		cue.title, cue.map = "Talk to the " .. intro.mage, chromie.map
		r.direction = "Find the " .. intro.mage .. " in " .. intro.location .. "."
	else
		cue.title = "Follow Burning Crusade: To Outland!"
		r.direction = "Check your quest log. Speak to the " .. intro.mage .. " in " .. intro.location .. ", then follow the quest to Outland."
	end
end

local function northrendOffer()
	local ok, count = Api.Call("GetNumAutoQuestPopUps")
	count = ok and Compat.Read.integer(count, 0)
	if not count then return false end
	for i = 1, count do
		local read, id, kind = Api.Call("GetAutoQuestPopUp", i)
		if read and Compat.Read.id(id) == 60096 and not Api.IsSecret(kind) and kind == "OFFER" then
			return QS.IsCompleted(60096) ~= true
		end
	end
	return false
end

function P.goalState(ctx, step, goal, gi)
	if type(goal) ~= "table" then return { inapplicable = true } end
	local r = { optional = goal.optional == true }
	if goal.only and Engine.Matches(goal.only) == false then r.inapplicable = true return r end
	local t, key = goal.t, P.tickKey(ctx.stepKey, goal, gi)
	if t == "die" and P.setting(C.SETTING_DEATHSKIP, false) ~= true then r.inapplicable = true return r end
	local ticked = ctx.gs.ticks[key] == true
	if t == "note" then r.passive, r.done = true, true return r end
	local trip, startsAtChromie
	local guide = ctx.guide or P.guide
	if t == "goto" and ns.Catalog and ns.Catalog.IsChromieTrip then
		trip, startsAtChromie = ns.Catalog.IsChromieTrip(guide)
	end
	if trip then
		local gate = ns.Catalog.ChromieGate({ expansion = guide.expansion })
		local campaign = guide.expansion ~= "cataclysm"
		if campaign and ns.Catalog.ExilesReachInProgress() ~= false then
			r.blocked = true
			return r
		end
		if startsAtChromie and step == guide.steps[1] then
			r.done = gate.active == true
			if not r.done and (gate.state ~= true or gate.reason == "wrong") then r.blocked = true end
			return r
		elseif not gate.active then
			r.blocked = true
			return r
		elseif startsAtChromie and guide.expansion == "burning-crusade" and OUTLAND_INTRO[guide.faction]
			and step == guide.steps[2] and goal.map == 100 then
			outlandTrip(ctx, key, goal, guide.steps[1].goals[1], OUTLAND_INTRO[guide.faction], r)
			return r
		elseif campaign and step == guide.steps[#guide.steps] then
			r.done = ctx.reached and Engine.AtLanding(goal)
			if not r.done and guide.expansion == "wrath-of-the-lich-king" and guide.faction == "Alliance"
				and goal.map == 114 and Compat.GetPlayerMapId() == KRAKEN_DOCK.map then
				r.entrance = KRAKEN_DOCK
				r.direction = northrendOffer()
					and "Accept To Northrend! from your tracker, then board the Kraken at Stormwind Harbor's northernmost dock."
					or "Board the Kraken at Stormwind Harbor's northernmost dock for Valiance Keep."
			end
			return r
		end
	end
	if C.MANUAL[t] then
		r.manual, r.done = true, ticked
		return r
	end
	if simple(goal, t, r) then
		if t == "turnin" or t == "complete" then liveObjective(step, goal, r) end
		if step.connector then acherus(ctx, key, goal, r) end
		if step.connector and (KEZAN[goal.quest] or goal.quest == 90869) then kezan(goal, r) end
		if t == "turnin" and goal.quest == 25324 and goal.npc == 40139 and goal.map == BARROW_DENS.map then
			barrowDens(ctx, key, goal, r)
		end
	elseif C.OBJECTIVE[t] then
		if goal.quest and goal.oi then
			questObjective(goal, r)
		elseif t == "collect" and goal.item and type(goal.count) == "number" then
			local n = Compat.GetItemCount(goal.item)
			if n == nil then r.unknown, r.manual = true, true
			else
				r.have, r.need = n, goal.count
				if n >= goal.count then r.done = true end
			end
		else
			r.manual = true
		end
	elseif C.LATCHED[t] or t == "die" then
		if t == "cast" then
			if ctx.gs.latch[key] then r.done = true end
		else
			located(ctx, key, goal, t, r)
		end
	elseif t == "wait" then
		waitState(ctx, key, goal, r)
	else
		r.unknown, r.manual = true, true
	end
	-- Old saves may contain ticks on API-backed goals. Only an explicitly
	-- manual action (e.g. a boat ride) can be confirmed by the player.
	if r.manual and ticked then r.done = true end
	if r.done then r.unknown, r.blocked = nil, nil end
	return r
end

-- A cast goal latches from the client event (a player cast, any spell id the
-- goal names). Called by Events.lua.
function P.noteCast(spellId)
	local guide, store = P.guide, P.guide and P.gstate(P.guideId)
	if not guide or type(spellId) ~= "number" or Api.IsSecret(spellId) then return end
	for _, step in ipairs(guide.steps or {}) do
		for gi, goal in ipairs(step.goals or {}) do
			if goal.t == "cast" and goal.spell == spellId and step.key == P.liveKey then
				store.latch[P.tickKey(step.key, goal, gi)] = true
			end
		end
	end
	P.invalidate()
end
