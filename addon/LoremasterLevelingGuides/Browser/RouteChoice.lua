-- Loremaster Leveling Guides route / Chromie selection (owner decision, CONTRACTS 10). Data driven: the
-- rows come from the catalog `entries` of kind `start` and `chromie`, their `routes`, eligibility
-- and coverage. Use the same preflight as a direct start. For a Chromie entry the
-- screen shows the Chromie hint of the entry. Chromie Time is NEVER changed by the addon (the
-- client's C_ChromieTime options are UNVERIFIED and not used here).
--
--   Model() -> { starts = { row }, chromie = { row } }     Choose(entryId, opts) -> ok, err, hint
--   Open() Close() Toggle() IsShown()

local _, ns = ...

local RouteChoice = ns.NewModule("RouteChoice")
ns.RouteChoice = RouteChoice

RouteChoice.CONSTANTS = {
	COMMAND = "route",
	TEXT = {
		noRoute = "no route", noEntry = "unknown entry", noCatalog = "catalog unavailable",
		noBrowser = "Guide library unavailable",
		hint = "Choose %s in Chromie Time first",
	},
}
local K = RouteChoice.CONSTANTS

local function catalog() return ns.Catalog end

function RouteChoice.Title(record)
	local start, segment = catalog().ExilesStart(record)
	if segment == "island" then return "Exile's Reach to Cataclysm via " .. start.capital end
	return record.title or record.id
end

-- Only collapse the known pair when both paths offer the exact same story.
-- The capital variant adds a single trip to the first zone.
local function defaultRoute(entry, routes, player)
	if #routes ~= 2 or not player.mapId or not player.faction or entry.kind ~= "chromie"
		or entry.id ~= "entry:chromie-cataclysm-" .. player.faction:lower() then return end
	local id = "route:chromie-" .. player.faction:lower()
	local capital, resume = routes[1], routes[2]
	if resume.id == id then capital, resume = resume, capital end
	if capital.id ~= id or resume.id ~= id .. "-resume" or #capital.guides ~= #resume.guides + 1 then return end
	for i, ref in ipairs(resume.guides) do
		local other = capital.guides[i + 1]
		if other.guide ~= ref.guide or other.optionalGroup ~= ref.optionalGroup then return end
	end
	if player.mapId == catalog().CONSTANTS.CAPITAL_MAPS[player.faction] then return capital.id end
	return resume.id
end

function RouteChoice.Entry(entry)
	local c = catalog()
	local co = ns.Coordinator
	local state, reasons = c.Eligibility(entry)
	local playable, why, offered = {}, nil, false
	local player = c.Player()
	local faction = player.faction
	for _, id in ipairs(entry.routes or {}) do
		local route = c.Get("route", id)
		if co and route and (not route.faction or route.faction == "both" or route.faction == faction) then
			offered = true
			local pick = co.Pick(id, entry.id, route.mode)
			if pick.guideId then playable[#playable + 1] = route else why = why or pick.reason end
		end
	end
	local row = {
		id = entry.id, entryId = entry.id, kind = entry.kind, title = RouteChoice.Title(entry), expansion = entry.expansion,
		coverage = entry.coverage, badge = c.Badge(entry.coverage), eligibility = state, reasons = reasons,
		routes = playable, enabled = #playable > 0, visible = #playable > 0 or (offered and entry.kind == "chromie"),
	}
	if not row.enabled then row.reason = why or reasons[1] or K.TEXT.noRoute end
	row.muted = not row.enabled
	if entry.kind == "chromie" then
		row.hint = RouteChoice.Hint(entry)
		row.defaultId = defaultRoute(entry, playable, player)
	end
	return row
end

-- One short line: the live Chromie gate first (locked, or could not be checked), else the entry's own hint.
function RouteChoice.Hint(entry)
	local c = catalog()
	local gate = c and c.ChromieGateOf and c.ChromieGateOf(entry)
	if gate and gate.active then
		if entry.expansion ~= "cataclysm" then return (entry.title or entry.expansion) .. " is already active" end
		return c.CONSTANTS.CHROMIE_TEXT.active
	end
	if gate and gate.text then return gate.text end
	local note = entry.eligibility and entry.eligibility.note
	if type(note) == "string" and note ~= "" then return note end
	local name = entry.title or entry.expansion or ""
	return string.format(K.TEXT.hint, name)
end

function RouteChoice.Model()
	local c = catalog()
	local model = { starts = {}, chromie = {} }
	if not c then return model end
	for _, e in ipairs(c.Entries({ faction = c.Player().faction })) do
		local row = RouteChoice.Entry(e)
		local group = e.kind == "start" and model.starts or model.chromie
		if row.visible then group[#group + 1] = row end
	end
	return model
end

function RouteChoice.Choose(entryId, opts)
	local c = catalog()
	if not c then return false, K.TEXT.noCatalog end
	local entry = c.Get("entry", entryId)
	if not entry then return false, K.TEXT.noEntry end
	local row = RouteChoice.Entry(entry)
	if not row.enabled then return false, row.reason end
	local coordinator = ns.Coordinator
	if not coordinator then return false, "unavailable" end
	local requested = type(opts) == "table" and opts.routeId or row.defaultId
	if not requested and #row.routes > 1 then return false, "Select a route" end
	for _, route in ipairs(row.routes) do
		if not requested or route.id == requested then
			local ok, err = coordinator.StartRoute(route.id, { entryId = entry.id, mode = route.mode })
			return ok, err, row.hint
		end
	end
	return false, K.TEXT.noRoute
end

function RouteChoice.IsShown()
	local browser = ns.Browser
	return not not (browser and browser.IsShown() and browser.State().tab == "routes")
end

function RouteChoice.Close()
	if RouteChoice.IsShown() then ns.Browser.Close() end
end

function RouteChoice.Refresh()
	if RouteChoice.IsShown() then ns.Browser.Refresh() end
end

function RouteChoice.Open()
	if not ns.Browser then return false, K.TEXT.noBrowser end
	return ns.Browser.Open({ tab = "routes" })
end

function RouteChoice.Toggle()
	if RouteChoice.IsShown() then RouteChoice.Close() return true end
	return RouteChoice.Open()
end

ns.RegisterCommand(K.COMMAND, function()
	local ok, why = RouteChoice.Toggle()
	if not ok then ns.Print(why) end
end, "open Leveling Guides")
