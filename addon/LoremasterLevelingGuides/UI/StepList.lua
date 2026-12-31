-- Loremaster Leveling Guides UI: the step list. A compact list of the guide's steps under the panel
-- (state mark, number, title), paged with the mouse wheel. It reads ns.Engine at call time
-- (GetStepCount, GetStepView, GetStepIndex) and shows nothing without one. A right-click on
-- a row skips or restores that step. The Coordinator owns chapter changes.
--
--   UI.StepList.Toggle() / Show() / Hide() / IsShown() / Refresh() / Anchor()

local _, ns = ...
local UI, Theme = ns.UI, ns.Theme

local SL = {}
UI.StepList = SL

local WIDTH, ROW_H, VISIBLE = 340, 20, 10
local MARK = { done = "check", blocked = "cross", unknown = "info", open = "circle" }
local MARK_COLOR = { done = "success", blocked = "danger", unknown = "warning", open = "textMuted", skipped = "textMuted" }

local frame
local rows = {}
local offset = 0
local wanted = false

function SL.Frame() return frame end

local function locked()
	return UI.InCombat() and UI.QuestItemsPinned()
end

local function changeChapter(action)
	if locked() then return end
	local co = ns.Coordinator
	if not co or not co[action] then return end
	local ok, why = co[action]()
	if ok then SL.Hide() elseif why then ns.Print(why) end
end

function SL.Revisit() changeChapter("Revisit") end

local function stepCount()
	local n = UI.EngineCall("GetStepCount")
	if type(n) ~= "number" then
		local p = UI.EngineCall("GetProgress")
		n = type(p) == "table" and p.stepsTotal or 0
	end
	return type(n) == "number" and n or 0
end

local function build()
	if frame then return frame end
	frame = CreateFrame("Frame", nil, ns.UIParent or UIParent)
	frame:SetSize(WIDTH, VISIBLE * ROW_H + 34)
	frame:SetFrameStrata("MEDIUM")
	frame:EnableMouse(true)
	frame:EnableMouseWheel(true)
	Theme.Window(frame, 26)
	frame.heading = UI.Text(frame, "small", "accent")
	frame.heading:SetPoint("TOPLEFT", frame, "TOPLEFT", 38, -4)
	frame.heading:SetSize(WIDTH - 50, 20)
	for i = 1, VISIBLE do
		local row = CreateFrame("Button", nil, frame)
		row:SetSize(WIDTH - 24, ROW_H)
		row:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -(28 + (i - 1) * ROW_H))
		row:RegisterForClicks("RightButtonUp")
		row.mark = row:CreateTexture(nil, "ARTWORK")
		row.mark:SetSize(12, 12)
		row.mark:SetPoint("LEFT", row, "LEFT", 2, 0)
		row.num = UI.Text(row, "small", "textDim", "RIGHT")
		row.num:SetSize(24, ROW_H)
		row.num:SetPoint("LEFT", row, "LEFT", 18, 0)
		row.label = UI.Text(row, "body", "text")
		row.label:SetPoint("LEFT", row.num, "RIGHT", 6, 0)
		row.label:SetPoint("RIGHT", row, "RIGHT", -4, 0)
		row:SetScript("OnClick", function(self)
			if locked() or not self.step or self.deferred then return end
			if self.skipped == "manual" then UI.EngineCall("Unskip", self.step) else UI.EngineCall("SkipStep", self.step) end
			UI.Refresh()
		end)
		UI.Tooltip(row, function(self)
			if self.deferred then return ns.L["Use Revisit skipped to restore this quest."] end
			if self.skipped == "manual" then return ns.L["Right-click to undo this skip."] end
			if self.step and UI.EngineCall("CanSkipStep", self.step) then return ns.L["Right-click to skip this quest."] end
		end)
		rows[i] = row
	end
	frame.chapter = UI.Button(frame, 120, 22, ns.L["Skip chapter"], function() changeChapter("Next") end)
	frame.chapter:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 8)
	UI.Tooltip(frame.chapter, ns.L["Set aside this chapter without completing it."])
	frame.revisit = UI.Button(frame, 140, 22, ns.L["Revisit skipped"], SL.Revisit)
	frame.revisit:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 8)
	UI.Tooltip(frame.revisit, ns.L["Restore the first chapter with skipped quests."])
	frame:SetScript("OnMouseWheel", function(_, delta)
		local max = math.max(0, stepCount() - VISIBLE)
		offset = math.max(0, math.min(max, offset - delta * 3))
		SL.Refresh()
	end)
	frame:Hide()
	return frame
