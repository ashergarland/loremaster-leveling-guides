-- Loremaster Leveling Guides UI: Theme. Loaded FIRST in UI.xml; the other UI files read it.
-- A compact rewrite of upstream Theme/House.lua (palette, schemes, type ladder)
-- with the members the guide panel and Nav read. Every member answers with a
-- usable fallback, so a caller never has to guard it (a missing scheme, an
-- unknown token, a client without the saved font all give a drawable result).
--
--   Theme.Color(token[, alpha]) -> r, g, b, a        scheme token or status/subject token
--   Theme.Hex(token) -> "|cffrrggbb"                 for inline colour codes
--   Theme.Accent() -> r, g, b
--   Theme.StateColor(state) -> r, g, b, a            open / done / unknown / blocked / skipped
--   Theme.Font(role) -> path, size, flags
--   Theme.Media(name) -> path | nil                  through ns.Media (never builds a path itself)
--   Theme.VerbIcon(t) -> path | nil                  goal type to its verb glyph
--   Theme.Window / Theme.Art / Theme.Trim           resizable Retail artwork
--   Theme.Pixel(frame) -> one physical pixel in frame units
--   Theme.Repaint(fn) / Theme.SetScheme(name)        repaint listeners; the theme is saved per character
--   Theme.GroundAlpha() -> number, Theme.SCHEMES, Theme.ROLES, Theme.SHARED

local _, ns = ...

local Theme = {}
ns.Theme = Theme

local SHARED = {
	ink = { 1, 1, 1, 1 }, shade = { 0, 0, 0, 1 }, onAccent = { 0.04, 0.05, 0.08, 1 },
	scrim = { 0.04, 0.04, 0.06, 1 },
	success = { 0.42, 0.85, 0.6, 1 },
	warning = { 0.98, 0.75, 0.3, 1 },
	danger = { 0.96, 0.45, 0.45, 1 },
	quest = { 1, 0.84, 0.45, 1 },
	npc = { 0.58, 0.79, 1, 1 },
	item = { 0.78, 0.68, 1, 1 },
	place = { 0.96, 0.68, 0.52, 1 },
	object = { 0.86, 0.79, 0.66, 1 },
	level = { 0.96, 0.97, 0.99, 1 },
	area = { 0.93, 0.75, 0.6, 1 },
}

Theme.NAMES = { "Northstar", "Wayfarer", "Ironbound", "Moonwell", "Ghostlight" }
local DEFAULT_SCHEME = Theme.NAMES[1]
local SCHEMES = {
	Northstar = {
		bg = "04192e", panel = "09223b", panelAlt = "143958", footer = "061b30",
		text = "fff2d6", textDim = "c1e3fa", textMuted = "9dbbd3", accent = "ffd984",
		arrow = "ffcf69", arrowNear = "58ecff",
	},
	Wayfarer = {
		bg = "ebd4b1", panel = "f2ddbe", panelAlt = "dcb989", footer = "efd5af",
		text = "2b160d", textDim = "432719", textMuted = "573720", accent = "7b1b10",
		ink = "3c2411", onAccent = "fff3dd", quest = "71330a", npc = "123966", place = "722309",
		item = "572a61", object = "512b19", area = "613512", level = "32190e",
		success = "174825", warning = "703409", danger = "850921", arrow = "ff8956", arrowNear = "ffe4a4",
	},
	Ironbound = {
		bg = "1a1a1d", panel = "251f20", panelAlt = "53241e", footer = "1c1719",
		text = "fff3e2", textDim = "ddd2ca", textMuted = "cab6ae", accent = "ffb250",
		quest = "ffd278", arrow = "ff732c", arrowNear = "ffdf70",
	},
	Moonwell = {
		bg = "032729", panel = "073237", panelAlt = "10454a", footer = "05272a",
		text = "e4fff6", textDim = "b4ece5", textMuted = "9acec6", accent = "8ff9da",
		quest = "acfbd7", npc = "a9e7ff", place = "f2e5bb", arrow = "56ead9", arrowNear = "beff97",
	},
	Ghostlight = {
		bg = "14111a", panel = "201b2c", panelAlt = "382950", footer = "161120",
		text = "fffaff", textDim = "e7deff", textMuted = "c7bbdc", accent = "d6aaff",
		quest = "dab5ff", npc = "abceff", place = "f5c4ff", arrow = "c584ff", arrowNear = "ecd6ff",
	},
}
for _, scheme in pairs(SCHEMES) do
	for token, hex in pairs(scheme) do
		scheme[token] = { tonumber(hex:sub(1, 2), 16)/255, tonumber(hex:sub(3, 4), 16)/255, tonumber(hex:sub(5), 16)/255, 1 }
	end
	scheme.arrowText, scheme.arrowNearText = scheme.arrow, scheme.arrowNear
end

