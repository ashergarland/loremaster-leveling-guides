local _, ns = ...
local UI, Theme = ns.UI, ns.Theme

local Options = {}
UI.Options = Options
local frame
local rows, tabs, current = {}, {}, 1

local sections = {
	{ "Guide Window", {
		{ "Panel scale", "ui.scale", 0.75, 1.5, 0.05, 100 },
		{ "Panel width", "ui.width", 320, 540, 20, 1 },
		{ "Panel opacity", "ui.opacity", 0.35, 1, 0.05, 100 },
		{ "Lock panel", "ui.locked" },
		{ "In combat", "ui.combat", { "show", "fade", "hide" } },
		{ "Compact layout", "ui.compact" },
		{ "Show completed goals", "ui.showDone" },
		{ "Show next step", "ui.upcoming" },
	}, "guides", "Drag the guide by its title bar. Compact mode keeps your goals in view." },
	{ "While you're here", {
		{ "Group nearby quests", "ui.nearby" },
		{ "Search radius (yards)", "ui.nearbyRadius", 100, 2000, 100, 1 },
		{ "Rows per page", "ui.nearbyRows", 1, 8, 1, 1 },
	}, "layers", "Finish nearby guide quests together. Turn off to follow the original order." },
	{ "Appearance", {
		{ "Theme", "ui.scheme", Theme.NAMES },
		{ "Reduced motion", "ui.reduceMotion" },
		{ "Minimap button", "ui.minimapButton" },
		{ "Button size", "ui.minimapSize", 24, 48, 2, 1 },
		{ "Button angle", "ui.minimapAngle", 0, 359, 5, 1 },
	}, "palette", "Choose a theme below. Drag the minimap icon to move it, or right-click for the menu." },
	{ "Targeting & Pings", {
		{ "Target list", "ui.targetList" },
		{ "Ping targets for group", "ui.targetPing" },
		{ "Local waypoint highlight", "ui.waypointHighlight" },
	}, "pin", "Click a name to target it. Drag the dots to move the target list." },
	{ "Waypoint Arrow", {
		{ "Waypoint arrow", "nav.arrow" },
		{ "Arrow scale", "nav.arrowScale", 0.5, 2, 0.05, 100 },
		{ "Arrow opacity", "nav.arrowAlpha", 0.1, 1, 0.05, 100 },
		{ "Estimated arrival", "nav.arrowEta" },
		{ "Arrival sound", "nav.arrivalSound" },
		{ "Distance units", "nav.distanceUnit", { "yards", "metres" } },
		{ "Hide arrow with guide", "nav.hideArrowWithGuide" },
		{ "Keep arrow when UI hidden", "nav.keepArrowWhenHidden" },
	}, "dart", "The arrow follows the selected action. Distances are straight-line estimates." },
	{ "Map Pins", {
		{ "World map pins", "nav.worldPins" },
		{ "Minimap pins", "nav.minimapPins" },
		{ "Trail dots", "nav.trailDots" },
		{ "Hide pins with guide", "nav.hidePinsWithGuide" },
	}, "flag", "Quest pins and the minimap launcher can be hidden independently." },
	{ "Quest Interaction", {
		{ "Auto-accept guide quests", "quest.autoAccept" },
		{ "Auto-turn-in guide quests", "quest.autoTurnIn" },
		{ "Manual override key", "quest.manualOverride", { "Shift", "Alt", "Ctrl", "None" } },
	}, "icon-accept", "Hold the override key to handle the dialog yourself. Multiple rewards stay manual." },
	{ "Visibility", {
		{ "Hide in dungeons", "ui.hideDungeons" },
		{ "Hide in raids", "ui.hideRaids" },
		{ "Hide in battlegrounds", "ui.hideBattlegrounds" },
		{ "Hide in arenas", "ui.hideArenas" },
		{ "Hide in other instances", "ui.hideOtherInstances" },
	}, "guides", "Hide the guide temporarily. For combat, choose Show, Fade or Hide in Guide Window." },
}

local function L(key) return ns.L[key] end

local function set(key, value)
	if key == "ui.scheme" then Theme.SetScheme(value) else ns.Set(key, value) end
end

