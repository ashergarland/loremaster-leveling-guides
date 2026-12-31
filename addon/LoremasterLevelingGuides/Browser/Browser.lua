local _, ns = ...

local Browser = ns.NewModule("Browser")
ns.Browser = Browser

local TITLE_HEIGHT = 48
local CONTENT_TOP = TITLE_HEIGHT + 40 -- tabs and spacing
local BODY_TOP = CONTENT_TOP + 98 -- summary and gap
Browser.CONSTANTS = {
	FRAME = "LLGBrowser", COMMAND = "browse", WIDTH = 768, HEIGHT = CONTENT_TOP + 436 + 12,
	LIST = 280, ROWS = 9, ROW = 28,
	PALETTE = {
		bg = { 0.06, 0.06, 0.08, 0.94 }, panel = { 0.14, 0.14, 0.17, 0.95 }, panelAlt = { 0.22, 0.30, 0.42, 0.95 },
		text = { 0.92, 0.92, 0.92, 1 }, textDim = { 0.65, 0.65, 0.7, 1 }, accent = { 0.35, 0.65, 0.95, 1 },
	},
}
local K = Browser.CONSTANTS
local aliases = { home = "current", current = "current", routes = "routes", guides = "achievements", achievements = "achievements" }
local view = { tab = "current", query = "", scroll = 0, regionSelections = {} }
local frame, index, welcomePending
local oldWorldContinents = { [12] = "Kalimdor", [13] = "Eastern Kingdoms" }
local campaignArt = { ["old-world"] = "Browser/old-world", ["five-zones"] = "Browser/cataclysm" }

local function lookup(kind, id)
	return id ~= nil and ns.Catalog and ns.Catalog.Get(kind, id) or nil
end

local function title(record)
	return record and (record.title or record.name or record.id)
end

local function currentGuide()
	return ns.Coordinator and ns.Coordinator.Current() or {}
end

local function progressText(p, unit)
	if not p or not p.total or p.total == 0 then return "Progress unavailable" end
	if p.state == "unknown" then return "Progress unknown" end
	return ("%d of %d %s complete"):format(p.done, p.total, unit)
end

local function knownProgress(p)
	return p and p.total > 0 and p.state ~= "unknown"
end

local function coverageNote(badge)
	if badge == "draft" then return "This guide has not been fully verified in Retail." end
	if badge == "unmapped" then return "Not all requirements are mapped for this guide." end
end

local function zoneKey(expansion, map)
	return (expansion or "") .. ":" .. tostring(map or 0)
end

-- A campaign can change branches as the character makes quest choices.
-- Reuse the expensive tree only while Catalog still selects the same paths.
local function campaignPaths(c, faction)
	local paths, cached = {}, index and index.faction == faction
	for _, card in ipairs(c.CONSTANTS.CARDS) do
		local path = c.Campaign(card.id, faction)
		paths[card.id] = path
		if cached and index.paths[card.id] ~= path then cached = false end
	end
	return paths, cached
end

local function campaignChapter(c, ch)
	if not ch.guideId or not lookup("chapter", ch.id) or not c.Matches(ch.guideId) then return false end
	for _, mode in ipairs(ch.modes or {}) do
		if mode == "loremaster" then return true end
	end
	return false
end