-- Sizes of the type ladder; the face is the client's own (no font file is shipped).
local ROLES = {
	display = 18, title = 15, heading = 13, body = 13, label = 12, note = 12, small = 11, number = 12, goal = 14,
}

-- State of a step or goal to the token that paints it.
local STATE_TOKEN = { open = "text", done = "success", unknown = "warning", blocked = "danger", skipped = "textMuted" }

-- Goal type (PACK_CONTRACT 7.2) to the verb glyph name under UI\Media\UI.
local VERB_GLYPH = {
	accept = "icon-accept", turnin = "icon-turnin", complete = "icon-complete", kill = "icon-kill", collect = "icon-collect",
	talk = "icon-talk", goto = "icon-goto", ["goto-open"] = "icon-goto-open", use = "icon-use", interact = "icon-interact",
	hearth = "icon-hearth", sethome = "icon-sethome", getfp = "icon-getfp", fly = "icon-fly", level = "icon-level",
	note = "icon-note", achieve = "icon-achieve", boat = "icon-boat", lift = "icon-lift", group = "icon-group",
}

Theme.SCHEMES, Theme.ROLES, Theme.SHARED = SCHEMES, ROLES, SHARED
Theme.DEFAULT_ACCENT = SCHEMES[DEFAULT_SCHEME].accent

local listeners = {}

-- The theme is this character's own choice. A character that has never chosen
-- shows the account's ui.scheme (the shared choice before themes were per character).
local function characterDB()
	local sv = ns.SavedVars
	return sv and sv.CharDB and sv.CharDB() or nil
end

local function schemeName()
	local db = characterDB()
	local own = db and type(db.appearance) == "table" and db.appearance.scheme
	if type(own) == "string" and SCHEMES[own] then return own end
	local name = ns.Get and ns.Get("ui.scheme") or nil
	if type(name) == "string" and SCHEMES[name] then return name end
	return DEFAULT_SCHEME
end

Theme.Name = schemeName
function Theme.Scheme() return SCHEMES[schemeName()] end

function Theme.Accent()
	local a = Theme.Scheme().accent
	return a[1], a[2], a[3]
end

-- Every theme shares the 3D arrow; only its colours change.
function Theme.SkinArrowStyle()
	return "3d"
end

-- Wayfarer's dark ink belongs on the paper, not on top of the game world.
function Theme.WorldColor(token)
	if schemeName() == "Wayfarer" then
		if token == "text" or token == "textDim" or token == "npc" then token = "panel"
		elseif token == "accent" or token == "place" then token = "arrow"
		elseif token == "success" then token = "arrowNear" end
	end
	return Theme.Color(token)
end

local function lookup(token)
	return Theme.Scheme()[token] or SHARED[token]
end

function Theme.Color(token, alpha)
	local c = lookup(token) or Theme.Scheme().text
	return c[1], c[2], c[3], alpha or c[4] or 1
end

