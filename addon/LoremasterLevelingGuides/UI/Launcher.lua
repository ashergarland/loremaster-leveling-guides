local _, ns = ...
local UI, Theme, L = ns.UI, ns.Theme, ns.L
local launcher = {}
UI.Launcher = launcher
ns.RegisterDefaults("ui", { minimapButton = true, minimapAngle = 225, minimapSize = 32 })
local button, menu, lastX, lastY

local function owned(map)
	if button:GetParent() ~= map then return false end
	local point, relative, anchor, x, y = button:GetPoint(1)
	return not point or (point == "CENTER" and relative == map and anchor == "CENTER"
		and lastX and math.abs(x - lastX) < 0.5 and math.abs(y - lastY) < 0.5)
end

local function place(map, angle)
	if not owned(map) then return end
	local x, y = math.cos(math.rad(angle)), math.sin(math.rad(angle))
	local ok, shape = ns.Api.Call("GetMinimapShape")
	if ok and not ns.Api.IsSecret(shape) and shape == "SQUARE" then
		local m = math.max(math.abs(x), math.abs(y))
		x, y = x / m, y / m
	end
	lastX, lastY = (map:GetWidth()/2 + 4) * x, (map:GetHeight()/2 + 4) * y
	button:ClearAllPoints()
	button:SetPoint("CENTER", map, "CENTER", lastX, lastY)
end

local function toggleGuide()
	if ns.Hidden() then ns.SetHidden(false) UI.Show() else UI.Toggle() end
end

local function toggleMenu()
	if not menu then
		menu = CreateFrame("Frame", nil, ns.UIParent or UIParent)
		menu:SetFrameStrata("FULLSCREEN_DIALOG")
		menu:SetClampedToScreen(true)
		menu:SetSize(178, 120)
		menu:EnableMouse(true)
		Theme.Trim(menu)
		local function entry(i, label, action)
			local row = UI.Button(menu, 164, 24, label, function() menu:Hide() action() end)
			row:SetPoint("TOPLEFT", 7, -7 - (i-1)*27)
			return row
		end
		menu.toggle = entry(1, "", toggleGuide)
		menu.guides = entry(2, L["Guides"], function() if ns.Browser then ns.Browser.Open() end end)
		menu.options = entry(3, L["Settings"], function() UI.Options.Open() end)
		entry(4, L["Close"], function() end)
		menu:Hide()
	end
	menu.toggle.label:SetText(UI.IsShown() and L["Hide guide"] or L["Show guide"])
	UI.SetEnabled(menu.guides, ns.Browser and ns.Browser.Open)
	menu:ClearAllPoints()
	menu:SetPoint("TOPRIGHT", button, "BOTTOMRIGHT", 0, -4)
	menu:SetShown(not menu:IsShown())
end

local function build(map)
	-- Named so minimap button collectors (Daylight UI, MinimapButtonButton, ...) recognize it.
	button = CreateFrame("Button", "LoremasterLevelingGuidesMinimapButton", map)
	button:SetFrameLevel(map:GetFrameLevel() + 10)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:RegisterForDrag("LeftButton")
	button.Icon = Theme.Art(button, "badge", "ARTWORK")
	button.Icon:SetAllPoints(button)
	button:SetScript("OnClick", function(_, key)
		if key == "RightButton" then toggleMenu() else
			if menu then menu:Hide() end
			toggleGuide()
		end
	end)
	UI.Tooltip(button, L("%s\nClick: toggle guide\nRight-click: menu\nDrag: move icon", ns.DISPLAY_NAME))
	button:SetScript("OnDragStart", function(self)
		if not owned(map) then return end
		if menu then menu:Hide() end
		self:SetScript("OnUpdate", function(b)
			local ok, x, y = ns.Api.Call("GetCursorPosition")
			local mx, my = map:GetCenter()
			if not ok or ns.Api.IsSecret(x) or ns.Api.IsSecret(y) or ns.Api.IsSecret(mx) or ns.Api.IsSecret(my)
				or not x or not y or not mx or not my then return end
			local scale = map:GetEffectiveScale()
			b.angle = math.floor(math.deg(math.atan2(y / scale - my, x / scale - mx)) + 0.5) % 360
			place(map, b.angle)
		end)
	end)
	button:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
		if self.angle then ns.Set("ui.minimapAngle", self.angle) self.angle = nil end
	end)
	button:SetScript("OnHide", function(self)
		self:SetScript("OnUpdate", nil)
		self.angle = nil
		if menu then menu:Hide() end
	end)
	map:HookScript("OnSizeChanged", function() launcher.Refresh() end)
end

function launcher.Refresh()
	local map = rawget(_G, "Minimap")
	if not map or ns.Get("ui.minimapButton") == false then
		if button then button:Hide() end
		return
	end
	if not button then build(map) end
	local size = math.max(24, math.min(48, tonumber(ns.Get("ui.minimapSize")) or 32))
	button:SetSize(size, size)
	button.Icon:SetAlpha(UI.IsShown() and 1 or 0.72)
	place(map, tonumber(ns.Get("ui.minimapAngle")) or 225)
	button:Show()
end

function launcher.Button() return button end
function launcher.Menu() return menu end
ns.OnLogin(launcher.Refresh)
ns.On(ns.MSG.SETTING_CHANGED, function(path)
	if type(path) == "string" and path:match("^ui%.minimap") then launcher.Refresh() end
end, launcher)
ns.RegisterCommand("minimap", function(rest)
	local arg = (rest or ""):lower()
	if arg == "reset" then ns.Set("ui.minimapAngle", 225) end
	ns.Set("ui.minimapButton", arg ~= "hide")
end, "minimap show, hide or reset")