-- Build the navigation from authored scopes, not from every launchable catalog entry.
local function library()
	local c = ns.Catalog
	if not c then return { groups = {}, byKey = {}, zones = {}, chapters = {} } end
	local faction = c.Player().faction
	local paths, cached = campaignPaths(c, faction)
	if cached then return index end
	local data = { groups = {}, byKey = {}, zones = {}, chapters = {}, paths = paths, faction = faction }
	local tree = c.Tree({ faction = faction })
	local achievements, parents, geographic, byStory, continentGroups = {}, {}, {}, {}, {}
	local function group(key, label, expansion)
		if not data.byKey[key] then
			local g = { id = key, label = label, expansion = expansion, zones = {} }
			data.byKey[key] = g
			data.groups[#data.groups + 1] = g
		end
		return data.byKey[key]
	end
	local function zone(exp, map, name)
		local key = zoneKey(exp, map)
		if not data.zones[key] then
			data.zones[key] = { key = key, expansion = exp, map = map, label = name, chapters = {} }
		end
		return data.zones[key]
	end
	-- Only the selected itinerary owns an expansion. Other routes may be
	-- sections, alternate entrances, or variants with the very same achievement.
	local regional, campaigns, partners = {}, {}, {}
	for _, route in ipairs(tree.routes) do
		if route.mode == "loremaster" then
			if not route.expansion or route.expansion == "cataclysm" then
				regional[#regional + 1] = route
			else
				campaigns[route.expansion] = campaigns[route.expansion] or {}
				partners[route.id] = route
			end
		end
	end
	for _, card in ipairs(c.CONSTANTS.CARDS) do
		local path = paths[card.id]
		local stem = path and path.routeId:match("^(route:.+)%-leveling$")
		local route = stem and partners[stem .. "-loremaster"]
		local finish = route and route.endCondition
		if path or faction == "Neutral" then campaigns[card.id] = campaigns[card.id] or {} end
		if finish and finish.type == "achievement" and finish.value and route.expansion == card.id then
			local aid = finish.value
			local ach = lookup("achievement", aid)
			local label = ach and (ach.title or ach.name) or ns.Names and ns.Names.Lookup("achievement", aid)
			local region = label and label:gsub("^Loremaster of ", ""):gsub("^the ", "") or card.title
			local g = group("e:" .. card.id, region, card.id)
			g.expansionTitle = card.title
			g.whole = { key = "a:" .. aid, id = aid, label = label or ("Loremaster: " .. card.title), route = route, whole = true }
			for _, ref in ipairs(route.guides) do
				if path.guides[ref.guide] then campaigns[card.id][ref.guide] = g end
			end
		end
	end
	for _, exp in ipairs(tree.expansions) do
		geographic[exp.id] = exp.title
		local members = campaigns[exp.id]
		for _, z in ipairs(exp.zones) do
			if members then
				for _, ch in ipairs(z.chapters) do
					local g = members[ch.guideId]
					if g and z.id and campaignChapter(c, ch) then
						local node = zone(exp.id, z.id, z.title)
						node.group, node.orderRoute = g, g.whole.route
						node.chapters[#node.chapters + 1] = ch
						data.chapters[ch.guideId] = node
						members[ch.guideId] = nil
					end
				end
			else
				local node = zone(exp.id, z.id, z.title)
				node.chapters = z.chapters
				local record = lookup("zone", z.id)
				if record and record.storyAchievementId then
					node.storyAchievementId = record.storyAchievementId
					byStory[zoneKey(exp.id, record.storyAchievementId)] = node
				end
				for _, ch in ipairs(z.chapters) do if ch.guideId then data.chapters[ch.guideId] = node end end
			end
		end
	end
	for _, route in ipairs(regional) do
		local finish = route.endCondition
		local aid = finish and finish.type == "achievement" and finish.value
		if aid and (not achievements[aid] or route.faction == faction and achievements[aid].faction ~= faction) then
			achievements[aid] = route
		end
		local map = route.entry and route.entry.kind == "zone" and route.entry.map
		if map and not aid then
			local node = zone(route.expansion, map, title(route))
			local existing = node.route
			if not existing or (route.faction == faction and existing.faction ~= faction) then
				node.route = route
			end
		end
	end
	local ordered = {}
	for aid in pairs(achievements) do ordered[#ordered + 1] = aid end
	table.sort(ordered)
	for _, aid in ipairs(ordered) do
		local route, ach = achievements[aid], lookup("achievement", aid)
		local children = {}
		for _, criterion in ipairs(ach and ach.criteria or {}) do
			if criterion.type == 8 and criterion.assetId and criterion.assetId ~= aid then children[#children + 1] = criterion.assetId end
		end
		if #children > 0 then
			local exp = route.expansion
			local label = (title(ach) or title(route)):gsub("^Loremaster of ", "")
			local g = group("a:" .. aid, label, exp)
			g.whole = { key = "a:" .. aid, id = aid, label = title(ach) or title(route), route = route, whole = true }
			for _, child in ipairs(children) do
				local key = zoneKey(exp, child)
				parents[key] = parents[key] or g
			end
			if exp == "cataclysm" then
				for map, name in pairs(oldWorldContinents) do
					if label == name then continentGroups[map] = g end
				end
			end
		end
	end
	for _, aid in ipairs(ordered) do
		local route = achievements[aid]
		if not data.byKey["a:" .. aid] then
			local map = route.entry and route.entry.kind == "zone" and route.entry.map
			local ach = lookup("achievement", aid)
			-- A route can enter through a neighboring map (e.g. Tanaris to Uldum).
			local node = byStory[zoneKey(route.expansion, aid)]
			if not node then
				for _, ref in ipairs(route.guides or {}) do
					local candidate = data.chapters[ref.guide]
					if candidate and candidate.expansion == route.expansion then node = candidate break end
				end
			end
			node = node or (map and zone(route.expansion, map, title(ach) or title(route)))
			if node then
				node.group = parents[zoneKey(route.expansion, aid)]
				node.id, node.route = aid, route
			end
		end
	end
	for _, node in pairs(data.zones) do
		local exp = node.expansion or ""
		local g = node.group or parents[zoneKey(exp, node.storyAchievementId)]
		if not g then
			if exp == "cataclysm" then
				-- The timeline also contains revamped Old World zones, not just the five achievement zones.
				local continent = node.map and ns.Compat and ns.Compat.GetContinentMap(node.map)
				g = continentGroups[continent] or (oldWorldContinents[continent]
					and group("m:" .. continent, oldWorldContinents[continent], exp))
				g = g or group("e:cataclysm", "Other Old World zones", exp)
			else
				g = group("e:" .. exp, geographic[exp] or "Other regions", exp)
			end
		end
		node.group = g
		g.zones[#g.zones + 1] = node
	end
	for _, g in ipairs(data.groups) do
		table.sort(g.zones, function(a, b) return a.label == b.label and a.key < b.key or a.label < b.label end)
	end
	table.sort(data.groups, function(a, b)
		if (a.whole ~= nil) ~= (b.whole ~= nil) then return a.whole ~= nil end
		if a.whole and (a.expansion == "cataclysm") ~= (b.expansion == "cataclysm") then return a.expansion == "cataclysm" end
		return a.label == b.label and a.id < b.id or a.label < b.label
	end)
	index = data
	return data
end

local function browseScope(data)
	if view.regions then return end
	local g = data.byKey[view.region] or data.groups[1]
	local z = data.zones[view.zone]
	return g, z and z.group == g and z or nil
end

local function filterRows(rows, query, questSearch)
	if query == "" then return rows end
	local c, filtered, hits = ns.Catalog, {}, {}
	if not c then return filtered end
	if questSearch then
		for _, hit in ipairs(c.Search(query, { kind = "guide", faction = c.Player().faction })) do hits[hit.id] = true end
	end
	local needle = c.Fold(query)
	for _, r in ipairs(rows) do
		local ach = lookup("achievement", r.achievement)
		local hay = r.label .. (r.quest and (" " .. r.quest) or "") .. (r.expansionTitle and (" " .. r.expansionTitle) or "")
			.. (ach and (" " .. title(ach)) or "") .. (r.achievement and (" " .. r.achievement) or "")
		if (r.guideId and hits[r.guideId]) or c.Fold(hay):find(needle, 1, true) then filtered[#filtered + 1] = r end
	end
	return filtered
end

local function activeInfo(current)
	local c, co, e = ns.Catalog, ns.Coordinator, ns.Engine
	local liveId = e and e.GetGuideId and e.GetGuideId()
	local finished = liveId and e.IsFinished and e.IsFinished()
	local running = not current.waiting and ((liveId and not finished and (not current.guideId or liveId == current.guideId))
		or (current.starterActive and current.starter))
	local guide = lookup("guide", current.guideId or (current.parked and current.targetId) or (not finished and liveId))
	local route = lookup("route", current.routeId)
	local saved = current.journey
	local following = running and saved and current.activeMode == "leveling" and current.matchesBookmark
	local hasCurrent = guide or current.guideId or current.routeId or current.storyTitle or current.starter
	local separate = hasCurrent and saved and not current.matchesBookmark
	local info = {
		guide = guide, guideId = current.guideId or (guide and guide.id), route = route,
		running = running, finished = finished, separate = separate,
		leveling = current.activeMode == "leveling", hasCurrent = hasCurrent,
		caption = current.activeMode == "leveling" and "Leveling guide" or current.routeId and "Loremaster guide" or "Current guide",
		title = title(guide) or current.storyTitle or title(route) or (current.starter and current.starter.title),
	}
	if co and (running or hasCurrent or saved) then
		local returning = separate and (running or current.parked)
		local which = (following or returning or (saved and not hasCurrent)) and "leveling" or "current"
		local pick = co.PreviewResume(which)
		local resumeGuide = lookup("guide", pick.guideId)
		local nextGuide = lookup("guide", pick.nextGuideId)
		if running or returning then
			if returning then info.resume = "Return to Leveling Guide" end
			if running and pick.guideId == info.guideId and nextGuide then info.successor = title(nextGuide) end
		elseif hasCurrent or saved then
			info.resume = which == "leveling" and "Resume Leveling Guide"
				or info.leveling and "Resume Leveling Guide" or "Resume Guide"
			info.title = hasCurrent and (title(resumeGuide) or info.title)
				or title(resumeGuide) or current.journeyTitle or title(saved and lookup("route", saved.routeId))
			if not info.guide and resumeGuide then info.guide, info.guideId = resumeGuide, pick.guideId end
			info.successor = nextGuide and title(nextGuide)
		end
		if info.resume then
			info.which = which
			info.resumeDetail = title(resumeGuide) or (pick.starter and pick.starter.title) or pick.reason
			if info.resume == "Return to Leveling Guide" and resumeGuide and nextGuide then
				info.resumeDetail = info.resumeDetail .. "  |  Next: " .. title(nextGuide)
			end
		end
	end
	info.zone = c and info.guideId and library().chapters[info.guideId]
	if running and liveId and e.GetLiveStep and e.GetStepView then
		local stepIndex = e.GetLiveStep()
		local step = stepIndex and e.GetStepView(stepIndex)
		if step then
			for i, goal in ipairs(step.goals) do
				if not (goal.done or goal.inapplicable or goal.optional) then
					local guide = e.GetGuide and e.GetGuide()
					local def = guide and guide.steps[stepIndex].goals[i]
					local qs = ns.QuestState
					local ready = goal.t == "turnin" and not goal.unknown and not goal.blocked
						and def and def.quest and qs and qs.ReadyForTurnIn and qs.ReadyForTurnIn(def.quest) == true
					info.next = ready and "Ready to turn in" or "Current step"
					info.instruction = goal.text
					if goal.unknown or goal.blocked then
						info.next, info.instruction = "Check your quest log", step.note or goal.text
					end
					break
				end
			end
			info.instruction = info.instruction or step.title
		end
	elseif running and current.starter then
		info.next = current.starter.travel and current.starter.title or "Starter experience"
		info.instruction = current.starter.text
	end
	return info
end

local function storyAchievement(story)
	if not story or not ns.Catalog then return end
	local data = library()
	local key = "e:" .. story
	if story == "old-world" then
		if data.faction == "Horde" then key = "a:1678"
		elseif data.faction == "Alliance" then key = "a:1676"
		else return end
	elseif story == "five-zones" then key = "a:" .. ns.Catalog.CONSTANTS.ROOT_ACHIEVEMENT end
	local group = data.byKey[key]
	return group and group.whole and group.whole.id
end

local function achievementStatus(id)
	local w = ns.Warband
	if not id or not w then return end
	local earned, done, total
	if w.DisplayProgress then earned, done, total = w.DisplayProgress(id) end
	if earned == nil and w.AchievementCompleted then earned = w.AchievementCompleted(id) end
	if earned then return "Earned", true end
	if total then return ("%d/%d"):format(done, total), false end
	if earned == false then return "Not earned", false end
end

local function zoneRow(z)
	local status, earned = achievementStatus(z.id)
	local route = z.route
	return { kind = z.whole and "achievement" or "zone", key = z.key, id = z.id or z.key,
		label = z.label, zone = z, achievement = z.id, routeId = route and route.id, mode = route and route.mode,
		status = status or z.whole and "Whole" or nil, credit = status, earned = earned }
end

local function chapterRows(z, route, activeId)
	local c, rows, rank = ns.Catalog, {}, {}
	route = route or z.orderRoute
	for i, ref in ipairs(route and route.guides or {}) do rank[ref.guide] = rank[ref.guide] or i end
	for i, ch in ipairs(z.chapters) do
		local ind = ch.guideId and c.Indicators(ch.guideId)
		local p = ind and ind.completion
		local status = knownProgress(p) and ("%d/%d"):format(p.done, p.total)
			or p and p.total > 0 and "Unknown" or "Unavailable"
		local badge = c.Badge(ch.coverage)
		rows[#rows + 1] = { kind = "chapter", key = ch.id, id = ch.id, label = ch.title,
			guideId = ch.guideId, zone = z, ind = ind, badge = badge, coverage = ch.coverage,
			status = status, active = activeId ~= nil and activeId == ch.guideId,
			complete = not not (knownProgress(p) and p.state == "complete"),
			order = rank[ch.guideId] or (#(route and route.guides or {}) + i) }
	end
	table.sort(rows, function(a, b) return a.order < b.order end)
	for i, r in ipairs(rows) do r.number, r.total = i, #rows end
	return filterRows(rows, view.query, true)
end

local function itineraryRows(info)
	local c, co, rows = ns.Catalog, ns.Coordinator, {}
	local zones = library().chapters
	for i, ref in ipairs(info.route.guides or {}) do
		local id = ref.guide
		local def = lookup("guide", id)
		if def then
			local ind = c.Indicators(id)
			local p = ind and ind.completion
			local state = co.IsDone(id)
			rows[#rows + 1] = { kind = "chapter", key = id, guideId = id,
				label = title(def), number = i, total = #info.route.guides,
				zone = zones[id], coverage = def.coverage, badge = c.Badge(def.coverage), ind = ind,
				active = info.running and id == info.guideId,
				complete = state == "finished",
				status = state == "skipped" and "Skipped" or knownProgress(p) and ("%d/%d"):format(p.done, p.total)
					or state == "finished" and "Done" or p and p.total > 0 and "Unknown" or nil }
		end
	end
	return filterRows(rows, view.query, true)
end

function Browser.Rows(info)
	if view.tab == "routes" then return {} end
	if view.steps then
		local co = ns.Coordinator
		local rows = co and co.PreviewSteps and co.PreviewSteps(view.steps.guideId) or {}
		for _, row in ipairs(rows) do row.kind = "step" end
		return filterRows(rows, view.query)
	end
	if view.tab == "current" then
		info = info or activeInfo(currentGuide())
		if info.route then return itineraryRows(info) end
		local z = info.zone
		if not z then
			local def, c = info.guide, ns.Catalog
			if not def then return {} end
			local ind = c.Indicators(info.guideId)
			local p = ind and ind.completion
			return filterRows({ { kind = "chapter", key = info.guideId, guideId = info.guideId, label = title(def),
				number = 1, total = 1, active = info.running, ind = ind, badge = c.Badge(def.coverage),
				status = knownProgress(p) and ("%d/%d"):format(p.done, p.total),
				complete = knownProgress(p) and p.state == "complete" } }, view.query, true)
		end
		local rows = chapterRows(z, info.route or z.route, info.running and info.guideId)
		if z.route and view.query == "" then table.insert(rows, 1, zoneRow(z)) end
		return rows
	end
	local data = library()
	if view.regions then
		local rows = {}
		for _, g in ipairs(data.groups) do
			local credit = achievementStatus(g.whole and g.whole.id)
			rows[#rows + 1] = { kind = "region", key = g.id, label = g.label, expansionTitle = g.expansionTitle,
				status = credit or ">", credit = credit }
		end
		return filterRows(rows, view.query)
	end
	local scope, z = browseScope(data)
	if z then return chapterRows(z, z.route) end
	local rows = {}
	if scope then
		if scope.whole then rows[#rows + 1] = zoneRow(scope.whole) end
		for _, option in ipairs(scope.zones) do rows[#rows + 1] = zoneRow(option) end
	end
	return filterRows(rows, view.query)
end

local function firstAction(goal)
	if not goal then return end
	local qs, names = ns.QuestState, ns.Names
	local q = goal.quest
	local name = goal.title or (q and names and names.Lookup("quest", q)) or goal.note
	if not name then return end
	if q and qs then
		if qs.ReadyForTurnIn and qs.ReadyForTurnIn(q) == true then return "Ready to turn in", name end
		if goal.t == "accept" and qs.IsOnQuest(q) == false then return "Accept quest", name end
		if qs.IsOnQuest(q) == true then return "Continue quest", name end
	elseif not q then
		return "First action", name
	end
end

local function chapterPreview(r, info, current)
	local active = view.tab == "current" and info.running and info.guideId == r.guideId
	local c, co = ns.Catalog, ns.Coordinator
	local def, ind = lookup("guide", r.guideId), r.ind
	local mode = def and (def.mode or (def.modes and #def.modes == 1 and def.modes[1])) or "loremaster"
	local p = { scope = ("%s / Chapter %d of %d"):format(r.zone and r.zone.label or "Guide", r.number, r.total),
		label = r.label, action = "Play Chapter Only", mode = mode, stop = "Stops at the end of this chapter.",
		warband = achievementStatus(r.zone and r.zone.id), steps = def ~= nil and co and co.PreviewSteps ~= nil,
		progress = ind and ind.completion, personal = progressText(ind and ind.completion, "quests"),
		notes = coverageNote(r.badge) }
	if current.journey then p.stop = p.stop .. " Your leveling guide stays saved." end
	if not def then p.action, p.detail = nil, "No playable chapter is mapped yet." return p end
	if not r.zone then
		p.action, p.stop = nil, nil
		p.next, p.detail = active and info.next or "Guide details", active and info.instruction or nil
		return p
	end
	if active and not current.routeId and not current.storyTitle then p.action = nil end
	local ok, why = c.Startable(r.zone.expansion, r.coverage)
	local pick = mode == "loremaster" and ok and co and co.PickGuide(r.guideId, mode)
	if active and info.instruction then
		p.next, p.detail = info.next or "Current step", info.instruction
	elseif pick and pick.guideId and pick.guideId ~= r.guideId then
		p.next, p.detail = "Prerequisite", title(lookup("guide", pick.guideId))
	elseif pick and pick.guideId then
		p.next, p.detail = firstAction(ind and ind.firstGoal)
		if not p.detail then p.next, p.detail = "First unfinished step", "Open the chapter to see the next quest or travel step." end
	end
	if pick and pick.parked then
		p.next, p.detail = "Guide paused", "Open this chapter to revisit skipped quests."
	elseif not pick or not pick.guideId then
		p.disabled = (pick and pick.reason) or why or (mode ~= "loremaster" and "This chapter is part of a leveling guide.") or "Guide unavailable."
		if not active then
			p.next, p.detail = pick and pick.complete and "Chapter complete" or "Cannot start yet", p.disabled
		elseif mode ~= "loremaster" then p.action = nil end
	end
	return p
end

local function routePreview(r, current)
	local z, c, co = r.zone, ns.Catalog, ns.Coordinator
	local route = z.route
	if z.orderRoute then
		return { label = r.label, scope = "Zone chapters", chapters = true, next = "Choose a chapter",
			detail = "Browse the chapters in this zone, or go back to the whole achievement to follow the full guide." }
	end
	local p = { label = r.label, scope = z.whole and "Whole achievement" or z.id and "Zone achievement" or "Zone story",
		personal = "Progress unavailable" }
	if z.id then p.warband = r.credit or "Unknown" end
	p.chapters = not z.whole and #z.chapters > 0
	p.stop = z.whole and "Stops after this achievement's guide requirements." or "Stops at the end of this zone."
	if current.journey then p.stop = p.stop .. " Your leveling guide stays saved." end
	if not route then p.detail = "No full zone guide yet. Browse the available chapters." return p end
	p.notes = coverageNote(c.Badge(route.coverage))
	local pick = co and co.Pick(route.id, nil, route.mode)
	local nextGuide = pick and lookup("guide", pick.guideId)
	if pick and pick.total and pick.total > 0 then
		p.personal = ("%d of %d chapters complete"):format(pick.done, pick.total)
	end
	if pick and pick.complete then
		p.next, p.detail = "Story complete", z.id and r.earned ~= true and "Check Blizzard's achievement criteria for remaining credit." or "No unfinished chapters in this guide."
	else
		p.action = z.whole and "Start Loremaster" or r.earned == true and "Play Zone Story" or "Play Zone Only"
		if nextGuide then p.next, p.detail = "Start at", title(nextGuide)
		elseif pick and pick.parked then p.next, p.detail = "Guide paused", "Open this guide to revisit skipped quests."
		else
			p.disabled = (pick and pick.reason) or "Guide unavailable."
			p.next, p.detail = "Cannot start yet", p.disabled
		end
	end
	return p
end

function Browser.State() return view end

function Browser.StartSelected()
	local r, p, co = view.selected, view.preview, ns.Coordinator
	if not co then return false, "Guide unavailable." end
	if not r or not p or not p.action then return false, "Select a playable guide." end
	if p.disabled then return false, p.disabled end
	if r.guideId then return co.Start(r.guideId, { mode = p.mode }) end
	if r.routeId then return co.StartRoute(r.routeId, { mode = r.mode }) end
	return false, "Guide unavailable."
end

local function setQuery(text)
	text = text or ""
	view.query, view.scroll, view.selectedKey, view.error = text:match("^%s*(.-)%s*$"), 0, nil, nil
	if frame and frame.box:GetText() ~= text then frame.box:SetText(text) end
end

local function navigate(region, zone, selected, regions)
	view.steps = nil
	view.region, view.zone, view.regions = region, zone, regions
	setQuery("")
	view.selectedKey = selected
	if frame then frame.box:ClearFocus() end
	Browser.Refresh(true)
end

function Browser.SetQuery(text)
	setQuery(type(text) == "string" and text or "")
	Browser.Refresh()
end

function Browser.SetTab(tab)
	if not aliases[tab] then return false end
	view.tab, view.zone, view.regions, view.story, view.resumeError = aliases[tab], nil, nil, nil, nil
	view.storyPage, view.steps = nil, nil
	setQuery("")
	if view.tab == "achievements" then view.selectedKey = view.regionSelections[view.region] end
	if frame then frame.box:ClearFocus() end
	Browser.Refresh()
	return true
end

local function toggleSteps()
	local parent = view.steps
	local r = view.selected
	if not parent and (not r or r.kind ~= "chapter" or not view.preview.steps) then return end
	if parent then
		view.steps = nil
		setQuery(parent.query)
		view.selectedKey = parent.key
	else
		view.steps = { guideId = r.guideId, key = r.key, query = view.query, label = r.label }
		setQuery("")
	end
	Browser.Refresh(true)
end

function Browser.Activate(r)
	if not r then return end
	if r.kind == "region" then
		navigate(r.key, nil, view.regionSelections[r.key])
		return
	else
		view.selectedKey, view.error = r.key, nil
		if view.tab == "achievements" and not view.zone and r.zone then
			local g = browseScope(library())
			if g then view.regionSelections[g.id] = r.key end
		end
	end
	Browser.Refresh()
end

local function showZone(z, chapter)
	view.tab = "achievements"
	view.regionSelections[z.group.id] = z.key
	navigate(z.group.id, chapter and z.key or nil, chapter or z.key)
end

function Browser.SelectGuide(id)
	local z = library().chapters[id]
	if not z then return false end
	for _, ch in ipairs(z.chapters) do
		if ch.guideId == id then showZone(z, ch.id) return true end
	end
	return false
end

local function color(token)
	if ns.Theme and ns.Theme.Color then return ns.Theme.Color(token) end
	return unpack(K.PALETTE[token] or K.PALETTE.text)
end

local function text(parent, role, token)
	if ns.UI and ns.UI.Text then return ns.UI.Text(parent, role, token) end
	local f = parent:CreateFontString(nil, "OVERLAY")
	local font = rawget(_G, "GameFontNormalSmall")
	if font then f:SetFontObject(font) end
	f:SetTextColor(color(token or "text"))
	f:SetJustifyH("LEFT")
	return f
end

local function caption(parent, role, token, x, y, w, h, lines)
	local f = text(parent, role, token)
	f:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
	f:SetSize(w, h)
	f:SetJustifyV("TOP")
	f:SetWordWrap(lines ~= nil)
	if lines then f:SetMaxLines(lines) end
	return f
end

local function paint(frame, token)
	frame.bg:SetColorTexture(color(token))
end

local function panel(parent, x, y, w, h, token)
	local f = CreateFrame("Frame", nil, parent)
	f:SetSize(w, h)
	f:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
	if ns.Theme and ns.Theme.Skin then ns.Theme.Skin(f, token or "panel") end
	if ns.Theme and ns.Theme.Border then ns.Theme.Border(f) end
	return f
end

local function button(parent, label, w, h, handler, primary)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(w, h)
	b:RegisterForClicks("LeftButtonUp")
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetAllPoints(b)
	local function repaint() paint(b, b.active or primary and "panelAlt" or "panel") end
	repaint()
	if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(repaint) end
	if ns.Theme and ns.Theme.Border and primary then ns.Theme.Border(b, "accent") end
	b.text = text(b, primary and "label" or "small")
	b.text:SetJustifyH("CENTER")
	b.text:SetAllPoints(b)
	b.text:SetText(label or "")
	b:SetScript("OnEnter", function() if b:IsEnabled() then paint(b, "panelAlt") end end)
	b:SetScript("OnLeave", repaint)
	b:SetScript("OnClick", handler)
	return b
end

local function enabled(widget, yes)
	if yes then widget:Enable() else widget:Disable() end
	widget:SetAlpha(yes and 1 or 0.5)
end

local function tooltip(widget, label)
	if ns.UI and ns.UI.Tooltip then ns.UI.Tooltip(widget, label) end
end

local function finish(ok, reason, errorKey)
	if ok then
		Browser.Close()
		if ns.UI and ns.UI.Show then ns.UI.Show() end
	else
		view[errorKey or "error"] = reason or "Could not open the selected guide."
		Browser.Refresh()
	end
end

local function launch()
	if not frame.start:IsVisible() or not frame.start:IsEnabled() then return end
	finish(Browser.StartSelected())
end

local function rememberWelcome()
	if not view.welcome then return end
	local state = ns.CharState()
	if state then state.journeyWelcomeSeen = true end
	view.welcome, view.starterName = nil, nil
end

local function refreshCards()
	local w, co, c = frame.welcome, ns.Coordinator, ns.Catalog
	local choices = co and co.StoryChoices() or {}
	local playable, available = #choices, {}
	for _, choice in ipairs(choices) do available[choice.id] = true end
	for _, expansion in ipairs(c and c.CONSTANTS.CARDS or {}) do
		if not available[expansion.id] then choices[#choices + 1] = expansion end
	end
	local p = c and c.Player() or {}
	local continent = p.faction == "Horde" and "Kalimdor" or p.faction == "Alliance" and "Eastern Kingdoms" or "your faction's continent"
	local stage, reason
	if c then stage, reason = c.StarterStage() end
	local special = not stage and not reason and c and c.SpecialStarter()
	local live = not stage and not reason and not special and c and c.LiveStarter(nil, true)
	local starter = stage == "island" and "Exile's Reach" or stage == "shores" and "the Waking Shores"
	if live and not live.exit then
		starter = view.starterName or p.mapId and ns.Compat.GetMapName(p.mapId)
	end
	local selected = false
	local count = #w.cards
	local pages = math.max(1, math.ceil(#choices / count))
	w.pages = pages
	if not view.storyPage then
		local saved = currentGuide().journey
		for i, choice in ipairs(choices) do
			if i <= playable and saved and saved.story == choice.id then view.storyPage = math.ceil(i / count) end
		end
	end
	view.storyPage = math.max(1, math.min(view.storyPage or 1, pages))
	w.storyPrev:SetShown(pages > 1)
	w.storyNext:SetShown(pages > 1)
	w.storyPage:SetShown(pages > 1)
	w.storyPage:SetText(("%d / %d"):format(view.storyPage, pages))
	enabled(w.storyPrev, view.storyPage > 1)
	enabled(w.storyNext, view.storyPage < pages)
	w.intro:SetWidth(pages > 1 and 364 or 478)
	w.heading:SetText(view.welcome and "Choose a leveling guide" or "Leveling Guides")
	w.intro:SetText(stage == "welcome" and "Finish the capital introduction first."
		or reason or special and special.title
		or p.faction == "Neutral" and "Choose your faction in game to continue."
		or starter and ("Continue in " .. starter .. " before starting your guide.")
		or live and not live.exit and "Finish your starting experience first."
		or "Choose a leveling story to follow.")
	for i, card in ipairs(w.cards) do
		local index = (view.storyPage - 1) * count + i
		local choice, disabled = choices[index], index > playable
		card.story = not disabled and choice.id or nil
		if disabled then card:Disable() else card:Enable() end
		card:SetShown(choice ~= nil)
		if choice then
			local five = choice.id == "five-zones"
			local active = not disabled and choice.id == view.story
			if active then selected = true end
			card.active = active and "panelAlt" or nil
			paint(card, card.active or "panel")
			local art = campaignArt[choice.id] or "Browser/" .. choice.id
			card.art:SetTexture(art and ns.Media and ns.Media.Path(art) or nil)
			card.art:SetDesaturated(disabled)
			card.art:SetAlpha(disabled and 0.62 or 1)
			card.text:SetText(choice.title)
			card.text:SetAlpha(disabled and 0.75 or 1)
			card.selected:SetShown(active)
			card.mark:SetShown(active or disabled)
			card.mark:SetWidth(disabled and 144 or 82)
			card.mark.label:SetText(disabled and "Not yet available" or "Selected")
			local credit = not disabled and achievementStatus(storyAchievement(choice.id))
			card.credit:SetShown(not not credit)
			card.credit.label:SetText(credit and ("Loremaster: " .. credit) or "")
			local land = p.faction == "Alliance" and "the Eastern Kingdoms" or continent
			card.description:SetShown(not choice.preview)
			card.description:SetText(five and "Follow Azeroth after the Shattering, from Mount Hyjal to the Twilight Highlands."
				or choice.id == "old-world" and ("Quest across " .. land .. ", following each zone's story from its opening quests to its final chapter.")
				or choice.hint or choice.description or "")
			card.description:SetAlpha(disabled and 0.7 or 1)
			card.preview:SetShown(choice.preview ~= nil)
			card.preview:SetText(choice.preview or "")
			card.note:SetText(five and "Start Hyjal at level 30. Until then, follow the Old World story." or "")
		end
	end
	w.error:SetText(view.error or (playable == 0 and "The matching leveling guides are not available." or ""))
	w.later:SetShown(view.welcome == true)
	enabled(w.start, selected)
end

local function refreshCrumbs(f, group, zone)
	f.regionsCrumb:SetShown(group ~= nil)
	f.regionSep:SetShown(group ~= nil)
	f.regionCrumb:SetShown(zone ~= nil)
	f.zoneSep:SetShown(zone ~= nil)
	local x = group and 82 or 0
	if zone then
		local region = f.regionCrumb
		region.text:SetText(group.label)
		region:SetWidth(math.max(68, math.min(94, math.ceil(region.text:GetStringWidth()) + 14)))
		f.zoneSep:ClearAllPoints()
		f.zoneSep:SetPoint("LEFT", region, "RIGHT", 3, 0)
		x = x + region:GetWidth() + 24
	end
	f.crumbCurrent:ClearAllPoints()
	f.crumbCurrent:SetPoint("TOPLEFT", f.crumbs, "TOPLEFT", x, 0)
	f.crumbCurrent:SetWidth(K.LIST - 16 - x)
	f.crumbEnd:SetText(zone and zone.label or group and group.label or "Regions")
end

function Browser.Refresh(reveal)
	if not frame or not frame:IsShown() then return end
	local f = frame
	local cards = view.welcome or view.tab == "routes"
	f.welcome:SetShown(cards == true)
	f.library:SetShown(not cards)
	f.nav:SetShown(not view.welcome)
	for id, tab in pairs(f.tabs) do
		tab.active = id == view.tab and "panelAlt" or nil
		paint(tab, tab.active or "panel")
	end
	if cards then refreshCards() return end

	local current = currentGuide()
	local info = view.tab == "current" and activeInfo(current) or {}
	local lore = view.tab == "achievements"
	local landing = not lore and not (info.title or info.resume or info.finished)
	local group, zone
	if lore then group, zone = browseScope(library()) end
	local choosing = lore and view.regions
	f.body:SetShown(not landing)
	f.landing:SetShown(landing)
	local preview = current.preview or not info.hasCurrent and current.journeyPreview
	local story = current.storyTitle or not info.hasCurrent and current.journeyTitle
	local scope = lore and "Achievements and zone stories" or story and ("Leveling guide  |  " .. story) or info.caption or "Guide Library"
	if not lore and not landing then
		local storyId = current.story or not info.hasCurrent and current.journey and current.journey.story
		local finish = info.route and info.route.endCondition
		local id = storyAchievement(storyId) or finish and finish.type == "achievement" and finish.value
		local credit = achievementStatus(id)
		if credit then scope = scope .. "  |  Loremaster: " .. credit end
	end
	f.hero.scope:SetText(scope)
	local headerWidth = info.resume and 484 or K.WIDTH - 58
	f.hero.title:SetWidth(headerWidth)
	f.hero.detail:SetWidth(headerWidth)
	f.hero.title:SetText(lore and "Browse Loremaster" or info.title or (info.finished and "Guide complete" or "Choose a guide"))
	f.hero.detail:SetText(view.resumeError or (lore and "Choose a whole achievement, a zone, or a single chapter." or preview
		or (info.running and "Currently following" or current.parked and "Guide paused"
			or current.waiting and "Waiting to continue" or info.resume and "Saved guide" or "")
			.. (info.zone and ("  |  " .. info.zone.label) or "")
			.. (info.successor and ("  |  Next: " .. info.successor) or "")
		))
	if info.resume and not view.resumeError then
		f.hero.returnPoint:SetText(info.resumeDetail and ((info.separate and "Return to: " or "") .. info.resumeDetail) or "")
	else f.hero.returnPoint:SetText("") end
	f.hero.resume:SetShown(info.resume ~= nil)
	f.hero.resume.text:SetText(info.resume or "")
	f.hero.resume.which = info.which
	if landing then view.selected, view.preview = nil, nil return end

	local rows = Browser.Rows(info)
	local selected, selectedAt
	for i, r in ipairs(rows) do if r.key == view.selectedKey then selected, selectedAt = r, i break end end
	if not selected then
		if not lore and view.query == "" then
			for i, r in ipairs(rows) do
				if r.guideId and r.guideId == info.guideId then selected, selectedAt = r, i break end
			end
		end
		if not selected and rows[1] then selected, selectedAt = rows[1], 1 end
		reveal = true
	end
	view.selected, view.selectedKey = selected, selected and selected.key
	local maxScroll = math.max(0, #rows - K.ROWS)
	if reveal and selectedAt then view.scroll = selectedAt - 1 end
	view.scroll = math.max(0, math.min(view.scroll, maxScroll))
	for i, b in ipairs(f.rows) do
		local r = rows[view.scroll + i]
		b.row = r
		b:SetShown(r ~= nil)
		if r then
			b.label:SetText(r.number and (r.number .. ". " .. r.label) or r.label)
			b.status:SetText(r.status or "")
			b.status:SetShown(r.status ~= nil)
			b.status:SetJustifyV(r.active and "TOP" or "MIDDLE")
			b.current:SetShown(r.active == true)
			b.check:SetShown(r.complete == true)
			b.selected:SetShown(r == selected)
			b.active = r == selected and "panelAlt" or nil
			paint(b, b.active or "panel")
		end
	end
	local steps = view.steps
	local chapterView = not lore or zone ~= nil
	f.listTitle:SetShown(not lore or steps ~= nil)
	f.listTitle:SetText(steps and "Chapter steps" or info.route and "Guide chapters" or info.zone and info.zone.label or "Guide chapters")
	f.crumbs:SetShown(lore and not steps)
	if lore and not steps then refreshCrumbs(f, group, zone) end
	f.hint:SetText(steps and "Search steps or quest ID" or chapterView and "Search chapters or quest ID"
		or choosing and "Find a region" or "Find an achievement or zone")
	f.hint:SetShown(f.box:GetText() == "")
	f.prev:SetShown(view.scroll > 0)
	f.more:SetShown(view.scroll < maxScroll)

	local p = steps and { scope = steps.label, label = selected and selected.label or "No matches",
			next = selected and selected.status, detail = selected and (selected.detail or selected.status) or "Try a different search." }
		or choosing and { scope = "Browse by region", label = selected and selected.label or "No matches",
			warband = selected and selected.credit,
			detail = selected and "Choose a region from the list to see its achievements and zones." or "Try a different search." }
		or selected and (selected.kind == "chapter" and chapterPreview(selected, info, current) or routePreview(selected, current))
		or { label = view.query ~= "" and "No matches" or info.running and "Current step" or "Guide availability",
			detail = view.query ~= "" and "Try a different search." or info.instruction or info.resumeDetail
				or (info.finished and "Choose another guide when you're ready.") or "No playable guides are mapped here yet." }
	view.preview = p
	f.scope:SetText(p.scope or "")
	f.selection:SetText(p.label or "")
	f.personal:SetText(p.personal or "")
	f.warband:SetText(p.warband or "")
	f.personalCard:SetShown(p.personal ~= nil)
	f.warbandCard:SetShown(p.warband ~= nil)
	local progress = p.progress
	local showProgress = knownProgress(progress)
	f.track:SetShown(not not showProgress)
	if showProgress then
		f.track.fill:SetShown(progress.done > 0)
		f.track.fill:SetWidth(math.max(1, f.track:GetWidth() * progress.done / progress.total))
	end
	f.callout:SetShown(p.detail ~= nil or view.error ~= nil)
	f.next:SetText(view.error and "Could not start" or p.next or "Guide details")
	f.detail:SetText(view.error or p.detail or "")
	f.stop:SetText(p.stop or "")
	f.notes:SetShown(p.notes ~= nil)
	f.start:SetShown(p.action ~= nil)
	f.start.text:SetText(p.action or "")
	enabled(f.start, p.action ~= nil and not p.disabled)
	f.chapters:SetShown(p.chapters == true)
	f.steps.text:SetText(steps and "Back to Chapters" or "Browse Steps")
	f.steps:SetShown(steps ~= nil or p.steps == true)
end

local function landscape(card, height, inset)
	local art = card:CreateTexture(nil, "ARTWORK")
	art:SetPoint("TOPLEFT", card, "TOPLEFT", 1, -1)
	art:SetSize(338, height)
	art:SetTexCoord(0, 1, inset / 256, (156 - inset) / 256)
	return art
end

local function buildCards(f)
	local w = panel(f, 12, CONTENT_TOP, K.WIDTH - 24, 436)
	w.heading = caption(w, "display", "accent", 20, 0, 221, 39)
	w.heading:SetJustifyV("MIDDLE")
	w.intro = caption(w, "body", "textDim", 244, 0, 478, 39, 2)
	w.intro:SetJustifyH("RIGHT")
	w.intro:SetJustifyV("MIDDLE")
	w.cards = {}
	for i = 1, 4 do
		local x = 20 + (i - 1) % 2 * 362
		local y = 39 + math.floor((i - 1) / 2) * 176
		local card = button(w, "", 340, 166, function(self)
			if not self.story or not self:IsEnabled() then return end
			view.story, view.error = self.story, nil
			Browser.Refresh()
		end)
		card:SetPoint("TOPLEFT", w, "TOPLEFT", x, -y)
		card.art = landscape(card, 65, 29)
		if ns.Theme and ns.Theme.Border then ns.Theme.Border(card, "accent") end
		card.selected = card:CreateTexture(nil, "ARTWORK", nil, 1)
		card.selected:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT")
		card.selected:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT")
		card.selected:SetHeight(3)
		local function selectedPaint() card.selected:SetColorTexture(color("accent")) end
		selectedPaint()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(selectedPaint) end
		local function badge(width)
			local b = CreateFrame("Frame", nil, card)
			b:SetSize(width, 24)
			local bg = b:CreateTexture(nil, "BACKGROUND")
			bg:SetAllPoints()
			bg:SetColorTexture(0.03, 0.04, 0.06, 0.94)
			b.label = text(b, "label")
			b.label:SetAllPoints()
			b.label:SetJustifyH("CENTER")
			local function repaint() b.label:SetTextColor(1, 1, 1, 1) end
			repaint()
			if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(repaint) end
			return b
		end
		card.credit = badge(166)
		card.credit:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -8)
		card.mark = badge(82)
		card.mark:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -8)
		card.text:ClearAllPoints()
		card.text:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -71)
		card.text:SetSize(316, 20)
		local function cardFont() if ns.Theme then card.text:SetFont(ns.Theme.Font("title")) end end
		cardFont()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(cardFont) end
		card.text:SetJustifyH("LEFT")
		card.description = caption(card, "body", "text", 12, 94, 316, 47, 3)
		card.preview = caption(card, "label", "accent", 12, 94, 316, 66, 5)
		card.note = caption(card, "small", "textDim", 12, 128, 316, 32, 2)
		w.cards[i] = card
	end
	local function turnStory(delta)
		local page = view.storyPage + delta
		if page < 1 or page > w.pages then return end
		view.storyPage, view.story, view.error = page, nil, nil
		Browser.Refresh()
	end
	local function arrow(direction, tip, delta)
		local function click() turnStory(delta) end
		if ns.UI and ns.UI.IconButton then return ns.UI.IconButton(w, "chevron-" .. direction, tip, click) end
		return button(w, delta < 0 and "<" or ">", 24, 22, click)
	end
	w.storyPrev = arrow("left", "Previous leveling guides", -1)
	w.storyNext = arrow("right", "Next leveling guides", 1)
	w.storyPrev:SetPoint("TOPLEFT", w, "TOPLEFT", 624, -8)
	w.storyNext:SetPoint("TOPLEFT", w, "TOPLEFT", 698, -8)
	w.storyPage = caption(w, "label", "textDim", 648, 8, 50, 22)
	w.storyPage:SetJustifyH("CENTER")
	w.storyPage:SetJustifyV("MIDDLE")
	w:EnableMouseWheel(true)
	w:SetScript("OnMouseWheel", function(_, delta) turnStory(delta > 0 and -1 or 1) end)
	w.error = caption(w, "small", "accent", 173, 390, 350, 34, 2)
	w.later = button(w, "Decide Later", 142, 32, function() Browser.Close() end)
	w.later:SetPoint("BOTTOMLEFT", w, "BOTTOMLEFT", 20, 14)
	w.start = button(w, "Start Leveling Guide", 188, 32, function(self)
		if self:IsVisible() and self:IsEnabled() and view.story and ns.Coordinator then
			finish(ns.Coordinator.StartStory(view.story))
		end
	end, true)
	w.start:SetPoint("BOTTOMRIGHT", w, "BOTTOMRIGHT", -20, 14)
	return w
end

local function build()
	local f = CreateFrame("Frame", K.FRAME, _G.UIParent)
	f:SetSize(K.WIDTH, K.HEIGHT)
	f:SetPoint("CENTER", _G.UIParent, "CENTER")
	f:SetFrameStrata("HIGH")
	f:SetClampedToScreen(true)
	f:EnableMouse(true)
	f:SetMovable(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(self) self:StartMoving() end)
	f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta)
		view.scroll = view.scroll - delta * 3
		Browser.Refresh()
	end)
	-- Extend only Moonwell's branch artwork above the shared title area.
	if ns.Theme and ns.Theme.Window then ns.Theme.Window(f, TITLE_HEIGHT, 10)
	else
		f.bg = f:CreateTexture(nil, "BACKGROUND")
		f.bg:SetAllPoints(f)
		paint(f, "bg")
	end
	local titleCenter = TITLE_HEIGHT / 2 + 2
	f.title = caption(f, "display", "accent", 70, titleCenter - 13, 630, 26)
	f.title:SetJustifyV("MIDDLE")
	f.title:SetText(ns.DISPLAY_NAME)
	local close = button(f, "x", 24, 22, function() Browser.Close() end)
	close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -18, 11 - titleCenter)
	f.nav = CreateFrame("Frame", nil, f)
	f.nav:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -TITLE_HEIGHT - 4)
	f.nav:SetSize(K.WIDTH - 24, 28)
	f.tabs = {}
	for i, item in ipairs({ { "current", "Current Guide" }, { "routes", "Leveling Guides" }, { "achievements", "Browse Loremaster" } }) do
		local tab = item[1]
		local b = button(f.nav, item[2], 160, 28, function() Browser.SetTab(tab) end)
		b:SetPoint("TOPLEFT", f.nav, "TOPLEFT", (i - 1) * 166, 0)
		f.tabs[tab] = b
	end
	f.library = CreateFrame("Frame", nil, f)
	f.library:SetAllPoints(f)
	f.hero = panel(f.library, 12, CONTENT_TOP, K.WIDTH - 24, 88, "panelAlt")
	f.hero.scope = caption(f.hero, "small", "accent", 14, 7, 480, 15)
	f.hero.title = caption(f.hero, "display", "text", 14, 24, 484, 28)
	f.hero.detail = caption(f.hero, "small", "textDim", 14, 54, 478, 32, 2)
	f.hero.resume = button(f.hero, "", 220, 30, function(self)
		if not self:IsVisible() or not self.which or not ns.Coordinator then return end
		local ok, why = ns.Coordinator.Resume(self.which)
		finish(ok, why, "resumeError")
	end, true)
	f.hero.resume:SetPoint("TOPRIGHT", f.hero, "TOPRIGHT", -14, -10)
	f.hero.returnPoint = caption(f.hero, "small", "textDim", 510, 46, 220, 40, 2)

	f.landing = panel(f.library, 12, BODY_TOP, K.WIDTH - 24, 338)
	for i, item in ipairs({
		{ "routes", "Leveling Guides", "Choose an expansion and follow its story." },
		{ "achievements", "Browse Loremaster", "Find an expansion achievement, a zone, or a chapter." },
	}) do
		local dest = item[1]
		local b = button(f.landing, item[2], 320, 52, function() Browser.SetTab(dest) end, true)
		b:SetPoint("TOPLEFT", f.landing, "TOPLEFT", 26 + (i - 1) * 370, -66)
		caption(f.landing, "body", "textDim", 26 + (i - 1) * 370, 134, 320, 62, 3):SetText(item[3])
	end

	f.body = CreateFrame("Frame", nil, f.library)
	f.body:SetAllPoints(f)
	local list = panel(f.body, 12, BODY_TOP, K.LIST, 338)
	f.listTitle = caption(list, "label", "accent", 10, 8, K.LIST - 20, 24)
	f.crumbs = CreateFrame("Frame", nil, list)
	f.crumbs:SetPoint("TOPLEFT", list, "TOPLEFT", 8, -4)
	f.crumbs:SetSize(K.LIST - 16, 24)
	f.regionsCrumb = button(f.crumbs, "Regions", 58, 24, function()
		local g = browseScope(library())
		navigate(g and g.id, nil, g and g.id, true)
	end)
	f.regionsCrumb:SetPoint("LEFT", f.crumbs, "LEFT")
	tooltip(f.regionsCrumb, "All regions")
	f.regionSep = caption(f.crumbs, "small", "textDim", 62, 0, 16, 24)
	f.regionSep:SetJustifyH("CENTER")
	f.regionSep:SetJustifyV("MIDDLE")
	f.regionSep:SetText(">")
	f.regionCrumb = button(f.crumbs, "", 92, 24, function()
		local _, z = browseScope(library())
		if z then showZone(z) end
	end)
	f.regionCrumb:SetPoint("LEFT", f.crumbs, "LEFT", 82, 0)
	f.regionCrumb.text:SetWordWrap(true)
	f.regionCrumb.text:SetMaxLines(2)
	tooltip(f.regionCrumb, function(self) return "Back to " .. self.text:GetText() end)
	f.zoneSep = caption(f.crumbs, "small", "textDim", 0, 0, 16, 24)
	f.zoneSep:SetJustifyH("CENTER")
	f.zoneSep:SetJustifyV("MIDDLE")
	f.zoneSep:SetText(">")
	f.crumbCurrent = CreateFrame("Frame", nil, f.crumbs)
	f.crumbCurrent:SetHeight(24)
	f.crumbCurrent:EnableMouse(true)
	f.crumbEnd = text(f.crumbCurrent, "small", "accent")
	f.crumbEnd:SetAllPoints(f.crumbCurrent)
	f.crumbEnd:SetWordWrap(true)
	f.crumbEnd:SetMaxLines(2)
	f.crumbEnd:SetJustifyV("MIDDLE")
	tooltip(f.crumbCurrent, function() return f.crumbEnd:GetText() end)

	local box = CreateFrame("EditBox", nil, list)
	box:SetSize(K.LIST - 16, 24)
	box:SetPoint("TOPLEFT", list, "TOPLEFT", 8, -32)
	box:SetTextInsets(8, 8, 0, 0)
	box:SetAutoFocus(false)
	box:SetMaxLetters(64)
	box.bg = box:CreateTexture(nil, "BACKGROUND")
	box.bg:SetAllPoints(box)
	local function editPaint()
		paint(box, "panelAlt")
		local font = rawget(_G, "GameFontNormalSmall")
		if ns.Theme then box:SetFont(ns.Theme.Font("label")) box:SetTextColor(color("text"))
		elseif font then box:SetFontObject(font) end
	end
	editPaint()
	if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(editPaint) end
	box:SetScript("OnTextChanged", function(self, user) if user then Browser.SetQuery(self:GetText()) end end)
	box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	f.box = box
	f.hint = caption(box, "small", "textDim", 8, 5, K.LIST - 32, 19)
	f.rows = {}
	for i = 1, K.ROWS do
		local b = button(list, "", K.LIST - 16, K.ROW - 1, function(self) Browser.Activate(self.row) end)
		b:SetPoint("TOPLEFT", list, "TOPLEFT", 8, -60 - (i - 1) * K.ROW)
		b.label = caption(b, "small", "text", 13, 1, K.LIST - 118, K.ROW - 2, 2)
		b.label:SetJustifyV("MIDDLE")
		b.status = caption(b, "small", "accent", K.LIST - 82, 1, 57, K.ROW - 2)
		b.status:SetJustifyH("RIGHT")
		b.status:SetJustifyV("MIDDLE")
		b.current = caption(b, "small", "textDim", K.LIST - 82, 14, 57, 13)
		b.current:SetText("Current")
		b.current:SetJustifyH("RIGHT")
		b.check = b:CreateTexture(nil, "ARTWORK")
		b.check:SetSize(13, 13)
		b.check:SetPoint("LEFT", b, "LEFT", K.LIST - 100, 0)
		if ns.Media then b.check:SetTexture(ns.Media.Path("UI/check")) end
		local function checkPaint() b.check:SetVertexColor(color("accent")) end
		checkPaint()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(checkPaint) end
		tooltip(b, function(self)
			local r = self.row
			if not r or r.kind ~= "chapter" then return end
			return r.label .. "\n" .. (r.active and "Current chapter\n" or "")
				.. progressText(r.ind and r.ind.completion, "quests")
		end)
		b.selected = b:CreateTexture(nil, "ARTWORK")
		b.selected:SetSize(3, K.ROW - 1)
		b.selected:SetPoint("LEFT", b, "LEFT")
		local function marker() b.selected:SetColorTexture(color("accent")) end
		marker()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(marker) end
		f.rows[i] = b
	end
	f.prev = button(list, "Previous", 75, 20, function() view.scroll = view.scroll - K.ROWS Browser.Refresh() end)
	f.more = button(list, "More", 75, 20, function() view.scroll = view.scroll + K.ROWS Browser.Refresh() end)
	f.prev:SetPoint("BOTTOMLEFT", list, "BOTTOMLEFT", 8, 4)
	f.more:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -8, 4)

	local info = panel(f.body, K.LIST + 22, BODY_TOP, K.WIDTH - K.LIST - 34, 338)
	local width = info:GetWidth() - 32
	f.scope = caption(info, "small", "accent", 16, 10, width, 16)
	f.selection = caption(info, "title", "text", 16, 30, width, 51, 2)
	f.personalCard = panel(info, 16, 88, 206, 47, "panelAlt")
	f.warbandCard = panel(info, 232, 88, width - 216, 47, "panelAlt")
	caption(f.personalCard, "small", "accent", 8, 4, 190, 15):SetText("This character")
	caption(f.warbandCard, "small", "accent", 8, 4, width - 232, 15):SetText("Achievement progress")
	f.personal = caption(f.personalCard, "small", "text", 8, 23, 190, 20)
	f.warband = caption(f.warbandCard, "small", "text", 8, 23, width - 232, 20)
	f.track = CreateFrame("Frame", nil, info)
	f.track:SetPoint("TOPLEFT", info, "TOPLEFT", 16, -142)
	f.track:SetSize(width, 5)
	f.track.bg = f.track:CreateTexture(nil, "BACKGROUND")
	f.track.bg:SetAllPoints(f.track)
	f.track.fill = f.track:CreateTexture(nil, "ARTWORK")
	f.track.fill:SetHeight(5)
	f.track.fill:SetPoint("LEFT", f.track, "LEFT")
	local function trackPaint() paint(f.track, "panelAlt") f.track.fill:SetColorTexture(color("accent")) end
	trackPaint()
	if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(trackPaint) end
	f.callout = panel(info, 16, 154, width, 87, "panelAlt")
	f.next = caption(f.callout, "label", "accent", 10, 8, width - 20, 19)
	f.detail = caption(f.callout, "body", "text", 10, 30, width - 20, 54, 3)
	f.stop = caption(info, "small", "textDim", 16, 249, width, 34, 2)
	f.notes = CreateFrame("Frame", nil, info)
	f.notes:SetPoint("TOPLEFT", info, "TOPLEFT", 16, -281)
	f.notes:SetSize(90, 20)
	f.notes:EnableMouse(true)
	caption(f.notes, "small", "textDim", 0, 2, 90, 16):SetText("Guide notes")
	tooltip(f.notes, function() return view.preview and view.preview.notes end)
	f.start = button(info, "", 196, 29, launch, true)
	f.start:SetPoint("BOTTOMLEFT", info, "BOTTOMLEFT", 16, 6)
	f.chapters = button(info, "Browse Chapters", 138, 29, function()
		local r = view.selected
		if r and r.zone and not r.zone.whole then
			view.tab = "achievements"
			local z = r.zone
			view.regionSelections[z.group.id] = z.key
			navigate(z.group.id, z.key)
		end
	end)
	f.chapters:SetPoint("BOTTOMRIGHT", info, "BOTTOMRIGHT", -16, 6)
	f.steps = button(info, "Browse Steps", 138, 29, toggleSteps)
	f.steps:SetPoint("BOTTOMRIGHT", info, "BOTTOMRIGHT", -16, 6)
	f.welcome = buildCards(f)

	local special = rawget(_G, "UISpecialFrames")
	if special then table.insert(special, K.FRAME) end
	f:SetScript("OnShow", function()
		local width, height = _G.UIParent:GetSize()
		if width and height and width > 32 and height > 32 then
			f:SetScale(math.min(1, (width - 32) / K.WIDTH, (height - 32) / K.HEIGHT))
		end
		Browser.Refresh()
	end)
	f:SetScript("OnHide", function(self)
		box:ClearFocus()
		-- A cinematic can hide UIParent without the player closing the picker.
		if not self:IsShown() then rememberWelcome() end
	end)
	if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(function() Browser.Refresh() end) end
	f:Hide()
	return f
end

function Browser.IsShown() return frame ~= nil and frame:IsShown() end

function Browser.Close()
	if frame then frame:Hide() end
end

local function settingsFrame()
	local options = ns.UI and ns.UI.Options
	return options and options.Frame and options.Frame()
end

function Browser.Open(opts)
	opts = type(opts) == "table" and opts or {}
	welcomePending = nil
	rememberWelcome()
	if not frame then frame = build() end
	local settings = settingsFrame()
	if settings then settings:Hide() end
	if opts.expansion or opts.zoneId or opts.guideId then
		Browser.SetTab("achievements")
		local data = library()
		local group, zone
		for _, g in ipairs(data.groups) do
			if not opts.expansion or g.expansion == opts.expansion then
				group = group or g
				for _, z in ipairs(g.zones) do
					if z.map == tonumber(opts.zoneId) and z.map then zone = z break end
				end
			end
			if zone then break end
		end
		if not (opts.guideId and Browser.SelectGuide(opts.guideId)) then
			if zone then showZone(zone)
			else navigate(group and group.id, nil, group and view.regionSelections[group.id]) end
		end
	else
		Browser.SetTab(opts.tab or "current")
	end
	frame:Show()
	Browser.Refresh(true)
	return true
end

function Browser.Toggle()
	if Browser.IsShown() then Browser.Close() else Browser.Open() end
end

if ns.On and ns.MSG then
	local function tryWelcome()
		if not welcomePending or Browser.IsShown() or (ns.Hidden and ns.Hidden())
			or (ns.UI and ns.UI.InCombat and ns.UI.InCombat()) then return end
		local settings = settingsFrame()
		if settings and settings:IsShown() then return end
		local progress, co, c = ns.CharState(), ns.Coordinator, ns.Catalog
		if not progress or not co or not c then return end
		local current = co.Current()
		if progress.journeyWelcomeSeen or current.guideId or current.routeId or current.journey or current.storyTitle
			or (progress.engine and progress.engine.guide) then welcomePending = nil return end
		if ns.UIParent and not ns.UIParent:IsVisible() then return end
		local ok, playing = ns.Api.Call("InCinematic")
		if ok and (ns.Api.IsSecret(playing) or playing) then return end
		local starter = c.FreshStarter()
		if not starter or #co.StoryChoices() == 0 then return end
		welcomePending = nil
		if not frame then frame = build() end
		view.welcome, view.starterName, view.story, view.error = true, starter, nil, nil
		frame:Show()
	end
	local function refresh() Browser.Refresh() tryWelcome() end
	local function invalidate() index = nil refresh() end
	local function schedule()
		if Browser.IsShown() or welcomePending then ns.Events.Coalesce(K.FRAME, 0.2, refresh) end
	end
	ns.On(ns.MSG.PACKS_CHANGED, invalidate, Browser)
	ns.On(ns.MSG.MODE_CHANGED, schedule, Browser)
	ns.On(ns.MSG.QUEST_STATE, schedule, Browser)
	ns.On(ns.MSG.CREDIT_CHANGED, schedule, Browser)
	ns.On(ns.MSG.GUIDE_CHANGED, schedule, Browser)
	ns.On(ns.MSG.STEP_CHANGED, schedule, Browser)
	ns.On(ns.MSG.GUIDE_FINISHED, schedule, Browser)
	local function retryWelcome()
		if welcomePending then schedule() end
	end
	ns.RegisterEvent("PLAYER_ENTERING_WORLD", function(_, initial, reload)
		if ns.Api.IsSecret(initial) or ns.Api.IsSecret(reload) then return end
		-- A second world entry during the intro can finish a login, never start one.
		if reload == true then welcomePending = nil
		elseif initial == true and reload == false then welcomePending = true end
		retryWelcome()
	end, Browser)
	ns.RegisterEvent("CINEMATIC_STOP", retryWelcome, Browser)
	ns.RegisterEvent("LOADING_SCREEN_DISABLED", retryWelcome, Browser)
	ns.RegisterEvent("PLAYER_CONTROL_GAINED", retryWelcome, Browser)
	if ns.UIParent then ns.UIParent:HookScript("OnShow", retryWelcome) end
	ns.RegisterEvent("PLAYER_REGEN_ENABLED", schedule, Browser)
	local function refreshCredit()
		if Browser.IsShown() then schedule() end
	end
	ns.RegisterEvent("ACHIEVEMENT_EARNED", refreshCredit, Browser)
	ns.RegisterEvent("CRITERIA_UPDATE", refreshCredit, Browser)
	ns.RegisterEvent("ZONE_CHANGED_NEW_AREA", schedule, Browser)
	ns.RegisterEvent("PLAYER_LEVEL_UP", schedule, Browser)
	ns.RegisterEvent("UPDATE_FACTION", invalidate, Browser)
end

ns.RegisterCommand(K.COMMAND, function() Browser.Toggle() end, "open the guide browser")