end

function SL.Anchor()
	local GF = UI.GuideFrame
	local main = GF and GF.Frame and GF.Frame()
	if not frame or not main then return end
	frame:SetScale(main:GetScale())
	frame:SetWidth(main:GetWidth())
	frame.heading:SetWidth(main:GetWidth() - 16)
	for _, row in ipairs(rows) do row:SetWidth(main:GetWidth() - 12) end
	frame:ClearAllPoints()
	frame:SetPoint("TOPLEFT", main, "BOTTOMLEFT", 0, -26)
end

function SL.Refresh()
	if not frame or not frame:IsShown() then return end
	local total = stepCount()
	local current = UI.EngineCall("GetStepIndex")
	local focus = UI.EngineCall("GetNearbyFocus")
	local guide = UI.EngineCall("GetGuide")
	if not guide then SL.Hide() return end
	local co = ns.Coordinator
	local chapter = co and co.CanSkipChapter and co.CanSkipChapter()
	local revisit = co and co.SkippedChapter and co.SkippedChapter()
	frame.chapter:SetShown(not not chapter)
	frame.revisit:SetShown(not not revisit)
	frame:SetHeight(math.min(total, VISIBLE) * ROW_H + 34 + ((chapter or revisit) and 30 or 0))
	offset = math.min(offset, math.max(0, total - VISIBLE))
	local title = guide and guide.title or ns.L["Steps"]
	frame.heading:SetText(guide and guide.zoneName and (guide.zoneName .. " > " .. title) or title)
	for i = 1, VISIBLE do
		local row = rows[i]
		local index = offset + i
		local view = index <= total and UI.EngineCall("GetStepView", index) or nil
		if type(view) == "table" then
			local kind = view.skipped and "skipped" or view.state or "open"
			row.step, row.skipped, row.deferred = index, view.skipped, view.deferred
			local path = Theme.Media("UI\\" .. (view.skipped == "manual" and "skip" or MARK[view.state] or "circle"))
			row.mark:SetTexture(path or ns.Media.Fallback("white"))
			row.mark:SetVertexColor(Theme.Color(MARK_COLOR[kind] or "textMuted"))
			row.num:SetText(tostring(index))
			row.label:SetText(type(view.title) == "string" and view.title or "")
			row.label:SetTextColor(Theme.Color(index == focus and "npc" or index == current and "accent" or (view.skipped and "textMuted" or "text")))
			row:Show()
		else
			row.step = nil
			row:Hide()
		end
	end
end

function SL.Show()
	wanted = true
	build()
	-- Keep the current step in view when the list opens.
	local current = UI.EngineCall("GetStepIndex")
	if type(current) == "number" then offset = math.max(0, math.min(math.max(0, stepCount() - VISIBLE), current - 3)) end
	frame:Show()
	SL.Anchor()
	SL.Refresh()
end

function SL.Hide()
	wanted = false
	if frame then frame:Hide() end
end

function SL.Toggle()
	if wanted and frame and frame:IsShown() then SL.Hide() else SL.Show() end
end

function SL.IsShown()
	return frame ~= nil and frame:IsShown() and true or false
end

ns.On(ns.MSG.GUIDE_CHANGED, SL.Hide, SL)

-- The list follows the panel: hidden with it, back with it.
ns.On(ns.MSG.HIDDEN_CHANGED, function()
	if frame and type(ns.Hidden) == "function" and ns.Hidden() then frame:Hide() end
end, SL)
