-- Show the finished guide and offer the applicable continuation on click.
--
--   UI.GuideEnd.Show(guideId) / Hide() / IsShown() / Frame()

local _, ns = ...
local UI, Theme = ns.UI, ns.Theme

local GE = {}
UI.GuideEnd = GE

local WIDTH, HEIGHT = 328, 120
local frame
local card

local function guideTitle(id)
	local Guides = ns.Guides
	local guide = Guides and Guides.Get and Guides.Get(id) or nil
	local title = type(guide) == "table" and (guide.title or guide.name) or nil
	if type(title) == "string" and title ~= "" then return title end
	return type(id) == "string" and id or nil
end

local function update(reason)
	local coordinator = ns.Coordinator
	local action = coordinator and coordinator.FinishAction and coordinator.FinishAction(card.id)
	frame.next.label:SetText(ns.L[action == "resume" and "Return to Leveling Guide" or "Continue"])
	frame.next:SetShown(action ~= nil)
	frame.close:ClearAllPoints()
	if action then
		frame.close:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -16, 12)
	else
		frame.close:SetPoint("BOTTOM", frame, "BOTTOM", 0, 12)
	end
	frame.status:SetText(reason or "")
	frame.status:SetShown(reason ~= nil)
	frame:SetHeight(HEIGHT + (reason and math.ceil(frame.status:GetStringHeight()) + 8 or 0))
	card.action = action
end

local function continue()
	local active, coordinator = card, ns.Coordinator
	if not (active and active.action and coordinator) then return end
	local ok, reason
	if active.action == "resume" then
		ok, reason = coordinator.Resume("leveling")
	else
		ok, reason = coordinator.Next()
	end
	-- A synchronous guide change may already have replaced this card.
	if card ~= active then return end
	if ok then GE.Hide()
	else update(reason or ns.L["Could not continue."]) end
end

local function build()
	if frame then return frame end
	frame = CreateFrame("Frame", nil, ns.UIParent or UIParent)
	frame:SetSize(WIDTH, HEIGHT)
	frame:SetFrameStrata("DIALOG")
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	Theme.Window(frame, 36)
	frame.heading = UI.Text(frame, "title", "accent", "CENTER")
	frame.heading:SetPoint("TOPLEFT", frame, "TOPLEFT", 52, -8)
	frame.heading:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -16, -8)
	frame.heading:SetHeight(20)
	frame.heading:SetText(ns.L["Guide complete"])
	frame.name = UI.Text(frame, "body", "text", "CENTER")
	frame.name:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -38)
	frame.name:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -38)
	frame.name:SetHeight(18)
	frame.level = UI.Text(frame, "small", "textDim", "CENTER")
	frame.level:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -58)
	frame.level:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -58)
	frame.level:SetHeight(14)
	frame.status = UI.Text(frame, "small", "text", "CENTER")
	frame.status:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -77)
	frame.status:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -77)
	frame.status:SetWordWrap(true)
	frame.next = UI.Button(frame, 166, 24, nil, continue)
	frame.next:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 16, 12)
	frame.close = UI.Button(frame, 120, 24, ns.L["Close"], function() GE.Hide() end)
	ns.DragWindow(frame, frame, { locked = function() return ns.Get("ui.locked") == true end })
	frame:SetPoint("CENTER", ns.UIParent or UIParent, "CENTER", 0, 120)
	frame:Hide()
	return frame
end

function GE.Frame() return frame end

function GE.Show(guideId)
	if type(ns.Hidden) == "function" and ns.Hidden() then return end
	build()
	card = { id = guideId }
	frame.name:SetText(guideTitle(guideId) or "")
	frame.level:SetText(UI.LevelText() or "")
	update()
	frame:Show()
end

function GE.Hide()
	card = nil
	if frame then frame:Hide() end
end

function GE.IsShown()
	return frame ~= nil and frame:IsShown() and true or false
end

function GE.GuideId() return card and card.id end
