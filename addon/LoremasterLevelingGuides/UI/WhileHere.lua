local _, ns = ...
local UI, Theme, L = ns.UI, ns.Theme, ns.L
local Here = {}
UI.WhileHere = Here
local panel, page = nil, 1
local colors = { accept = "quest", turnin = "success" }

function Here.Focus(item)
	if UI.EngineCall("FocusNearby", item) then
		if ns.Nav and ns.Nav.ReleaseTarget then ns.Nav.ReleaseTarget() end
	end
	page = 1
	UI.Refresh()
end

local function rowFor(i)
	local row = panel.rows[i]
	if row then return row end
	row = CreateFrame("Button", nil, panel)
	row:RegisterForClicks("LeftButtonUp")
	row.icon = UI.Glyph(row, "pin", 17)
	row.icon:SetPoint("LEFT", 5, 0)
	row.distance = UI.Text(row, "number", "textDim", "RIGHT")
	row.distance:SetPoint("RIGHT", -6, 0)
	row.distance:SetWidth(60)
	row.title = UI.Text(row, "body", "text")
	row.detail = UI.Text(row, "small", "textMuted")
	row.tint = UI.Rect(row, "accent", 0.10)
	row.tint:SetAllPoints(row)
	row.tint:Hide()
	local line = UI.Rect(row, "ink", 0.16, "BORDER")
	line:SetPoint("TOPLEFT")
	line:SetPoint("TOPRIGHT")
	line:SetHeight(1)
	row:SetScript("OnEnter", function(self) self.tint:Show() end)
	row:SetScript("OnLeave", function(self) self.tint:Hide() end)
	row:SetScript("OnClick", function(self) if self.item then Here.Focus(self.item) end end)
	UI.Tooltip(row, function(self)
		local item = self.item
		return item and (item.text .. "\n" .. L["Click to follow this action."])
	end)
	panel.rows[i] = row
	return row
end

local function turn(delta)
	page = math.max(1, math.min(panel.pages, page + delta))
	UI.Refresh()
end

function Here.Shows(index)
	if panel and panel:IsShown() then
		for _, row in ipairs(panel.rows) do
			if row.item and not row.item.external and row.item.index == index then return true end
		end
	end
	return false
end

local function build(frame)
	panel = CreateFrame("Frame", nil, frame)
	frame.nearby, panel.rows = panel, {}
	panel.heading = UI.Button(panel, 180, 22, "", function()
		ns.Set("ui.nearbyCollapsed", not ns.Get("ui.nearbyCollapsed"))
	end)
	panel.heading:SetPoint("TOPLEFT")
	panel.heading.label:ClearAllPoints()
	panel.heading.label:SetPoint("LEFT", 7, 0)
	panel.prev = UI.IconButton(panel, "chevron-left", L["Previous nearby quests"], function() turn(-1) end)
	panel.next = UI.IconButton(panel, "chevron-right", L["More nearby quests"], function() turn(1) end)
	panel.next:SetPoint("TOPRIGHT")
	panel.prev:SetPoint("RIGHT", panel.next, "LEFT", -2, 0)
	panel:EnableMouseWheel(true)
	panel:SetScript("OnMouseWheel", function(_, delta) turn(delta > 0 and -1 or 1) end)
end

function Here.Layout(frame, y, width)
	local list = UI.EngineCall("GetWhileHereList")
	if not list or #list == 0 then
		if panel then panel:Hide() end
		page = 1
		return 0
	end
	if not panel then build(frame) end
	local collapsed = ns.Get("ui.nearbyCollapsed")
	local limit = math.floor(math.max(1, math.min(8, tonumber(ns.Get("ui.nearbyRows")) or 4)))
	panel.pages = math.ceil(#list / limit)
	page = math.min(page, panel.pages)
	panel:ClearAllPoints()
	panel:SetPoint("TOP", frame, "TOP", 0, -y)
	local paged = panel.pages > 1 and not collapsed
	panel.heading:SetWidth(width - (paged and 54 or 0))
	panel.heading.label:SetTextColor(Theme.Color("accent"))
	panel.heading.label:SetFont(Theme.Font("heading"))
	panel.heading.label:SetText(string.format(L["While you're here (%d)"], #list) .. (collapsed and "  +" or "  -"))
	panel.prev:SetShown(paged)
	panel.next:SetShown(paged)
	UI.SetEnabled(panel.prev, page > 1)
	UI.SetEnabled(panel.next, page < panel.pages)
	local compact = ns.Get("ui.compact")
	local h, count = compact and 24 or 38, collapsed and 0 or math.min(limit, #list - (page-1)*limit)
	panel:SetSize(width, 24 + count*h)
	for i = 1, count do
		local item = list[(page-1)*limit+i]
		local row = rowFor(i)
		row.item = item
		row:ClearAllPoints()
		row:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -24-(i-1)*h)
		row:SetSize(width, h)
		row.icon:SetTexture(Theme.VerbIcon(item.kind) or Theme.Media("UI\\pin"))
		row.icon:SetVertexColor(Theme.Color(colors[item.kind] or "npc"))
		row.title:ClearAllPoints()
		row.title:SetPoint("TOPLEFT", 30, -4)
		row.title:SetSize(width - 98, 16)
		row.title:SetText(item.title)
		local detail = item.text
		if item.kind == "accept" then detail = L["Pick up"] elseif item.kind == "turnin" then detail = L["Turn in"] end
		local countText = UI.GuideFrame.GoalCount(item)
		row.detail:ClearAllPoints()
		row.detail:SetPoint("TOPLEFT", 30, -21)
		row.detail:SetSize(width - 98, 14)
		row.detail:SetText((countText ~= "" and not detail:find(countText, 1, true) and countText .. "  " or "") .. detail)
		row.detail:SetShown(not compact)
		local nav = ns.Nav
		row.distance:SetText(item.checklist and "" or nav and nav.FormatDistance and nav.FormatDistance(item.distance)
			or string.format(L["%d yd"], math.floor(item.distance + 0.5)))
		row:Show()
	end
	for i = count+1, #panel.rows do panel.rows[i].item = nil panel.rows[i]:Hide() end
	panel:Show()
	return panel:GetHeight() + 6
end

ns.On(ns.MSG.GUIDE_CHANGED, function() page = 1 end, Here)
