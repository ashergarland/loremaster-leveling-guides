-- Polestar Retail UI: shared helpers and the published ns.UI.
-- Loaded after Theme and Media, before the guide panel files (UI.xml order).
--
--   ns.UI.Show() / Hide() / Toggle() / IsShown() / Refresh() / ShowGuideEnd(guideId)
--   ns.UI.Engine() / Coordinator() / Names()       call-time reads of modules that load elsewhere (nil when absent)
--   ns.UI.Text / Rect / Button                     small frame builders over ns.Theme
--   ns.UI.LevelText() -> "Level 12" | nil
--   ns.UI.InCombat() -> boolean
--   Slash: /llg show | hide | toggle
--
-- The panel files (GuideFrame, StepList, GuideEnd) register themselves into
-- ns.UI.GuideFrame / ns.UI.StepList / ns.UI.GuideEnd; the public calls below reach them
-- at call time, so a file that failed to load costs its feature and nothing else.

local _, ns = ...
local Theme = ns.Theme

local UI = {}
ns.UI = UI

-- Provisional frame names live here; the panel builds anonymous frames, so no global is created.
UI.COMBAT_MODES = { show = true, fade = true, hide = true }

-- ---- call-time module reads --------------------------------------------------------------

function UI.Engine() return ns.Engine end
function UI.Coordinator() return ns.Coordinator end
function UI.Names() return ns.Names end

-- Calls ns.Engine[name](...) when both exist; (ok, results...) never errors.
function UI.EngineCall(name, ...)
	local Engine = ns.Engine
	local fn = Engine and Engine[name]
	if type(fn) ~= "function" then return nil end
	local ok, a, b = pcall(fn, ...)
	if not ok then return nil end
	return a, b
end

function UI.InCombat()
	local Compat = ns.Compat
	if Compat and Compat.InCombat then
		local ok, value = pcall(Compat.InCombat)
		if ok and value ~= nil then return value and true or false end
	end
	local fn = rawget(_G, "InCombatLockdown")
	return type(fn) == "function" and fn() and true or false
end

-- Character level on the guide-end card, not a story completion target.
function UI.LevelText()
	local Levels = ns.Levels
	if not Levels or not Levels.Player then return nil end
	local info = Levels.Player()
	local level = type(info) == "table" and info.level or info
	if type(level) ~= "number" then return nil end
	return string.format(ns.L["Level %d"], level)
end

-- ---- builders ------------------------------------------------------------------------------

function UI.Text(parent, role, token, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY")
	local function paint()
		fs:SetFont(Theme.Font(role or "body"))
		fs:SetTextColor(Theme.Color(token or "text"))
	end
	paint()
	Theme.Repaint(paint)
	fs:SetJustifyH(justify or "LEFT")
	fs:SetJustifyV("MIDDLE")
	fs:SetWordWrap(false)
	return fs
end

function UI.Rect(parent, token, alpha, layer)
	local t = parent:CreateTexture(nil, layer or "BACKGROUND")
	local function paint() t:SetColorTexture(Theme.Color(token or "ink", alpha)) end
	paint()
	Theme.Repaint(paint)
	return t
end

-- A clickable label: Button with a tinted ground that lifts on hover.
function UI.Button(parent, width, height, label, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(width, height)
	b.bg = UI.Rect(b, "panelAlt", 1)
	b.bg:SetAllPoints(b)
	Theme.Border(b, "accent")
	b.label = UI.Text(b, "label", "text", "CENTER")
	b.label:SetAllPoints(b)
	b.label:SetText(label or "")
	b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	b:SetScript("OnEnter", function(self) self.bg:SetColorTexture(Theme.Color("ink", 0.14)) end)
	b:SetScript("OnLeave", function(self) self.bg:SetColorTexture(Theme.Color("panelAlt")) end)
	if onClick then b:SetScript("OnClick", function(self, button) onClick(self, button) end) end
	return b
end

function UI.SetEnabled(frame, enabled)
	if enabled then frame:Enable() else frame:Disable() end
	frame:SetAlpha(enabled and 1 or 0.45)
end

function UI.Glyph(parent, name, size, token)
	local icon = parent:CreateTexture(nil, "ARTWORK")
	icon:SetSize(size, size)
	icon:SetTexture(Theme.Media("UI\\" .. name))
	local function paint() icon:SetVertexColor(Theme.Color(token or "accent")) end
	paint()
	Theme.Repaint(paint)
	return icon
end

local hint
function UI.Tooltip(owner, label)
	owner:HookScript("OnEnter", function(self)
		local text = type(label) == "function" and label(self) or label
		if type(text) ~= "string" or text == "" then return end
		if not hint then
			hint = CreateFrame("Frame", nil, ns.UIParent or UIParent)
			hint:SetFrameStrata("TOOLTIP")
			hint:SetClampedToScreen(true)
			Theme.Trim(hint)
			hint.label = UI.Text(hint, "label", "text", "CENTER")
			hint.label:SetPoint("CENTER")
			hint.label:SetWordWrap(true)
		end
		hint.owner = self
		hint:ClearAllPoints()
		hint:SetPoint("TOP", self, "BOTTOM", 0, -5)
		hint.label:SetWidth(0)
		hint.label:SetText(text)
		local width = math.min(290, math.ceil(hint.label:GetStringWidth()) + 4)
		hint.label:SetWidth(width)
		hint:SetSize(width + 24, math.ceil(hint.label:GetStringHeight()) + 16)
		hint:Show()
	end)
	local function hide()
		if hint and hint.owner == owner then hint:Hide() hint.owner = nil end
	end
	owner:HookScript("OnLeave", hide)
	owner:HookScript("OnHide", hide)
end

function UI.IconButton(parent, icon, tip, click)
	local b = UI.Button(parent, 24, 22, "", click)
	b.icon = UI.Glyph(b, icon, 15)
	b.icon:SetPoint("CENTER")
	UI.Tooltip(b, tip)
	return b
end

-- ---- public API ---------------------------------------------------------------------------------

function UI.Show()
	local GF = UI.GuideFrame
	if GF and GF.SetWanted then GF.SetWanted(true) end
end

function UI.Hide()
	local GF = UI.GuideFrame
	if GF and GF.SetWanted then GF.SetWanted(false) end
end

function UI.Toggle()
	if UI.IsShown() then UI.Hide() else UI.Show() end
end

function UI.IsShown()
	local GF = UI.GuideFrame
	return GF and GF.IsShown and GF.IsShown() or false
end

function UI.IsGuideVisible()
	local GF = UI.GuideFrame
	local frame = GF and GF.Frame and GF.Frame()
	return frame ~= nil and frame:IsVisible()
end

function UI.Refresh()
	local GF, SL = UI.GuideFrame, UI.StepList
	if GF and GF.Refresh then GF.Refresh() end
	if SL and SL.Refresh then SL.Refresh() end
end

function UI.ShowGuideEnd(guideId)
	local GE = UI.GuideEnd
	if GE and GE.Show then GE.Show(guideId) end
end

-- ---- commands ----------------------------------------------------------------------------------

ns.RegisterCommand("show", function() UI.Show() end, "show the guide panel")
ns.RegisterCommand("hide", function() UI.Hide() end, "hide the guide panel")
ns.RegisterCommand("toggle", function() UI.Toggle() end, "show or hide the guide panel")