function Theme.Hex(token)
	local r, g, b = Theme.Color(token)
	return string.format("|cff%02x%02x%02x", math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
end

function Theme.StateColor(state)
	return Theme.Color(STATE_TOKEN[state] or "text")
end

function Theme.GroundAlpha()
	local a = ns.Get and ns.Get("ui.opacity") or nil
	if type(a) ~= "number" then return 1 end
	return math.max(0.3, math.min(1, a))
end

function Theme.Font(role)
	local size = ROLES[role] or ROLES.body
	local face = rawget(_G, "STANDARD_TEXT_FONT")
	if schemeName() == "Ghostlight" then face = rawget(_G, "UNIT_NAME_FONT") or face end
	if type(face) ~= "string" or face == "" then face = "Fonts\\FRIZQT__.TTF" end
	return face, size, ""
end

function Theme.Media(name)
	local Media = ns.Media
	if Media and Media.Path then return Media.Path(name) end
	return nil
end

function Theme.VerbIcon(t)
	local glyph = VERB_GLYPH[t]
	if not glyph then return nil end
	return Theme.Media("UI\\" .. glyph)
end

function Theme.Pixel(frame)
	local scale = frame and frame.GetEffectiveScale and frame:GetEffectiveScale() or 1
	if type(scale) ~= "number" or scale <= 0 then scale = 1 end
	return 1 / scale
end

-- All skins share the same texture coordinates. Only change the file on repaint.
local function region(frame, layer, x, y, w, h, fixed)
	local t = frame:CreateTexture(nil, layer or "BACKGROUND")
	local function paint()
		t:SetTexture(Theme.Media("Skins\\" .. (fixed or schemeName())))
		t:SetTexCoord((x+.5)/512, (x+w-.5)/512, (y+.5)/512, (y+h-.5)/512)
	end
	paint()
	if not fixed then Theme.Repaint(paint) end
	return t
end

local parts = {
	badge = { 404, 416, 80, 80 }, track = { 0, 416, 360, 20 }, fill = { 0, 444, 360, 16 },
}

function Theme.Art(frame, part, layer, fixed)
	local rect = parts[part]
	return region(frame, layer, rect[1], rect[2], rect[3], rect[4], fixed)
end

-- Fixed end caps preserve the crest, binding and corners as the centre stretches.
local function strip(frame, y, w, h, left, right, dl, dr, anchor, dy, bottom, by, moonwellOutset)
	local pieces = {}
	local xs = { 0, left, w-right, w }
	local sides = { "LEFT", "LEFT", "RIGHT", "RIGHT" }
	local offsets = { 0, dl, -dr, 0 }
	local function topOffset()
		return dy + (schemeName() == "Moonwell" and moonwellOutset or 0)
	end
	for i = 1, 3 do
		local t = region(frame, "BACKGROUND", xs[i], y, xs[i+1]-xs[i], h)
		t:SetPoint("TOPLEFT", frame, anchor..sides[i], offsets[i], moonwellOutset and topOffset() or dy)
		t:SetPoint("BOTTOMRIGHT", frame, bottom..sides[i+1], offsets[i+1], by)
		pieces[i] = t
	end
	if moonwellOutset then
		Theme.Repaint(function()
			for i, t in ipairs(pieces) do
				t:SetPoint("TOPLEFT", frame, anchor..sides[i], offsets[i], topOffset())
			end
		end)
	end
	return pieces
end

function Theme.Window(frame, height, moonwellOutset)
	local left, right = math.floor(height * 1.33), math.floor(height * 0.8)
	local foot = math.floor(height * 0.66)
	frame.crown = strip(frame, 0, 480, 86, 114, 68, left, right, "TOP", 0, "TOP", -height, moonwellOutset)
	strip(frame, 86, 480, 190, 114, 68, left, right, "TOP", -height, "BOTTOM", foot)
	strip(frame, 276, 480, 56, 114, 68, left, right, "BOTTOM", foot, "BOTTOM", 0)
end

function Theme.Trim(frame, objective)
	if objective then return strip(frame, 340, 440, 68, 23, 23, 12, 12, "TOP", 0, "BOTTOM", 0) end
	return strip(frame, 470, 360, 32, 10, 10, 6, 6, "TOP", 0, "BOTTOM", 0)
end

function Theme.Skin(frame, token)
	if not frame or not frame.CreateTexture then return nil end
	local ground = frame.ground
	if not ground then
		ground = frame:CreateTexture(nil, "BACKGROUND")
		ground:SetAllPoints(frame)
		frame.ground = ground
		Theme.Repaint(function() ground:SetColorTexture(Theme.Color(ground.token)) end)
	end
	ground.token = token or "bg"
	ground:SetColorTexture(Theme.Color(ground.token))
	return ground
end

-- A one-pixel hairline on the four edges.
function Theme.Border(frame, token)
	if not frame or not frame.CreateTexture then return nil end
	if frame.border then return frame.border end
	local edges = {}
	local px = Theme.Pixel(frame)
	for i, spec in ipairs({
		{ "TOPLEFT", "TOPRIGHT", nil, px }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, px },
		{ "TOPLEFT", "BOTTOMLEFT", px, nil }, { "TOPRIGHT", "BOTTOMRIGHT", px, nil },
	}) do
		local t = frame:CreateTexture(nil, "BORDER")
		t:SetPoint(spec[1], frame, spec[1], 0, 0)
		t:SetPoint(spec[2], frame, spec[2], 0, 0)
		if spec[3] then t:SetWidth(spec[3]) else t:SetHeight(spec[4]) end
		local function paint() t:SetColorTexture(Theme.Color(token or "ink", 0.22)) end
		paint()
		Theme.Repaint(paint)
		edges[i] = t
	end
	frame.border = edges
	return edges
end

function Theme.Repaint(fn)
	if type(fn) == "function" then listeners[#listeners + 1] = fn end
end
Theme.OnChanged = Theme.Repaint

ns.On(ns.MSG.SETTING_CHANGED, function(path)
	if path == "ui.scheme" then
		for _, fn in ipairs(listeners) do ns.SafeCall(fn) end
	end
end, Theme)

function Theme.SetScheme(name)
	if not SCHEMES[name] then ns.Debug("Unknown UI theme", name) return false end
	local db = characterDB()
	if not db then return false end
	if type(db.appearance) ~= "table" then db.appearance = {} end
	local before = schemeName()
	db.appearance.scheme = name
	if before ~= name then ns.Fire(ns.MSG.SETTING_CHANGED, "ui.scheme", name, "character") end
	return true
end

ns.RegisterMigration("retail-guide-skins", function(settings)
	local ui = settings.ui
	if type(ui) == "table" and not SCHEMES[ui.scheme] then ui.scheme = DEFAULT_SCHEME end
end)

if ns.RegisterDefaults then
	ns.RegisterDefaults("ui", { scheme = DEFAULT_SCHEME, opacity = 1 })
end