local function update()
	frame.swatches:SetShown(sections[current][1] == "Appearance")
	for _, b in ipairs(frame.swatches.buttons) do
		b.selected:SetShown(Theme.Name() == b.theme)
	end
	frame.heading:SetText(L(sections[current][1]))
	frame.help:SetText(L(sections[current][4]))
	local category = sections[current][1]
	frame.position:SetShown(category == "Guide Window" or category == "Waypoint Arrow" or category == "Targeting & Pings")
	frame.position.label:SetText(L(category == "Targeting & Pings" and "Reset target position"
		or category == "Guide Window" and "Reset guide position" or "Reset arrow position"))
	for i, tab in ipairs(tabs) do
		tab.active:SetShown(i == current)
		tab.label:SetTextColor(Theme.Color(i == current and "accent" or "textDim"))
	end
	for _, row in ipairs(rows) do
		row:SetShown(row.page == current)
		local spec = row.spec
		local value = ns.Get(spec[2])
		if spec[2] == "ui.scheme" then value = Theme.Name() end
		local available = value ~= nil
		if type(spec[3]) == "number" then
			local numeric = type(value) == "number"
			row.value:SetText(numeric and string.format("%d%s", math.floor(value * spec[6] + 0.5), spec[6] == 100 and "%" or "") or "-")
			UI.SetEnabled(row.minus, numeric and value > spec[3])
			UI.SetEnabled(row.plus, numeric and value < spec[4])
		else
			UI.SetEnabled(row.toggle, available)
			row.toggle.label:SetText(not available and "-" or type(value) == "boolean" and L(value and "On" or "Off") or L(value))
			row.toggle.label:SetTextColor(Theme.Color(value == true and "success" or value == false and "textMuted" or "accent"))
		end
	end
end

