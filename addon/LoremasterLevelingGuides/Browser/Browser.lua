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
	if not c then return { groups = {}, all = {}, byKey = {}, zones = {}, chapters = {} } end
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
	-- Route connectors carry whole zone stories (e.g. Hellfire, Shadowmoon) but no
	-- zone of their own: use their quests' map, or the next placed chapter's zone.
	for slug, members in pairs(campaigns) do
		local _, owner = next(members)
		local route = owner and owner.whole.route
		local pending
		for _, ref in ipairs(route and route.guides or {}) do
			local id, g = ref.guide, members[ref.guide]
			local meta = g and c.Matches(id) and lookup("guide", id)
			local ok, def = false, nil
			if meta and ns.Guides and ns.Guides.Get then ok, def = pcall(ns.Guides.Get, id) end
			def = ok and type(def) == "table" and def or nil
			if meta then
				local counts, best = {}, nil
				for _, step in ipairs(type(def and def.steps) == "table" and def.steps or {}) do
					for _, goal in ipairs(step.goals or {}) do
						if goal.quest and goal.map then
							counts[goal.map] = (counts[goal.map] or 0) + 1
							if not best or counts[goal.map] > counts[best] then best = goal.map end
						end
					end
				end
				local ch = { kind = "chapter", id = id, guideId = id, title = title(meta), coverage = meta.coverage,
					modes = meta.modes, travel = best == nil }
				pending = pending or {}
				pending[#pending + 1] = ch
				if best then
					local z = lookup("zone", best)
					local name = title(z) or ns.Compat and ns.Compat.GetMapName and ns.Compat.GetMapName(best)
						or ns.Names and ns.Names.Zone and ns.Names.Zone(best) or title(meta)
					local node = zone(slug, best, name)
					node.group, node.orderRoute = g, route
					for _, p in ipairs(pending) do
						node.chapters[#node.chapters + 1] = p
						data.chapters[p.guideId] = node
					end
					pending = nil
				end
				members[id] = nil
			elseif data.chapters[id] and pending then
				local node = data.chapters[id]
				for _, p in ipairs(pending) do
					node.chapters[#node.chapters + 1] = p
					data.chapters[p.guideId] = node
				end
				pending = nil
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
	local function children(whole)
		local ach, out = lookup("achievement", whole.id), {}
		for _, crit in ipairs(ach and ach.criteria or {}) do
			local child = crit.type == 8 and crit.assetId and crit.assetId ~= whole.id and crit.assetId
			local record = child and lookup("achievement", child)
			local side = record and record.faction
			if child and not ((faction == "Alliance" and side == "Horde") or (faction == "Horde" and side == "Alliance")) then
				out[#out + 1] = { id = child, name = title(record) or crit.name, known = record ~= nil }
			end
		end
		return out
	end
	-- The zone achievement whose storylines a zone's chapters complete: authored on the
	-- chapters, on the zone record, or named by a route connector ("Zone — Achievement").
	local function storyOf(node, kids)
		local counts, best = {}, nil
		for _, ch in ipairs(node.chapters) do
			local meta = ch.guideId and lookup("guide", ch.guideId)
			for _, aid in ipairs(meta and meta.achievementIds or {}) do
				counts[aid] = (counts[aid] or 0) + 1
				if not best or counts[aid] > counts[best] then best = aid end
			end
		end
		if best then return best end
		local record = node.map and lookup("zone", node.map)
		if record and record.storyAchievementId then return record.storyAchievementId end
		for _, ch in ipairs(node.chapters) do
			local suffix = type(ch.title) == "string" and ch.title:match("^.- — (.+)$")
			local pick
			for _, kid in ipairs(kids) do
				if suffix and kid.name == suffix and (not pick or kid.known and not pick.known) then pick = kid end
			end
			if pick then return pick.id end
		end
	end
	local kidsOf = {}
	for _, node in pairs(data.zones) do
		local g = node.group
		if g and g.whole and not node.id then
			kidsOf[g] = kidsOf[g] or children(g.whole)
			node.story = storyOf(node, kidsOf[g])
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
	-- The achievement panel's order: the old continents, then each expansion in release order.
	local rank = { ["a:1676"] = 1, ["a:1678"] = 2, ["a:" .. c.CONSTANTS.ROOT_ACHIEVEMENT] = 4.5 }
	for i, card in ipairs(c.CONSTANTS.CARDS) do rank["e:" .. card.id] = 2 + i end
	table.sort(data.groups, function(a, b)
		local ra, rb = rank[a.id] or 100, rank[b.id] or 100
		if ra ~= rb then return ra < rb end
		return a.label == b.label and a.id < b.id or a.label < b.label
	end)
	-- Only Loremaster achievements are listed; catch-all buckets stay reachable by deep link.
	data.all, data.groups = data.groups, {}
	for _, g in ipairs(data.all) do
		if g.whole then data.groups[#data.groups + 1] = g end
	end
	index = data
	return data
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
			if returning and not pick.complete and (pick.guideId or pick.starter or pick.parked or pick.waiting) then
				info.resume, info.returning, info.destination = "Return to Leveling Guide", true, pick.guideId
			end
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
			local targetZone = info.returning and pick.guideId and library().chapters[pick.guideId]
			if targetZone and resumeGuide then info.resumeDetail = targetZone.label .. "  ·  " .. title(resumeGuide) end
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
					info.quest = def and def.quest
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
	return group and group.whole and group.whole.id, group and group.whole and group.whole.label
end

local function achievementStatus(id)
	local w = ns.Warband
	if not id or not w then return end
	local earned, done, total
	if w.DisplayProgress then earned, done, total = w.DisplayProgress(id) end
	if earned == nil and w.AchievementCompleted then earned = w.AchievementCompleted(id) end
	if earned then return "Earned", true end
	if total then return ("%d/%d"):format(done, total), false, done, total end
	if earned == false then return "Not earned", false end
end

-- Blizzard's account-wide credit, worded for the achievement's own level.
local function creditText(id, unit)
	local status, earned, done, total = achievementStatus(id)
	if total then return ("%d of %d %s"):format(done, total, unit), earned end
	return status, earned
end

local function zoneStory(z)
	return z and (z.id or z.story)
end

local function storyTitle(id)
	local record = lookup("achievement", id)
	return title(record) or id and ns.Names and ns.Names.Lookup("achievement", id)
end

local function zoneProgress(z)
	local c, done, total = ns.Catalog, 0, 0
	for _, ch in ipairs(z.chapters or {}) do
		local ind = ch.guideId and c and c.Indicators(ch.guideId)
		local p = ind and ind.completion
		if knownProgress(p) then done, total = done + p.done, total + p.total end
	end
	if total > 0 then return { done = done, total = total, state = done >= total and "complete" or "partial" } end
end

-- The first chapter in route order that this character has not finished.
local function nextChapter(z)
	local c, rank, best, bestRank = ns.Catalog, {}, nil, nil
	for i, ref in ipairs(z.orderRoute and z.orderRoute.guides or z.route and z.route.guides or {}) do rank[ref.guide] = rank[ref.guide] or i end
	for i, ch in ipairs(z.chapters or {}) do
		local ind = ch.guideId and c and c.Indicators(ch.guideId)
		local p = ind and ind.completion
		local r = rank[ch.guideId] or 1000 + i
		if not ch.travel and not (knownProgress(p) and p.state == "complete") and (not best or r < bestRank) then
			best, bestRank = ch, r
		end
	end
	return best
end

local function holds(z, activeId)
	if not activeId then return false end
	for _, ch in ipairs(z.chapters or {}) do if ch.guideId == activeId then return true end end
	return false
end

local function zoneRow(z, activeId)
	local status, earned = achievementStatus(z.id)
	local stories, storyEarned = achievementStatus(not z.whole and zoneStory(z))
	if stories == "Not earned" then stories = nil end
	local route = z.route
	local mine = not z.whole and zoneProgress(z)
	return { kind = z.whole and "achievement" or "zone", key = z.key, id = z.id or z.key,
		label = z.label, zone = z, achievement = z.id, routeId = route and route.id, mode = route and route.mode,
		status = stories or mine and ("%d/%d"):format(mine.done, mine.total) or status,
		credit = status, earned = earned == true or storyEarned == true, progress = mine,
		active = not z.whole and holds(z, activeId) or nil }
end

-- Route connectors can share a title (e.g. four "Netherstorm" parts); number the repeats.
local function numberRepeats(rows)
	local seen, count = {}, {}
	for _, r in ipairs(rows) do count[r.label] = (count[r.label] or 0) + 1 end
	for _, r in ipairs(rows) do
		local n = count[r.label]
		if n and n > 1 then
			seen[r.label] = (seen[r.label] or 0) + 1
			r.label = ("%s (%d of %d)"):format(r.label, seen[r.label], n)
		end
	end
	return rows
end

local function chapterRows(z, route, activeId)
	local c, rows, rank = ns.Catalog, {}, {}
	route = route or z.orderRoute
	for i, ref in ipairs(route and route.guides or {}) do rank[ref.guide] = rank[ref.guide] or i end
	for i, ch in ipairs(z.chapters) do
		local ind = ch.guideId and c.Indicators(ch.guideId)
		local p = ind and ind.completion
		local status = knownProgress(p) and ("%d/%d"):format(p.done, p.total)
			or ch.travel and "Travel" or p and p.total > 0 and "Unknown" or "Unavailable"
		local badge = c.Badge(ch.coverage)
		rows[#rows + 1] = { kind = "chapter", key = ch.id, id = ch.id, label = ch.title, title = ch.title,
			guideId = ch.guideId, zone = z, ind = ind, badge = badge, coverage = ch.coverage,
			status = status, active = activeId ~= nil and activeId == ch.guideId,
			complete = not not (knownProgress(p) and p.state == "complete"),
			order = rank[ch.guideId] or (#(route and route.guides or {}) + i) }
	end
	table.sort(rows, function(a, b) return a.order < b.order end)
	for i, r in ipairs(rows) do r.number, r.total = i, #rows end
	return filterRows(numberRepeats(rows), view.query, true)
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
				label = title(def), title = title(def), number = i, total = #info.route.guides,
				zone = zones[id], coverage = def.coverage, badge = c.Badge(def.coverage), ind = ind,
				active = info.running and id == info.guideId,
				complete = state == "finished",
				status = state == "skipped" and "Skipped" or knownProgress(p) and ("%d/%d"):format(p.done, p.total)
					or state == "finished" and "Done" or p and p.total > 0 and "Unknown"
					or p and p.total == 0 and "Travel" or nil }
		end
	end
	return filterRows(numberRepeats(rows), view.query, true)
end

local function liveGuide()
	local e = ns.Engine
	return e and e.GetGuideId and not (e.IsFinished and e.IsFinished()) and e.GetGuideId() or nil
end

local function fold(s)
	if type(s) ~= "string" then return nil end
	local c = ns.Catalog
	return c and c.Fold and c.Fold(s) or s:lower()
end

-- Storyline names and credit come from Blizzard's criteria, like the achievement panel.
-- Catalog criteria fill in the quest of storylines the client reports without an ID.
local function criteria(story)
	local out = {}
	if not story then return out end
	local record, w = lookup("achievement", story), ns.Warband
	local static = record and record.criteria or {}
	local live = w and w.DisplayCriteria and w.DisplayCriteria(story)
	if live and #live == 0 then live = nil end
	local byId, byName = {}, {}
	for _, s in ipairs(static) do
		if s.criteriaId and s.criteriaId ~= 0 then byId[s.criteriaId] = s end
		if s.name then byName[fold(s.name)] = s end
	end
	for i, cr in ipairs(live or static) do
		local s = live and (cr.criteriaId and byId[cr.criteriaId] or cr.name and byName[fold(cr.name)]
			or #live == #static and static[i]) or cr
		local quest = cr.type == 27 and (cr.assetId or 0) > 0 and cr.assetId or s.quest
			or s.type == 27 and (s.assetId or 0) > 0 and s.assetId or nil
		out[i] = { name = cr.name or s.name or ("Storyline " .. i), done = live ~= nil and cr.completed == true,
			quest = quest, criteriaId = cr.criteriaId or s.criteriaId }
	end
	return out
end

local function zoneSummary(z)
	local story = zoneStory(z) or z.storyAchievementId
	local list = criteria(story)
	local _, earned = achievementStatus(story)
	local done = 0
	for _, s in ipairs(list) do
		if earned then s.done = true end
		if s.done then done = done + 1 end
	end
	return { story = story, title = storyTitle(story) or z.label, list = list, done = done, total = #list, earned = earned == true }
end

-- Place each chapter under the storylines it finishes: a storyline's quest among the
-- chapter's turn-ins, an authored criteria ID, or a matching title. Travel and other
-- unmatched chapters stay reachable under "Other chapters".
local function storylines(z, live, summary, itinerary)
	local stories, other, liveRow = {}, { other = true, chapters = {} }, nil
	for i, s in ipairs((summary or zoneSummary(z)).list) do
		stories[i] = { index = i, name = s.name, done = s.done, quest = s.quest, criteriaId = s.criteriaId, chapters = {} }
	end
	for _, r in ipairs(itinerary or chapterRows(z, z.orderRoute or z.route, live)) do
		if r.active then liveRow = r end
		local meta = lookup("guide", r.guideId)
		local ids, has = {}, {}
		for _, id in ipairs(meta and meta.criteriaIds or {}) do ids[id] = true end
		for _, q in ipairs(r.ind and r.ind.quests or {}) do has[q.quest] = true end
		local name = fold(r.title)
		local suffix = fold(type(r.title) == "string" and r.title:match("^.- — (.+)$") or nil)
		local placed
		for _, s in ipairs(stories) do
			local story = fold(s.name)
			if s.quest and has[s.quest] or s.criteriaId and ids[s.criteriaId] or story and (story == name or story == suffix) then
				s.chapters[#s.chapters + 1] = r
				placed = true
			end
		end
		if not placed then other.chapters[#other.chapters + 1] = r end
	end
	if #other.chapters > 0 then
		other.name, other.index, other.done = #stories > 0 and "Other chapters" or "Chapters", #stories + 1, true
		for _, r in ipairs(other.chapters) do if not r.complete then other.done = false end end
		stories[#stories + 1] = other
	end
	-- One chapter can finish several storylines: the current one is the earliest unfinished.
	local current, best
	if liveRow then
		local open = {}
		for i, q in ipairs(liveRow.ind and liveRow.ind.quests or {}) do
			if not q.done and not open[q.quest] then open[q.quest] = i end
		end
		for _, s in ipairs(stories) do
			for _, r in ipairs(s.chapters) do
				if r == liveRow then
					local rank = not itinerary and s.done and math.huge or s.quest and open[s.quest] or 1e6
					if not current or rank < best then current, best = s, rank end
				end
			end
		end
	end
	if current then current.current = true end
	return stories, current
end

local function questList(r, liveQuest)
	local out, names, current = {}, ns.Names, r.active
	for _, q in ipairs(r.ind and r.ind.quests or {}) do
		local state = q.done and "d" or current and (not liveQuest or liveQuest == q.quest) and "h" or nil
		if state == "h" then current = false end
		out[#out + 1] = { name = names and names.Lookup("quest", q.quest) or ("Quest " .. q.quest), state = state }
	end
	return out
end

-- Browse opens where the character is playing: the live or saved chapter's zone, else the zone they stand in.
local function defaultZone(data)
	local co = ns.Coordinator
	local current = co and co.Current() or {}
	for _, id in ipairs({ liveGuide() or false, current.guideId or false }) do
		local z = id and data.chapters[id]
		if z and z.group and z.group.whole then return z end
	end
	local map = ns.Catalog and ns.Catalog.Player().mapId
	for _, g in ipairs(map and data.groups or {}) do
		for _, option in ipairs(g.zones) do if option.map == map then return option end end
	end
end

local function resetLore()
	view.storyline, view.openChapter, view.focusGuide = nil, nil, nil
	view.error, view.resumeError, view.loreReveal = nil, nil, true
end

local function openZone(z, guideId)
	resetLore()
	view.region, view.zone, view.focusGuide, view.openChapter = z.group.id, z.key, guideId, guideId
	view.regionSelections[z.group.id] = z.key
end

local function openRegion(g)
	resetLore()
	view.region, view.zone, view.loreScroll = g.id, view.regionSelections[g.id], 0
	if not view.zone then
		local here = defaultZone(library())
		view.zone = here and here.group == g and here.key or nil
	end
end

function Browser.Rows(info)
	if view.tab ~= "current" then return {} end
	if view.steps then
		local co = ns.Coordinator
		local rows = co and co.PreviewSteps and co.PreviewSteps(view.steps.guideId) or {}
		for _, row in ipairs(rows) do row.kind = "step" end
		return filterRows(rows, view.query)
	end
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
		local story = zoneStory(z)
		local upcoming = not r.active and nextChapter(z)
		local e = ns.Engine
		local live = r.active and e and e.GetGuideId and e.GetGuideId()
		local here = live and lookup("guide", live)
		return { label = r.label, scope = storyTitle(story) or "Zone chapters", chapters = true,
			next = r.active and "Current zone" or upcoming and "Next chapter" or "Zone chapters",
			personal = r.progress and progressText(r.progress, "quests"), progress = r.progress,
			warband = story and creditText(story, "storylines") or nil,
			detail = here and ("Now: " .. title(here)) or upcoming and upcoming.title
				or "Browse the chapters in this zone, or go back to the whole achievement to follow the full guide." }
	end
	local p = { label = r.label, scope = z.whole and "Whole achievement" or z.id and "Zone achievement" or "Zone story",
		personal = "Progress unavailable" }
	if z.id then p.warband = creditText(z.id, z.whole and "zones" or "storylines") or "Not reported" end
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

-- Browse plays a chapter with the same eligibility checks as the Current Guide preview.
local function startChapter(r)
	local co = ns.Coordinator
	if not r or not co then return false, "Guide unavailable." end
	local p = chapterPreview(r, {}, currentGuide())
	if not p.action or p.disabled then return false, p.disabled or "Guide unavailable." end
	return co.Start(r.guideId, { mode = p.mode })
end

function Browser.State() return view end

function Browser.StartSelected()
	local r, p, co = view.selected, view.preview, ns.Coordinator
	if not co then return false, "Guide unavailable." end
	if view.tab == "achievements" then
		local lore = view.lore
		for _, row in ipairs(lore and lore.storyline and lore.storyline.chapters or {}) do
			if row.guideId == view.openChapter then return startChapter(row) end
		end
		return false, "Select a playable guide."
	end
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

function Browser.SetQuery(text)
	if view.tab == "current" then view.details = true end
	setQuery(type(text) == "string" and text or "")
	Browser.Refresh()
end

function Browser.SetTab(tab)
	if not aliases[tab] then return false end
	view.overview, view.details, view.confirmReturn, view.confirmStory = nil, nil, nil, nil
	view.tab, view.story, view.resumeError = aliases[tab], nil, nil
	view.storyPage, view.steps = nil, nil
	setQuery("")
	if view.tab == "achievements" and ns.Catalog then
		local data = library()
		local z = defaultZone(data)
		view.loreScroll, view.navScroll = 0, 0
		if z then openZone(z)
		elseif not data.byKey[view.region] and data.groups[1] then openRegion(data.groups[1])
		else resetLore() end
	end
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
	view.selectedKey, view.error = r.key, nil
	Browser.Refresh()
end

-- Opens Browse Loremaster on a zone; with a guide, on that chapter's storyline with its quests shown.
local function showZone(z, guideId)
	view.tab, view.steps = "achievements", nil
	setQuery("")
	openZone(z, guideId)
	if frame then frame.box:ClearFocus() end
	Browser.Refresh(true)
end

function Browser.SelectGuide(id)
	local z = library().chapters[id]
	if not z or not z.group then return false end
	for _, ch in ipairs(z.chapters) do
		if ch.guideId == id then showZone(z, id) return true end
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

local SEGMENT = { d = "success", h = "quest" }

-- One segment per storyline (or zone): done, current, or not yet.
local function segments(parent, w, h)
	local bar = CreateFrame("Frame", nil, parent)
	bar:SetSize(w, h)
	bar.segs = {}
	return bar
end

local function setSegments(bar, states, gap)
	local n = #states
	gap = gap or 2
	if n * (gap + 2) > bar:GetWidth() then gap = 0 end
	local w = n > 0 and (bar:GetWidth() - gap * (n - 1)) / n or 0
	for i = 1, math.max(n, #bar.segs) do
		local t = bar.segs[i]
		if i <= n then
			if not t then
				t = bar:CreateTexture(nil, "ARTWORK")
				bar.segs[i] = t
			end
			t:ClearAllPoints()
			t:SetPoint("TOPLEFT", bar, "TOPLEFT", (i - 1) * (w + gap), 0)
			t:SetSize(math.max(1, w), bar:GetHeight())
			local r, g, b = color(SEGMENT[states[i]] or "textMuted")
			t:SetColorTexture(r, g, b, states[i] and 1 or 0.3)
			t:Show()
		elseif t then
			t:Hide()
		end
	end
	bar:SetShown(n > 0)
end

-- A leveling card counts chapters like Current Guide: this character's finished chapters, never skips.
local function storyProgress(id, saved)
	local co = ns.Coordinator
	local route = co and co.StoryRoute and lookup("route", co.StoryRoute(id))
	if not route then return end
	local p = { done = 0, total = 0 }
	if saved and saved.story == id and saved.includedStarter and saved.routeId
		and not saved.routeId:match("^route:start%-") and not saved.starter then
		p.done, p.total = 1, 1
	end
	for _, ref in ipairs(route.guides or {}) do
		if lookup("guide", ref.guide) then
			p.total = p.total + 1
			if co.IsDone(ref.guide) == "finished" then p.done = p.done + 1 end
		end
	end
	return p.total > 0 and p or nil
end

local function progressBar(card, p)
	local bar = card.bar
	bar:SetShown(not not p)
	if not p then return end
	local r, g, b = color("textMuted")
	bar.bg:SetColorTexture(r, g, b, 0.3)
	bar.fill:SetColorTexture(color("success"))
	bar.fill:SetShown(p.done > 0)
	bar.fill:SetWidth(math.max(1, bar:GetWidth() * p.done / p.total))
end

local function place(w, parent, y, height, lines)
	w:ClearAllPoints()
	w:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, -y)
	w:SetSize(316, height)
	if lines then w:SetMaxLines(lines) end
end

-- The saved leveling guide and the footer action for the selected card.
local function storyAction(chosen, current, following)
	local saved = current.journey
	if not chosen then return { label = saved and "Switch Leveling Guide" or "Start Leveling Guide" } end
	if not saved then return { label = "Start Leveling Guide", run = "start" } end
	local co = ns.Coordinator
	if chosen ~= saved.story then
		local from = current.journeyTitle or title(lookup("route", saved.routeId)) or "your saved guide"
		return { label = "Switch Leveling Guide", run = "start", confirm = "switch:" .. chosen,
			message = "Replaces " .. from .. " as your leveling guide." }
	end
	if following then return { label = "Open Current Guide", run = "open" } end
	local other = current.guideId or current.routeId or current.story or current.starterActive or liveGuide()
	if not other then return { label = "Resume Leveling Guide", run = "resume" } end
	local pick = co.PreviewResume("leveling")
	local guide = lookup("guide", pick.guideId)
	local zone = guide and library().chapters[pick.guideId]
	local where = guide and (zone and zone.label .. ": " or "") .. title(guide)
		or pick.starter and pick.starter.title or current.journeyTitle
	return { label = "Return to Leveling Guide", run = "resume", confirm = "return:" .. chosen,
		message = where and ("Resumes at " .. where .. ".") or nil }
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
	local current = currentGuide()
	local saved = current.journey
	local savedStory = saved and saved.story
	local following = saved and current.activeMode == "leveling" and current.matchesBookmark
	local count = #w.cards
	local pages = math.max(1, math.ceil(#choices / count))
	w.pages = pages
	if not view.storyPage then
		for i, choice in ipairs(choices) do
			if i <= playable and savedStory == choice.id then view.storyPage = math.ceil(i / count) end
		end
	end
	view.storyPage = math.max(1, math.min(view.storyPage or 1, pages))
	-- Until a card is clicked, the saved guide is selected whenever its card is on this page.
	local chosen = view.story
	if chosen == nil and savedStory then
		for i = (view.storyPage - 1) * count + 1, math.min(view.storyPage * count, playable) do
			if choices[i].id == savedStory then chosen = savedStory end
		end
	end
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
		card.story = not disabled and choice and choice.id or nil
		if disabled then card:Disable() else card:Enable() end
		card:SetShown(choice ~= nil)
		if choice then
			local five = choice.id == "five-zones"
			local active = not disabled and choice.id == chosen
			local mine = not disabled and choice.id == savedStory
			card.active = active and "panelAlt" or nil
			paint(card, card.active or "panel")
			local art = campaignArt[choice.id] or "Browser/" .. choice.id
			card.art:SetTexture(art and ns.Media and ns.Media.Path(art) or nil)
			card.art:SetDesaturated(disabled)
			card.art:SetAlpha(disabled and 0.62 or 1)
			card.text:SetText(choice.title)
			card.text:SetAlpha(disabled and 0.75 or 1)
			card.selected:SetShown(active)
			card.mark:SetShown(active or disabled or mine)
			card.mark:SetWidth(disabled and 144 or 82)
			card.mark.label:SetText(disabled and "Not yet available" or mine and (following and "Current" or "Saved") or "Selected")
			card.mark.token = mine and "quest" or nil
			card.mark.repaint()
			local progress = not disabled and storyProgress(choice.id, saved)
			local achievement, name = storyAchievement(choice.id)
			local credit = progress and achievement and creditText(achievement, "zones")
			card.count:SetShown(not not progress)
			card.count.label:SetText(progress and ("%d/%d chapters"):format(progress.done, progress.total) or "")
			card.count.tip = credit and ("%s: %s (account-wide)"):format(name or "Loremaster", credit) or name
			local counted = progress and math.ceil(card.count.label:GetStringWidth()) + 4 or 0
			card.count:SetWidth(math.max(1, counted))
			card.text:SetWidth(316 - (progress and counted + 10 or 0))
			progressBar(card, progress)
			local note = five and "Start Hyjal at level 30. Until then, follow the Old World story." or ""
			local top = progress and 102 or 89
			local land = p.faction == "Alliance" and "the Eastern Kingdoms" or continent
			card.description:SetShown(not choice.preview)
			place(card.description, card, top, note ~= "" and 32 or 48, note ~= "" and 2 or 3)
			card.description:SetText(five and "Follow Azeroth after the Shattering, from Mount Hyjal to the Twilight Highlands."
				or choice.id == "old-world" and ("Quest across " .. land .. ", following each zone's story from its opening quests to its final chapter.")
				or choice.hint or choice.description or "")
			card.description:SetAlpha(disabled and 0.7 or 1)
			card.preview:SetShown(choice.preview ~= nil)
			place(card.preview, card, top, 160 - top, progress and 4 or 5)
			card.preview:SetText(choice.preview or "")
			place(card.note, card, top + 34, 26)
			card.note:SetText(note)
		end
	end
	local action = storyAction(chosen, current, following)
	if view.confirmStory ~= action.confirm then view.confirmStory = nil end
	local asking = view.confirmStory ~= nil
	w.chosen, w.action = chosen, action
	w.message:SetText(asking and action.message or "")
	w.confirm:SetShown(asking)
	w.cancel:SetShown(asking)
	w.start:SetShown(not asking)
	w.start.text:SetText(action.label)
	w.error:SetShown(not asking)
	w.error:SetText(view.error or (playable == 0 and "The matching leveling guides are not available." or ""))
	w.later:SetShown(view.welcome == true)
	enabled(w.start, action.run ~= nil)
end

---------------------------------------------------------------------------
-- Browse Loremaster: Region > Zone > Storyline > Chapter > Quests
---------------------------------------------------------------------------

local LORE = { NAV = 196, NAV_ROW = 20, NAV_ROWS = 21, HEIGHT = 436 }
LORE.MAIN = K.WIDTH - 24 - LORE.NAV - 10
LORE.INNER = LORE.MAIN - 24
K.LORE = LORE

local function media(name)
	return ns.Media and ns.Media.Path(name) or nil
end

local function tint(t, state)
	local r, g, b = color(SEGMENT[state] or "textMuted")
	t:SetVertexColor(r, g, b, state and 1 or 0.55)
end

local function acquire(owner, kind, make)
	local p = owner.pools[kind]
	if not p then
		p = { used = 0 }
		owner.pools[kind] = p
	end
	p.used = p.used + 1
	if not p[p.used] then p[p.used] = make(owner) end
	return p[p.used]
end

local function releaseAll(owner)
	for _, p in pairs(owner.pools) do
		for i = 1, #p do p[i]:Hide() end
		p.used = 0
	end
end

local function over(widget)
	return widget.IsMouseOver ~= nil and widget:IsMouseOver() == true
end

local function playChapter(r)
	if r then finish(startChapter(r)) end
end

local function playRoute(route)
	if route and ns.Coordinator then finish(ns.Coordinator.StartRoute(route.id, { mode = route.mode })) end
end

local function resume(which)
	if not which or not ns.Coordinator then return end
	if which == "live" then finish(true) return end
	local ok, why = ns.Coordinator.Resume(which)
	finish(ok, why, "resumeError")
end

local W = LORE.INNER
local make = {}

function make.header(m)
	local h = CreateFrame("Frame", nil, m)
	h:SetSize(W, 56)
	h.title = caption(h, "title", "text", 0, 0, W - 150, 22)
	h.summary = caption(h, "small", "textDim", 0, 24, W - 150, 16)
	h.bar = segments(h, W, 6)
	h.bar:SetPoint("TOPLEFT", h, "TOPLEFT", 0, -46)
	h.start = button(h, "Start Loremaster", 140, 26, function(self)
		if self:IsEnabled() then playRoute(self.route) end
	end, true)
	h.start:SetPoint("TOPRIGHT", h, "TOPRIGHT", 0, -2)
	tooltip(h.start, function(self) return self.reason end)
	return h
end

function make.card(m)
	local b = button(m, "", W, 44, function(self)
		if self.zone and view.zone ~= self.zone.key then openZone(self.zone) Browser.Refresh() end
	end)
	b.pill = caption(b, "small", "quest", 10, 6, 52, 16)
	b.pill:SetText("Current")
	b.name = caption(b, "label", "text", 10, 5, 280, 18)
	b.place = caption(b, "small", "textDim", 300, 6, 104, 16)
	b.count = caption(b, "small", "accent", W - 114, 6, 104, 16)
	b.count:SetJustifyH("RIGHT")
	b.bar = segments(b, W - 20, 5)
	b.bar:SetPoint("TOPLEFT", b, "TOPLEFT", 10, -29)
	b.marker = b:CreateTexture(nil, "ARTWORK")
	b.marker:SetSize(3, 44)
	b.marker:SetPoint("LEFT", b, "LEFT")
	return b
end

function make.label(m)
	local h = CreateFrame("Frame", nil, m)
	h:SetSize(W, 18)
	h.text = caption(h, "small", "accent", 0, 2, W, 16)
	return h
end

function make.stories(m)
	local row = CreateFrame("Frame", nil, m)
	row:SetSize(W, 18)
	row.cells = {}
	for i = 1, 2 do
		local cell = button(row, "", W / 2 - 4, 18, function(self)
			if not self.index then return end
			view.storyline, view.openChapter, view.focusGuide, view.error = self.index, nil, nil, nil
			Browser.Refresh()
		end)
		cell:SetPoint("TOPLEFT", row, "TOPLEFT", (i - 1) * (W / 2 + 4), 0)
		cell.label = caption(cell, "small", "text", 8, 1, W / 2 - 96, 16)
		cell.label:SetJustifyV("MIDDLE")
		cell.status = caption(cell, "small", "textDim", W / 2 - 86, 1, 76, 16)
		cell.status:SetJustifyH("RIGHT")
		cell.status:SetJustifyV("MIDDLE")
		row.cells[i] = cell
	end
	return row
end

function make.chapters(m)
	local h = CreateFrame("Frame", nil, m)
	h:SetSize(W, 26)
	h.sec = caption(h, "small", "accent", 0, 6, 118, 16)
	h.sec:SetText("Storyline Chapters")
	h.name = caption(h, "label", "text", 122, 5, W - 330, 18)
	h.count = caption(h, "small", "textDim", W - 200, 6, 96, 16)
	h.count:SetJustifyH("RIGHT")
	h.play = button(h, "Play Storyline", 96, 22, function(self) playChapter(self.row) end, true)
	h.play:SetPoint("TOPRIGHT", h, "TOPRIGHT", 0, -2)
	return h
end

function make.chapter(m)
	local b = button(m, "", W, 22, function(self)
		local id = self.row and self.row.guideId
		if not id then return end
		view.openChapter = view.openChapter ~= id and id or nil
		view.revealChapter, view.error = view.openChapter, nil
		Browser.Refresh()
	end)
	b.caret = b:CreateTexture(nil, "ARTWORK")
	b.caret:SetSize(10, 10)
	b.caret:SetPoint("LEFT", b, "LEFT", 4, 0)
	b.label = caption(b, "small", "text", 20, 3, W - 236, 16)
	b.pill = caption(b, "small", "quest", 0, 3, 52, 16)
	b.pill:SetText("Current")
	b.quests = caption(b, "small", "textDim", W - 164, 3, 100, 16)
	b.quests:SetJustifyH("RIGHT")
	b.play = button(b, "Play", 52, 18, function() playChapter(b.row) end, true)
	b.play:SetPoint("RIGHT", b, "RIGHT", -4, 0)
	local function playable() return b.row ~= nil and b.row.guideId ~= nil and not b.row.complete end
	local function hover() b.play:SetShown(playable() and (over(b) or over(b.play))) end
	b:HookScript("OnEnter", function() b.play:SetShown(playable()) end)
	b:HookScript("OnLeave", hover)
	b.play:HookScript("OnLeave", hover)
	b.hover = hover
	return b
end

function make.quests(m)
	local row = CreateFrame("Frame", nil, m)
	row:SetSize(W, 16)
	row.cells = {}
	local half = (W - 34) / 2
	for i = 1, 2 do
		local cell = CreateFrame("Frame", nil, row)
		cell:SetSize(half - 8, 16)
		cell:SetPoint("TOPLEFT", row, "TOPLEFT", 34 + (i - 1) * half, 0)
		cell.icon = cell:CreateTexture(nil, "ARTWORK")
		cell.icon:SetSize(10, 10)
		cell.icon:SetPoint("LEFT", cell, "LEFT")
		cell.label = caption(cell, "small", "text", 14, 0, half - 22, 16)
		cell.label:SetJustifyV("MIDDLE")
		row.cells[i] = cell
	end
	return row
end

function make.actions(m)
	local a = CreateFrame("Frame", nil, m)
	a:SetSize(W, 32)
	a.zone = button(a, "Play Zone Only", 130, 26, function(self)
		if self:IsEnabled() then playRoute(self.route) end
	end, true)
	a.zone:SetPoint("TOPLEFT", a, "TOPLEFT", 0, -4)
	tooltip(a.zone, function(self) return self.reason end)
	a.continue = button(a, "Continue Guide", 130, 26, function(self) resume(self.which) end)
	return a
end

local function routePick(route)
	local co = ns.Coordinator
	local pick = route and co and co.Pick(route.id, nil, route.mode)
	if not pick or pick.complete then return nil end
	return pick, not (pick.guideId or pick.parked) and (pick.reason or "Guide unavailable.") or nil
end

local function refreshLore()
	local L, data = frame.lore, library()
	local live = liveGuide()
	local info = activeInfo(currentGuide())
	local working = info.zone and info.zone.group and info.zone.group.whole and (info.running or info.resume) and info.zone or nil
	local which = working and (info.running and "live" or info.which)
	local here = working or live and data.chapters[live] or nil
	local g = data.byKey[view.region]
	if not g then
		g = data.groups[1]
		view.region = g and g.id
	end
	local open = g and data.zones[view.zone]
	if open and open.group ~= g then open = nil end
	local sums = {}
	local function summary(z)
		sums[z] = sums[z] or zoneSummary(z)
		return sums[z]
	end

	-- Sidebar: every Loremaster in the achievement panel's order; the open one lists its zones.
	local nav, groups, listed = {}, {}, false
	for _, x in ipairs(data.groups) do
		groups[#groups + 1] = x
		if x == g then listed = true end
	end
	if g and not listed then groups[#groups + 1] = g end
	for _, x in ipairs(groups) do
		local status = x.whole and achievementStatus(x.whole.id)
		nav[#nav + 1] = { kind = "region", group = x, label = x.label, open = x == g,
			current = here ~= nil and here.group == x,
			count = status ~= "Not earned" and status or nil }
		if x == g then
			for _, z in ipairs(x.zones) do
				local s = summary(z)
				nav[#nav + 1] = { kind = "zone", zone = z, label = z.label, open = z == open, current = z == here,
					count = s.total > 0 and ("%d/%d"):format(s.done, s.total) or nil }
			end
		end
	end
	local maxNav = math.max(0, #nav - LORE.NAV_ROWS)
	if view.loreReveal then
		for i, e in ipairs(nav) do
			if e.open and (e.kind == "zone" or not open) then
				if i > (view.navScroll or 0) + LORE.NAV_ROWS then view.navScroll = i - LORE.NAV_ROWS end
				if i <= (view.navScroll or 0) then view.navScroll = i - 1 end
			end
		end
	end
	view.navScroll = math.max(0, math.min(view.navScroll or 0, maxNav))
	for i, b in ipairs(L.nav) do
		local e = nav[view.navScroll + i]
		b.entry = e
		b:SetShown(e ~= nil)
		if e then
			local zone = e.kind == "zone"
			b.big:SetShown(not zone)
			b.small:SetShown(zone)
			local label = zone and b.small or b.big
			label:SetText(e.label)
			-- Gold marks only where the character is playing; the open region reads as a heading.
			local tone = e.current and "quest" or "text"
			label:SetTextColor(color(tone))
			b.count:SetText(e.count or "")
			b.count:SetTextColor(color(e.current and "quest" or "textDim"))
			b.active = zone and e.open and "panelAlt" or nil
			paint(b, b.active or "panel")
			b.marker:SetShown(zone and e.open)
		end
	end
	L.navUp:SetShown(view.navScroll > 0)
	L.navDown:SetShown(view.navScroll < maxNav)

	-- Main pane: a list of blocks scrolled a whole block at a time.
	local blocks, stories, selected, focus, reveal = {}, nil, nil, nil, nil
	local zoneOf
	local function add(kind, h, value)
		blocks[#blocks + 1] = { kind = kind, h = h, value = value, zone = zoneOf }
		return #blocks
	end
	if g then add("header", 64, g) end
	for _, z in ipairs(g and g.zones or {}) do
		zoneOf = z
		local first = add("card", 48, z)
		if z == open then
			stories = storylines(z, live, summary(z))
			local pick = stories[view.storyline or 0]
			if not pick and view.focusGuide then
				for _, st in ipairs(stories) do
					for _, r in ipairs(st.chapters) do
						if not pick and r.guideId == view.focusGuide then pick = st end
					end
				end
			end
			for _, st in ipairs(stories) do if not pick and st.current then pick = st end end
			for _, st in ipairs(stories) do if not pick and not st.done and #st.chapters > 0 then pick = st end end
			selected = pick or stories[1]
			if #stories > 0 then
				add("label", 20, "Storylines")
				local rows = math.ceil(#stories / 2)
				for i = 1, rows do add("stories", 20, { stories[i], stories[i + rows] }) end
			end
			if selected then
				add("chapters", 30, selected)
				if #selected.chapters == 0 then add("empty", 20, "Not in the guide yet.") end
				for _, r in ipairs(selected.chapters) do
					local at = add("chapter", 24, r)
					if r.guideId and view.openChapter == r.guideId then
						local qs = questList(r)
						local n = math.ceil(#qs / 2)
						if n == 0 then add("empty", 20, "No quests to turn in.") end
						for i = 1, n do add("quests", 16, { qs[i], qs[i + n] }) end
						if view.revealChapter == r.guideId then reveal = { at, #blocks } end
					end
				end
			end
			local pick, why = routePick(z.route)
			local cont = z == working and which or nil
			if pick or cont then add("actions", 36, { route = pick and z.route, reason = why, which = cont }) end
			focus = { first, #blocks }
		end
		-- Space between zone panels.
		blocks[#blocks].h = blocks[#blocks].h + 10
	end
	local height = LORE.HEIGHT - 16
	local function fits(from, to)
		local y = 0
		for i = from, to do y = y + blocks[i].h end
		return y <= height
	end
	local maxScroll, total = 0, 0
	for i = #blocks, 1, -1 do
		total = total + blocks[i].h
		if total > height then maxScroll = i break end
	end
	local scroll = view.loreScroll or 0
	if view.loreReveal then
		scroll = focus and not fits(1, focus[2]) and focus[1] - 1 or 0
	elseif reveal then
		while scroll < reveal[1] - 1 and not fits(scroll + 1, reveal[2]) do scroll = scroll + 1 end
	end
	scroll = math.max(0, math.min(scroll, maxScroll))
	view.loreScroll, view.loreReveal, view.revealChapter = scroll, nil, nil
	view.lore = { region = g, zone = open, nav = nav, storylines = stories, storyline = selected, blocks = blocks }

	local m = L.main
	local render = {}
	function render.header(x)
		local h = acquire(m, "header", make.header)
		h.title:SetText(x.whole and x.whole.label or x.label)
		local _, earned, done, count = achievementStatus(x.whole and x.whole.id)
		local storyDone, storyTotal, segs = 0, 0, {}
		for _, z in ipairs(x.zones) do
			local s = summary(z)
			if s.total > 0 then
				storyDone, storyTotal = storyDone + s.done, storyTotal + s.total
				segs[#segs + 1] = s.earned and "d" or z == here and "h" or false
			end
		end
		local parts = {}
		if count then parts[1] = ("%d of %d zones earned"):format(done, count)
		elseif earned then parts[1] = "Earned" end
		if storyTotal > 0 then parts[#parts + 1] = ("%d of %d storylines"):format(storyDone, storyTotal) end
		h.summary:SetText(table.concat(parts, "  ·  "))
		setSegments(h.bar, segs)
		local route = x.whole and x.whole.route
		local pick, why = routePick(route)
		h.start.route, h.start.reason = route, why
		h.start:SetShown(pick ~= nil)
		enabled(h.start, pick ~= nil and why == nil)
		return h
	end
	function render.card(z)
		local b = acquire(m, "card", make.card)
		local s = summary(z)
		local current = z == here
		b.zone = z
		b.pill:SetShown(current)
		b.name:ClearAllPoints()
		b.name:SetPoint("TOPLEFT", b, "TOPLEFT", current and 66 or 10, -5)
		b.name:SetWidth(current and 224 or 280)
		b.name:SetText(s.title)
		b.place:SetText(s.title ~= z.label and z.label or "")
		b.count:SetText(s.total > 0 and ("%d/%d storylines"):format(s.done, s.total) or "")
		local list = z == open and stories or current and storylines(z, live, s) or s.list
		local segs = {}
		for _, st in ipairs(list) do
			if not st.other then segs[#segs + 1] = st.done and "d" or st.current and "h" or false end
		end
		setSegments(b.bar, segs)
		b.active = z == open and "panelAlt" or nil
		paint(b, b.active or "panel")
		b.marker:SetShown(z == open)
		b.marker:SetColorTexture(color("accent"))
		return b
	end
	function render.label(value)
		local h = acquire(m, "label", make.label)
		h.text:SetText(value)
		h.text:SetTextColor(color("accent"))
		return h
	end
	function render.empty(value)
		local h = acquire(m, "empty", make.label)
		h.text:SetText(value)
		h.text:SetTextColor(color("textMuted"))
		return h
	end
	function render.stories(pair)
		local row = acquire(m, "stories", make.stories)
		for i, cell in ipairs(row.cells) do
			local st = pair[i]
			cell:SetShown(st ~= nil)
			cell.index = st and st.index
			if st then
				cell.label:SetText(st.name)
				cell.label:SetTextColor(color(st.other and "textDim" or "text"))
				cell.status:SetText(st.done and "Done" or st.current and "In progress" or "")
				cell.status:SetTextColor(color(st.done and "success" or "quest"))
				cell.active = st == selected and "panelAlt" or nil
				paint(cell, cell.active or "panel")
			end
		end
		return row
	end
	function render.chapters(st)
		local h = acquire(m, "chapters", make.chapters)
		h.name:SetText(st.name)
		local done, first = 0, nil
		for _, r in ipairs(st.chapters) do
			if r.complete then done = done + 1 elseif not first and r.guideId then first = r end
		end
		h.count:SetText(#st.chapters > 0 and ("%d/%d chapters"):format(done, #st.chapters) or "")
		h.play.row = first
		h.play:SetShown(first ~= nil)
		return h
	end
	function render.chapter(r)
		local b = acquire(m, "chapter", make.chapter)
		b.row = r
		b.caret:SetTexture(media(r.guideId and view.openChapter == r.guideId and "UI/chevron-down" or "UI/chevron-right"))
		tint(b.caret, nil)
		b.label:SetText(r.label)
		b.pill:SetShown(r.active == true)
		b.pill:ClearAllPoints()
		b.pill:SetPoint("TOPLEFT", b, "TOPLEFT", 20 + math.min(b.label:GetStringWidth() or 0, W - 236) + 6, -3)
		local status = r.status or ""
		b.quests:SetText(status:match("^%d+/%d+$") and (status .. " quests") or status == "Unavailable" and status or "")
		b.quests:SetTextColor(color(r.complete and "success" or r.active and "quest" or "textDim"))
		b.active = r.active and "panelAlt" or nil
		paint(b, b.active or "panel")
		b.hover()
		return b
	end
	function render.quests(pair)
		local row = acquire(m, "quests", make.quests)
		for i, cell in ipairs(row.cells) do
			local q = pair[i]
			cell:SetShown(q ~= nil)
			cell.state = q and q.state
			if q then
				cell.icon:SetTexture(media(q.state == "d" and "UI/check" or "UI/disc-16"))
				cell.icon:SetSize(q.state and 10 or 6, q.state and 10 or 6)
				tint(cell.icon, q.state)
				cell.label:SetText(q.name)
				cell.label:SetTextColor(color(q.state == "d" and "success" or q.state == "h" and "quest" or "textDim"))
			end
		end
		return row
	end
	function render.actions(value)
		local a = acquire(m, "actions", make.actions)
		a.zone.route, a.zone.reason = value.route, value.reason
		a.zone:SetShown(value.route ~= nil)
		enabled(a.zone, value.route ~= nil and value.reason == nil)
		a.continue.which = value.which
		a.continue:SetShown(value.which ~= nil)
		a.continue:ClearAllPoints()
		a.continue:SetPoint("TOPLEFT", a, "TOPLEFT", value.route and 138 or 0, -4)
		return a
	end
	releaseAll(m)
	local y = 8
	local spans, order = {}, {}
	for i = scroll + 1, #blocks do
		local block = blocks[i]
		if y + block.h > LORE.HEIGHT - 8 then break end
		local w = render[block.kind](block.value)
		w:ClearAllPoints()
		w:SetPoint("TOPLEFT", m, "TOPLEFT", 12, -y)
		w:Show()
		local z = block.zone
		if z then
			if not spans[z] then spans[z] = { top = y } order[#order + 1] = z end
			spans[z].bottom = y + w:GetHeight()
		end
		y = y + block.h
	end
	-- Each zone, with its open storylines and chapters, sits in its own bordered panel.
	for _, z in ipairs(order) do
		local box = acquire(m, "box", function(owner)
			local f = CreateFrame("Frame", nil, owner)
			if ns.Theme and ns.Theme.Border then ns.Theme.Border(f, "accent") end
			return f
		end)
		local s = spans[z]
		box:ClearAllPoints()
		box:SetPoint("TOPLEFT", m, "TOPLEFT", 5, -(s.top - 4))
		box:SetSize(LORE.MAIN - 10, s.bottom - s.top + 8)
		box:Show()
	end
	L.up:SetShown(scroll > 0)
	L.down:SetShown(scroll < maxScroll)
	local err = view.error or view.resumeError
	L.error:SetShown(err ~= nil)
	L.error.text:SetText(err or "")
end

local function buildLore(f)
	local L = CreateFrame("Frame", nil, f)
	L:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -CONTENT_TOP)
	L:SetSize(K.WIDTH - 24, LORE.HEIGHT)
	local side = panel(L, 0, 0, LORE.NAV, LORE.HEIGHT)
	side:EnableMouseWheel(true)
	side:SetScript("OnMouseWheel", function(_, delta)
		view.navScroll = (view.navScroll or 0) - delta * 3
		Browser.Refresh()
	end)
	L.nav = {}
	for i = 1, LORE.NAV_ROWS do
		local b = button(side, "", LORE.NAV - 12, LORE.NAV_ROW - 1, function(self)
			local e = self.entry
			if not e then return end
			if e.kind == "zone" then openZone(e.zone) else openRegion(e.group) end
			Browser.Refresh()
		end)
		b:SetPoint("TOPLEFT", side, "TOPLEFT", 6, -8 - (i - 1) * LORE.NAV_ROW)
		b.big = caption(b, "label", "text", 8, 1, 120, LORE.NAV_ROW - 2)
		b.small = caption(b, "small", "text", 18, 2, 112, LORE.NAV_ROW - 3)
		b.big:SetJustifyV("MIDDLE")
		b.small:SetJustifyV("MIDDLE")
		b.count = caption(b, "small", "textDim", LORE.NAV - 66, 2, 50, LORE.NAV_ROW - 3)
		b.count:SetJustifyH("RIGHT")
		b.count:SetJustifyV("MIDDLE")
		b.marker = b:CreateTexture(nil, "ARTWORK")
		b.marker:SetSize(3, LORE.NAV_ROW - 1)
		b.marker:SetPoint("LEFT", b, "LEFT")
		local function marker() b.marker:SetColorTexture(color("accent")) end
		marker()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(marker) end
		L.nav[i] = b
	end
	local main = panel(L, LORE.NAV + 10, 0, LORE.MAIN, LORE.HEIGHT)
	main.pools = {}
	main:EnableMouseWheel(true)
	main:SetScript("OnMouseWheel", function(_, delta)
		view.loreScroll = (view.loreScroll or 0) - delta * 2
		Browser.Refresh()
	end)
	L.main = main
	local function arrow(parent, name, point, y)
		local t = parent:CreateTexture(nil, "OVERLAY")
		t:SetSize(12, 12)
		t:SetTexture(media(name))
		t:SetPoint(point, parent, point, -4, y)
		local function repaint() t:SetVertexColor(color("accent")) end
		repaint()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(repaint) end
		return t
	end
	L.navUp, L.navDown = arrow(side, "UI/chevron-up", "TOPRIGHT", -2), arrow(side, "UI/chevron-down", "BOTTOMRIGHT", 2)
	L.up, L.down = arrow(main, "UI/chevron-up", "TOPRIGHT", -2), arrow(main, "UI/chevron-down", "BOTTOMRIGHT", 2)
	L.error = panel(main, 12, LORE.HEIGHT - 32, LORE.INNER, 26, "panelAlt")
	L.error:SetFrameLevel(main:GetFrameLevel() + 20)
	L.error.text = caption(L.error, "small", "accent", 8, 5, LORE.INNER - 16, 16)
	return L
end

---------------------------------------------------------------------------
-- Current Guide: the active itinerary, independent of the saved return route.
---------------------------------------------------------------------------
local overview = {}

local function position(w, parent, x, y, width, height)
	w:ClearAllPoints()
	w:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
	w:SetSize(width, height)
end

local function returnKey(current, info)
	if not info.returning then return end
	local saved = current.journey
	return table.concat({ current.routeId or "", info.guideId or "", saved.story or "",
		saved.routeId or "", info.destination or "", info.resumeDetail or "" }, "\n")
end

local function resumeClick(self)
	if not self:IsVisible() or not ns.Coordinator then return end
	local current = currentGuide()
	local info = activeInfo(current)
	local key = returnKey(current, info)
	local h = frame.hero
	if key ~= h.returnKey or (info.which or "current") ~= h.resume.which then
		view.confirmReturn = nil
		Browser.Refresh()
		return
	end
	if key and not info.finished then
		if self == h.resume then
			view.confirmReturn = key
			Browser.Refresh()
			return
		end
		if view.confirmReturn ~= key then return end
	end
	view.confirmReturn = nil
	local ok, why = ns.Coordinator.Resume(h.resume.which)
	finish(ok, why, "resumeError")
end

local function overviewClick(self)
	local state, row = view.overview, self.row
	if not state or not row then return end
	if row.jump then
		state.offset, state.selected = row.jump - 1, row.zone
	elseif row.key then
		state.open[row.key] = not row.open
	else return end
	overview.draw(frame.overview, state)
end

local function overviewRow(parent)
	local b = button(parent, "", 1, 1, overviewClick)
	b.label = caption(b, "body", "text", 0, 0, 1, 1)
	b.label:SetJustifyV("MIDDLE")
	b.status = caption(b, "small", "quest", 0, 0, 1, 1)
	b.status:SetJustifyV("MIDDLE")
	b.count = caption(b, "small", "textDim", 0, 0, 1, 1)
	b.count:SetJustifyV("MIDDLE")
	b.count:SetJustifyH("RIGHT")
	b.icon = b:CreateTexture(nil, "ARTWORK")
	tooltip(b, function(self) return self.row and self.row.label end)
	return b
end

local function putRow(parent, row, x, y, width, height)
	local b = acquire(parent, "row", overviewRow)
	local indent = row.indent or 8
	local reserve = row.count and (row.jump and 44 or 114) or 0
	local space = width - indent - reserve - (row.status and 68 or 0) - 12
	b.row, b.active = row, row.highlight and "panelAlt" or nil
	position(b, parent, x, y, width, height)
	paint(b, b.active or "panel")
	b.label:SetText(row.label)
	b.label:SetTextColor(color(row.tone or "text"))
	position(b.label, b, indent, 0, space, height)
	b.status:SetText(row.status or "")
	b.status:SetTextColor(color(row.status == "Done" and "success" or "quest"))
	position(b.status, b, indent + math.min(space, b.label:GetStringWidth() or 0) + 6, 0, 66, height)
	b.count:SetText(row.count or "")
	position(b.count, b, width - reserve - 6, 0, math.max(1, reserve), height)
	b.count:SetTextColor(color(row.jump and row.tone or "textDim"))
	b.icon:SetShown(row.icon ~= nil)
	if row.icon then
		position(b.icon, b, indent - 15, (height - 10) / 2, 10, 10)
		b.icon:SetTexture(media("UI/" .. row.icon))
		tint(b.icon, row.mark)
	end
	b:Show()
end

local function overviewBlocks(state)
	local blocks, focus = {}, nil
	local function add(row)
		blocks[#blocks + 1] = row
		return #blocks
	end
	local function disclosure(row, key, default)
		row.key = key
		if state.open[key] == nil then state.open[key] = default or false end
		row.open = state.open[key]
		row.icon = row.open and "chevron-down" or "chevron-right"
		add(row)
		return row.open
	end
	local function questRows(r, active, key, group)
		local quests = questList(r, active and state.quest)
		if #quests == 0 then
			add({ label = "No quests to turn in.", zone = group, indent = 56, tone = "textDim" })
			return
		end
		local first, last = 1, #quests
		local short = active and last > 5 and not state.open[key]
		if short then
			for i, q in ipairs(quests) do
				if q.state == "h" then first = math.max(1, i - 1) break end
			end
			last = math.min(last, first + 2)
		end
		for i = first, last do
			local q = quests[i]
			local mark = q.state
			if not active and mark == "h" then mark = nil end
			local at = add({ label = q.name, zone = group, indent = 58, mark = mark,
				icon = mark == "d" and "check" or mark == "h" and "chevron-right" or "disc-16",
				tone = SEGMENT[mark] or "textDim" })
			if mark == "h" then focus = at end
		end
		if active and #quests > 5 then
			add({ key = key, open = not short, zone = group, indent = 58, tone = "accent",
				label = short and ("Show all %d quests"):format(#quests) or "Show fewer quests" })
		end
	end
	for i, group in ipairs(state.groups) do
		local here = group == state.current
		group.at = add({ label = group.title, count = group.count, zone = group, heading = true,
			highlight = true, status = here and "Current" or nil, tone = "accent" })
		for _, st in ipairs(group.stories) do
			local key = i .. ":" .. st.index
			local row = { label = st.name, count = st.count, zone = group, indent = 23,
				status = st.current and "Current" or st.finished and "Done" or nil,
				tone = st.current and "quest" or "text" }
			if disclosure(row, key, st.current) then
				for j, r in ipairs(st.chapters) do
					local active = st.current and r.active
					local status = r.status or ""
					local ch = { label = r.label, indent = 40, zone = group, highlight = active,
						tone = active and "quest" or r.complete and "success" or "text",
						count = status:match("^%d+/%d+$") and status .. " quests" or status }
					local chapterKey = key .. ":" .. j
					if disclosure(ch, chapterKey, active) then questRows(r, active, chapterKey .. ":all", group) end
					if active and not focus then focus = #blocks end
				end
			end
		end
	end
	return blocks, focus
end

function overview.draw(o, state)
	local blocks, focus = overviewBlocks(state)
	local m, side = o.main, o.side
	releaseAll(m)
	releaseAll(side)
	local height = m:GetHeight() - 16
	local function size(i) return blocks[i].heading and 32 or 22 end
	local max, used = 0, 0
	for i = #blocks, 1, -1 do
		used = used + size(i)
		if used > height then max = i break end
	end
	if state.reveal then
		state.selected = state.current
		state.offset = state.current and state.current.at - 1 or 0
		if focus then state.offset = math.max(state.offset, focus - math.floor(height / 22) + 2) end
	end
	state.offset = math.min(max, math.max(0, state.offset))
	local y, box, top = 8, nil, nil
	for i = state.offset + 1, #blocks do
		local row = blocks[i]
		if y + size(i) > height + 8 then break end
		if row.heading or not box then
			if box then y = y + 10 end
			top = y
			box = acquire(m, "box", function(parent)
				local b = CreateFrame("Frame", nil, parent)
				if ns.Theme and ns.Theme.Border then ns.Theme.Border(b, "accent") end
				return b
			end)
			box:Show()
		end
		putRow(m, row, 10, y, m:GetWidth() - 20, 22)
		y = y + 22
		position(box, m, 5, top - 4, m:GetWidth() - 10, y - top + 8)
	end
	o.up:SetShown(state.offset > 0)
	o.down:SetShown(state.offset < max)
	if state.nav then
		local n = math.floor((side:GetHeight() - 60) / 24)
		if state.reveal then state.navOffset = (state.current and state.current.index or 1) - n end
		state.navOffset = math.max(0, math.min(#state.groups - n, state.navOffset))
		for i = 1, n do
			local g = state.groups[state.navOffset + i]
			if not g then break end
			putRow(side, { label = g.label, count = g.short, zone = g, jump = g.at,
				tone = g == state.current and "quest" or "text", highlight = g == state.selected },
				4, 24 + (i - 1) * 24, LORE.NAV - 8, 24)
		end
	end
	state.reveal = nil
end

local function overviewModel(info, current, rows)
	local state = view.overview
	local id = (current.routeId or "") .. ":" .. (info.guideId or "")
	if not state or state.id ~= id then
		state = { id = id, open = {}, offset = 0, navOffset = 0, reveal = true }
		view.overview = state
	end
	state.groups, state.current, state.quest = {}, nil, info.quest
	local function group(z, label)
		local g = { zone = z, label = label, title = label, index = #state.groups + 1, rows = {}, stories = {} }
		state.groups[g.index] = g
		return g
	end
	local parts, unit, active = {}, "chapters", nil
	if current.matchesBookmark and current.journey.includedStarter and current.routeId
		and not current.routeId:match("^route:start%-") and not current.starterActive then
		local starter = group(nil, "Starting zone")
		starter.count, starter.short = "Done", "1/1"
		parts[1] = "d"
	end
	local last
	for _, r in ipairs(rows) do
		if r.kind == "chapter" then
			local zone = r.zone
			if not last or last.zone ~= zone then
				last = group(zone, zone and zone.label or info.leveling and "Introduction" or "Chapters")
			end
			last.rows[#last.rows + 1] = r
			if r.guideId == info.guideId then active, state.current = r, last end
			parts[#parts + 1] = r.complete and "d" or r.active and "h" or false
		end
	end
	for _, g in ipairs(state.groups) do
		if #g.rows > 0 then
			local z = g.zone or { label = g.label }
			local summary = zoneSummary(z)
			if summary.title ~= g.label then g.title = summary.title .. "  ·  " .. g.label end
			local list = storylines(z, info.guideId, summary, g.rows)
			local done, mapped, completed = 0, 0, 0
			for _, st in ipairs(list) do
				local n = #st.chapters
				if n > 0 then
					local finished = 0
					for _, r in ipairs(st.chapters) do if r.complete then finished = finished + 1 end end
					st.count = ("%d/%d %s"):format(finished, n, n == 1 and "chapter" or "chapters")
					st.finished = finished == n
					if not st.other then
						mapped = mapped + 1
						if st.finished then done = done + 1 end
					end
					g.stories[#g.stories + 1] = st
				end
			end
			table.sort(g.stories, function(a, b)
				local x, y = a.chapters[1].number, b.chapters[1].number
				if x == y then return a.index < b.index end
				return x < y
			end)
			for _, r in ipairs(g.rows) do if r.complete then completed = completed + 1 end end
			g.mapped = mapped
			g.short = mapped > 0 and ("%d/%d"):format(done, mapped) or ("%d/%d"):format(completed, #g.rows)
			g.count = g.short .. (mapped > 0 and " storylines" or " chapters")
		end
	end
	state.nav = info.leveling or #state.groups > 1
	if not info.route and active then
		parts, unit = {}, "quests"
		if knownProgress(active.ind and active.ind.completion) then
			for i, q in ipairs(questList(active, info.quest)) do parts[i] = q.state or false end
		end
	elseif not state.nav and state.current and state.current.mapped > 0 then
		parts, unit = {}, "storylines"
		for _, st in ipairs(state.current.stories) do
			if not st.other then parts[#parts + 1] = st.finished and "d" or st.current and "h" or false end
		end
	end
	state.parts, state.unit = parts, unit
	state.selected = state.groups[state.selected and state.selected.index or 0] or state.current
	return state
end

function overview.refresh(f, info, current, rows)
	local o = f.overview
	local state = overviewModel(info, current, rows)
	local currentZone = state.current and state.current.title
	local region = info.zone and info.zone.group and info.zone.group.label
	local label = info.leveling and "Leveling guide" or not info.route and "Chapter only"
		or state.nav and "Loremaster guide" or "Zone only"
	local name = current.storyTitle or (info.leveling and title(info.route)) or region
	o.scope:SetText(label .. (name and "  ·  " .. name or ""))
	o.title:SetText(state.nav and currentZone and "Current zone: " .. currentZone
		or info.route and currentZone or info.title or "Guide complete")
	local done = 0
	for _, status in ipairs(state.parts) do if status == "d" then done = done + 1 end end
	o.count:SetText(#state.parts > 0 and ("%d/%d %s complete"):format(done, #state.parts, state.unit) or "")
	setSegments(o.bar, state.parts)
	local top = info.resume and 54 or 0
	local x = state.nav and LORE.NAV + 10 or 0
	position(o.header, o, 0, top, K.WIDTH - 24, 70)
	top = top + 78
	position(o.side, o, 0, top, LORE.NAV, LORE.HEIGHT - top)
	o.side:SetShown(state.nav)
	position(o.main, o, x, top, K.WIDTH - 24 - x, LORE.HEIGHT - top)
	overview.draw(o, state)
end

function overview.build(f)
	local o = CreateFrame("Frame", nil, f.library)
	position(o, f.library, 12, CONTENT_TOP, K.WIDTH - 24, LORE.HEIGHT)
	o.header = panel(o, 0, 0, K.WIDTH - 24, 70, "panelAlt")
	o.scope = caption(o.header, "small", "accent", 12, 7, 470, 17)
	o.title = caption(o.header, "title", "text", 12, 25, 715, 25)
	o.count = caption(o.header, "small", "textDim", 488, 7, 244, 17)
	o.count:SetJustifyH("RIGHT")
	o.bar = segments(o.header, K.WIDTH - 48, 8)
	o.bar:SetPoint("BOTTOMLEFT", o.header, "BOTTOMLEFT", 12, 9)
	o.side = panel(o, 0, 0, LORE.NAV, 1)
	o.main = panel(o, 0, 0, LORE.MAIN, 1)
	o.main.pools, o.side.pools = {}, {}
	caption(o.side, "small", "accent", 10, 5, 130, 18):SetText("Zones")
	o.jump = button(o.side, "Go to current", LORE.NAV - 16, 24, function()
		local state = view.overview
		state.reveal, state.open = true, {}
		overview.draw(o, state)
	end)
	o.jump:SetPoint("BOTTOMLEFT", o.side, "BOTTOMLEFT", 8, 6)
	o.side:EnableMouseWheel(true)
	o.side:SetScript("OnMouseWheel", function(_, delta)
		local state = view.overview
		state.navOffset = state.navOffset - delta * 2
		overview.draw(o, state)
	end)
	for _, dir in ipairs({ "up", "down" }) do
		local icon = o.main:CreateTexture(nil, "OVERLAY")
		icon:SetSize(10, 10)
		icon:SetTexture(media("UI/chevron-" .. dir))
		local point = dir == "up" and "TOPRIGHT" or "BOTTOMRIGHT"
		icon:SetPoint(point, o.main, point, -2, dir == "up" and -1 or 1)
		o[dir] = icon
	end
	f.overview = o
	f.details = button(f.nav, "Details", 118, 26, function()
		view.details, view.steps, view.confirmReturn = not view.details, nil, nil
		setQuery("")
		Browser.Refresh(true)
	end)
	f.details:SetPoint("TOPRIGHT", f.nav, "TOPRIGHT", 0, 0)
end

function Browser.Refresh(reveal)
	if not frame or not frame:IsShown() then return end
	local f = frame
	local cards = view.welcome or view.tab == "routes"
	f.welcome:SetShown(cards == true)
	local lore = view.tab == "achievements"
	f.details:Hide()
	f.library:SetShown(not cards and not lore)
	f.lore:SetShown(not cards and lore)
	f.nav:SetShown(not view.welcome)
	for id, tab in pairs(f.tabs) do
		tab.active = id == view.tab and "panelAlt" or nil
		paint(tab, tab.active or "panel")
	end
	if cards then refreshCards() return end
	if lore then refreshLore() return end

	local current = currentGuide()
	local info = view.tab == "current" and activeInfo(current) or {}
	local landing = not (info.title or info.resume or info.finished)
	local resume, which = info.resume, info.which
	local rows = not landing and Browser.Rows(info) or {}
	local available = not landing and (#rows > 0 or view.steps or view.query ~= "")
	local show = available and not view.details and not view.steps
	f.details:SetShown(not not available)
	f.details.text:SetText(show and "Details" or "Overview")
	f.overview:SetShown(not not show)
	f.body:SetShown(not landing and not show)
	f.landing:SetShown(landing)
	local h = f.hero
	h:SetShown(not show or resume ~= nil)
	h.returnKey = returnKey(current, info)
	if view.confirmReturn ~= h.returnKey then view.confirmReturn = nil end
	h.confirm:SetShown(view.confirmReturn ~= nil)
	h.cancel:SetShown(view.confirmReturn ~= nil)
	h.resume:SetShown(resume ~= nil and not view.confirmReturn)
	h.resume.text:SetText(resume or "")
	h.resume.which = which
	h:SetHeight(show and 46 or 88)
	h.scope:SetWidth(view.confirmReturn and 392 or 480)
	h.title:SetWidth(view.confirmReturn and 392 or resume and 484 or K.WIDTH - 58)
	h.title:SetShown(not show)
	h.detail:SetShown(not show)
	position(h.returnPoint, h, 14, show and 24 or 69, show and 392 or 714, 18)
	h.returnPoint:SetText(view.resumeError or (resume and info.resumeDetail and
		((info.returning and "Resume in " or "") .. info.resumeDetail)) or "")
	if show then
		h.scope:SetText(info.returning and (current.journeyTitle or title(lookup("route", current.journey.routeId))
			or "Saved leveling guide") or current.parked and "Guide paused" or "Saved guide")
		overview.refresh(f, info, current, rows)
		view.selected, view.preview = nil, nil
		for _, r in ipairs(rows) do
			if r.guideId and r.guideId == info.guideId then view.selected = r break end
		end
		view.selectedKey = view.selected and view.selected.key
		return
	end
	local preview = current.preview or not info.hasCurrent and current.journeyPreview
	local story = current.storyTitle or not info.hasCurrent and current.journeyTitle
	local scope = story and ("Leveling guide  |  " .. story) or info.caption or "Guide Library"
	if not landing then
		local storyId = current.story or not info.hasCurrent and current.journey and current.journey.story
		local finish = info.route and info.route.endCondition
		local id = storyAchievement(storyId) or finish and finish.type == "achievement" and finish.value
		local credit = achievementStatus(id)
		if credit then scope = scope .. "  |  Loremaster: " .. credit end
	end
	f.hero.scope:SetText(scope)
	f.hero.detail:SetWidth(resume and 484 or K.WIDTH - 58)
	f.hero.title:SetText(info.title or (info.finished and "Guide complete" or "Choose a guide"))
	f.hero.detail:SetText(view.resumeError or preview
		or ((info.running and "Currently following" or current.parked and "Guide paused"
			or current.waiting and "Waiting to continue" or info.resume and "Saved guide" or "")
			.. (info.zone and ("  |  " .. info.zone.label) or "")
			.. (info.successor and ("  |  Next: " .. info.successor) or "")
		))
	h.detail:SetHeight(resume and 15 or 32)
	if landing then view.selected, view.preview = nil, nil return end

	local selected, selectedAt
	for i, r in ipairs(rows) do if r.key == view.selectedKey then selected, selectedAt = r, i break end end
	if not selected then
		if view.query == "" then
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
	f.listTitle:SetText(steps and "Chapter steps" or info.route and "Guide chapters" or info.zone and info.zone.label or "Guide chapters")
	f.hint:SetText(steps and "Search steps or quest ID" or "Search chapters or quest ID")
	f.hint:SetShown(f.box:GetText() == "")
	f.prev:SetShown(view.scroll > 0)
	f.more:SetShown(view.scroll < maxScroll)

	local p = steps and { scope = steps.label, label = selected and selected.label or "No matches",
			next = selected and selected.status, detail = selected and (selected.detail or selected.status) or "Try a different search." }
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
			view.story, view.error, view.confirmStory = self.story, nil, nil
			Browser.Refresh()
		end)
		card:SetPoint("TOPLEFT", w, "TOPLEFT", x, -y)
		card.art = landscape(card, 58, 34)
		if ns.Theme and ns.Theme.Border then ns.Theme.Border(card, "accent") end
		card.selected = card:CreateTexture(nil, "ARTWORK", nil, 1)
		card.selected:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT")
		card.selected:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT")
		card.selected:SetHeight(3)
		local function selectedPaint() card.selected:SetColorTexture(color("accent")) end
		selectedPaint()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(selectedPaint) end
		-- Progress widgets keep their tooltips but still act as part of the card.
		function card.pass(widget)
			widget:SetScript("OnClick", function() card:Click() end)
			widget:SetScript("OnEnter", function() if card:IsEnabled() then paint(card, "panelAlt") end end)
			widget:SetScript("OnLeave", function() card:GetScript("OnLeave")(card) end)
		end
		card.mark = CreateFrame("Frame", nil, card)
		card.mark:SetSize(82, 24)
		card.mark:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -8)
		local bg = card.mark:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.03, 0.04, 0.06, 0.94)
		card.mark.label = text(card.mark, "label")
		card.mark.label:SetAllPoints()
		card.mark.label:SetJustifyH("CENTER")
		local edges = ns.Theme and ns.Theme.Border and ns.Theme.Border(card.mark, "quest") or {}
		function card.mark.repaint()
			local token = card.mark.token
			if token then card.mark.label:SetTextColor(color(token)) else card.mark.label:SetTextColor(1, 1, 1, 1) end
			for _, edge in ipairs(edges) do edge:SetShown(token ~= nil) end
		end
		card.mark.repaint()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(card.mark.repaint) end
		card.text:ClearAllPoints()
		card.text:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -64)
		card.text:SetSize(316, 20)
		card.text:SetWordWrap(false)
		local function cardFont() if ns.Theme then card.text:SetFont(ns.Theme.Font("title")) end end
		cardFont()
		if ns.Theme and ns.Theme.Repaint then ns.Theme.Repaint(cardFont) end
		card.text:SetJustifyH("LEFT")
		card.count = CreateFrame("Button", nil, card)
		card.count:SetPoint("TOPRIGHT", card, "TOPRIGHT", -12, -64)
		card.count:SetSize(1, 20)
		card.count.label = text(card.count, "label", "text")
		card.count.label:SetAllPoints()
		card.count.label:SetJustifyH("RIGHT")
		card.pass(card.count)
		tooltip(card.count, function(self) return self.tip end)
		card.bar = CreateFrame("Frame", nil, card)
		card.bar:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -90)
		card.bar:SetSize(316, 6)
		card.bar.bg = card.bar:CreateTexture(nil, "BACKGROUND")
		card.bar.bg:SetAllPoints(card.bar)
		card.bar.fill = card.bar:CreateTexture(nil, "ARTWORK")
		card.bar.fill:SetPoint("TOPLEFT", card.bar, "TOPLEFT")
		card.bar.fill:SetPoint("BOTTOMLEFT", card.bar, "BOTTOMLEFT")
		card.description = caption(card, "body", "text", 12, 89, 316, 48, 3)
		card.preview = caption(card, "label", "accent", 12, 89, 316, 71, 5)
		card.note = caption(card, "small", "textDim", 12, 123, 316, 26, 2)
		w.cards[i] = card
	end
	local function turnStory(delta)
		local page = view.storyPage + delta
		if page < 1 or page > w.pages then return end
		view.storyPage, view.story, view.error, view.confirmStory = page, nil, nil, nil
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
	local function act(self)
		if not self:IsVisible() or not self:IsEnabled() or not ns.Coordinator then return end
		local seen = w.action
		Browser.Refresh()
		local action, story = w.action, w.chosen
		if not seen or not action or not action.run or action.run ~= seen.run or action.confirm ~= seen.confirm then return end
		if action.confirm and view.confirmStory ~= action.confirm then
			if self ~= w.start then return end
			view.confirmStory = action.confirm
			Browser.Refresh()
			return
		end
		view.confirmStory = nil
		if action.run == "open" then Browser.SetTab("current")
		elseif action.run == "resume" then finish(ns.Coordinator.Resume("leveling"))
		elseif story then finish(ns.Coordinator.StartStory(story)) end
	end
	w.start = button(w, "Start Leveling Guide", 188, 32, act, true)
	w.start:SetPoint("BOTTOMRIGHT", w, "BOTTOMRIGHT", -20, 14)
	-- Confirm sits outside the start button, so a fast double click cannot confirm.
	w.confirm = button(w, "Confirm", 94, 32, act, true)
	w.confirm:SetPoint("BOTTOMRIGHT", w, "BOTTOMRIGHT", -214, 14)
	w.cancel = button(w, "Cancel", 100, 32, function()
		view.confirmStory = nil
		Browser.Refresh()
	end)
	w.cancel:SetPoint("BOTTOMRIGHT", w, "BOTTOMRIGHT", -108, 14)
	w.message = caption(w, "small", "textDim", 20, 392, 404, 30, 2)
	w.message:SetJustifyH("RIGHT")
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
		if f.overview:IsVisible() and view.overview then
			local state = view.overview
			state.offset = state.offset - delta * 2
			overview.draw(f.overview, state)
			return
		end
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
	f.hero.resume = button(f.hero, "", 210, 28, resumeClick, true)
	f.hero.resume:SetPoint("TOPRIGHT", f.hero, "TOPRIGHT", -12, -9)
	-- Confirm sits outside the original hit rectangle, even on a fast double click.
	f.hero.confirm = button(f.hero, "Confirm", 94, 28, resumeClick, true)
	f.hero.confirm:SetPoint("TOPRIGHT", f.hero, "TOPRIGHT", -228, -9)
	f.hero.cancel = button(f.hero, "Cancel", 100, 28, function()
		view.confirmReturn = nil
		Browser.Refresh()
	end)
	f.hero.cancel:SetPoint("TOPRIGHT", f.hero, "TOPRIGHT", -122, -9)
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
			if r and r.kind == "zone" then
				local story = zoneStory(r.zone)
				local credit = story and creditText(story, "storylines")
				return (storyTitle(story) or r.label) .. (credit and ("\nAchievement: " .. credit) or "")
					.. (r.progress and ("\nThis character: " .. progressText(r.progress, "quests")) or "")
			end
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
		if r and r.zone and not r.zone.whole and r.zone.group then showZone(r.zone) end
	end)
	f.chapters:SetPoint("BOTTOMRIGHT", info, "BOTTOMRIGHT", -16, 6)
	f.steps = button(info, "Browse Steps", 138, 29, toggleSteps)
	f.steps:SetPoint("BOTTOMRIGHT", info, "BOTTOMRIGHT", -16, 6)
	overview.build(f)
	f.welcome = buildCards(f)
	f.lore = buildLore(f)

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
		view.confirmReturn, view.confirmStory = nil, nil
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
		local primary = opts.expansion == "cataclysm" and "a:" .. ns.Catalog.CONSTANTS.ROOT_ACHIEVEMENT
			or opts.expansion and "e:" .. opts.expansion
		for _, g in ipairs(data.all) do
			if not opts.expansion or g.expansion == opts.expansion then
				if not group or g.id == primary then group = g end
				for _, z in ipairs(g.zones) do
					if z.map == tonumber(opts.zoneId) and z.map then zone = z break end
				end
			end
			if zone then break end
		end
		if data.byKey[primary] and not zone then group = data.byKey[primary] end
		if not (opts.guideId and Browser.SelectGuide(opts.guideId)) then
			if zone then openZone(zone)
			elseif group then openRegion(group) end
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