local function build()
	local f = CreateFrame("Frame", nil, ns.UIParent or UIParent)
	f:SetSize(618, 442)
	f:SetPoint("CENTER")
	f:SetFrameStrata("FULLSCREEN")
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	-- Moonwell's crown sits above the title, as on the guide window.
	Theme.Window(f, 40, 12)
	local header = CreateFrame("Frame", nil, f)
	header:SetPoint("TOPLEFT")
	header:SetPoint("TOPRIGHT")
	header:SetHeight(38)
	local title = UI.Text(header, "display", "accent")
	title:SetPoint("LEFT", 58, 0)
	title:SetText(ns.L("%s Settings", ns.DISPLAY_NAME))
	local close = UI.IconButton(header, "close", L("Close"), function() f:Hide() end)
	close:SetPoint("RIGHT", -16, 0)
	ns.DragWindow(header, f)

	f.sidebar = CreateFrame("Frame", nil, f)
	f.sidebar:SetPoint("TOPLEFT", 15, -44)
	f.sidebar:SetSize(178, 380)
	Theme.Skin(f.sidebar, "panel")
	f.heading = UI.Text(f, "display", "text")
	f.heading:SetPoint("TOPLEFT", 202, -50)
	f.help = UI.Text(f, "body", "textDim")
	f.help:SetWordWrap(true)
	f.help:SetPoint("TOPLEFT", 202, -77)
	f.help:SetSize(400, 36)
	f.tabs = tabs
	for page, section in ipairs(sections) do
		local tab = UI.Button(f.sidebar, 166, 34, L(section[1]), function()
			current = page
			update()
		end)
		tabs[page] = tab
		tab:SetPoint("TOPLEFT", 6, -6-(page-1)*38)
		UI.Glyph(tab, section[3], 16):SetPoint("LEFT", 10, 0)
		tab.label:ClearAllPoints()
		tab.label:SetPoint("LEFT", 34, 0)
		tab.label:SetJustifyH("LEFT")
		tab.active = UI.Rect(tab, "accent", 1, "ARTWORK")
		tab.active:SetSize(3, 34)
		tab.active:SetPoint("LEFT")
		local y = 124
		for _, spec in ipairs(section[2]) do
			local row = CreateFrame("Frame", nil, f)
			row.spec, row.page = spec, page
			row:SetSize(400, 30)
			row:SetPoint("TOPLEFT", 202, -y)
			UI.Rect(row, "ink", 0.035):SetAllPoints(row)
			rows[#rows + 1] = row
			local name = UI.Text(row, "label", "text")
			name:SetPoint("LEFT", 8, 0)
			name:SetText(L(spec[1]))
			local reset = UI.Button(row, 55, 20, L("Reset"), function()
				local default = ns.Settings.Default("settings", spec[2])
				if default ~= nil then set(spec[2], default) end
			end)
			row.reset = reset
			reset:SetPoint("RIGHT")
			if type(spec[3]) == "number" then
				local function adjust(direction)
					local value = math.max(spec[3], math.min(spec[4], ns.Get(spec[2]) + spec[5] * direction))
					ns.Set(spec[2], math.floor(value * 100 + 0.5) / 100)
				end
				row.plus = UI.Button(row, 24, 20, "+", function() adjust(1) end)
				row.plus:SetPoint("RIGHT", reset, "LEFT", -5, 0)
				row.value = UI.Text(row, "label", "textDim", "CENTER")
				row.value:SetWidth(45)
				row.value:SetPoint("RIGHT", row.plus, "LEFT")
				row.minus = UI.Button(row, 24, 20, "-", function() adjust(-1) end)
				row.minus:SetPoint("RIGHT", row.value, "LEFT")
			else
				row.toggle = UI.Button(row, 93, 20, "", function()
					local value = ns.Get(spec[2])
					local choices = spec[3]
					if not choices then ns.Set(spec[2], value == false) return end
					for i, choice in ipairs(choices) do
						if choice == value then set(spec[2], choices[i % #choices + 1]) return end
					end
					set(spec[2], choices[1])
				end)
				row.toggle:SetPoint("RIGHT", reset, "LEFT", -5, 0)
			end
			y = y + 34
		end
	end
	local swatches = CreateFrame("Frame", nil, f)
	f.swatches, swatches.buttons = swatches, {}
	swatches:SetSize(400, 74)
	swatches:SetPoint("TOPLEFT", 202, -306)
	for i, name in ipairs(Theme.NAMES) do
		local b = UI.Button(swatches, 76, 74, L(name), function() Theme.SetScheme(name) end)
		swatches.buttons[i], b.theme = b, name
		b:SetPoint("TOPLEFT", (i-1)*81, 0)
		local badge = Theme.Art(b, "badge", "ARTWORK", name)
		badge:SetSize(42, 42)
		badge:SetPoint("TOP", 0, -5)
		b.label:ClearAllPoints()
		b.label:SetPoint("BOTTOM", 0, 10)
		b.selected = UI.Rect(b, "accent", 1, "ARTWORK")
		b.selected:SetSize(72, 3)
		b.selected:SetPoint("BOTTOM", 0, 1)
	end
	f.reset = UI.Button(f, 130, 24, L("Reset this page"), function()
		for _, spec in ipairs(sections[current][2]) do
			local default = ns.Settings.Default("settings", spec[2])
			if default ~= nil then set(spec[2], default) end
		end
	end)
	f.reset:SetPoint("BOTTOMRIGHT", -18, 16)
	f.position = UI.Button(f, 154, 24, "", function()
		if sections[current][1] == "Targeting & Pings" then
			ns.Set("ui.targetPosition", nil)
			return
		end
		if sections[current][1] == "Waypoint Arrow" then
			if ns.Nav and ns.Nav.ResetArrowPosition then ns.Nav.ResetArrowPosition() end
			return
		end
		ns.Set("ui.x", nil)
		ns.Set("ui.y", nil)
		UI.GuideFrame.Place()
		UI.Refresh()
	end)
	f.position:SetPoint("BOTTOMLEFT", 202, 16)
	f:SetScript("OnShow", update)
	f:Hide()
	return f
end

function Options.Open()
	if not frame then frame = build() end
	if ns.Browser and ns.Browser.Close then ns.Browser.Close() end
	frame:Show()
end

function Options.Toggle()
	if frame and frame:IsShown() then frame:Hide() else Options.Open() end
end

function Options.Frame() return frame end

ns.On(ns.MSG.SETTING_CHANGED, function()
	if frame and frame:IsShown() then update() end
end, Options)

ns.RegisterCommand("settings", Options.Open, "open addon settings")
