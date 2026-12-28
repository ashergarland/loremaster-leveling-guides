local _, ns = ...
local UI, Compat = ns.UI, ns.Compat
local buttons, holder, visibility = {}
local tip = rawget(_G, "GameTooltip")

local function leave(b)
	if tip and tip:IsOwned(b) then tip:Hide() end
end

local function restoreRow(b)
	local row = b.row
	if not row then return end
	row.icon:Show()
	if row.mark then row.mark:Show() end
	b.row = nil
end

local function clear(b)
	leave(b)
	restoreRow(b)
	b:Hide()
	b:SetAttribute("item1", nil)
	b.quest, b.itemID = nil, nil
end

local function createButton(parent)
	local b = CreateFrame("Button", nil, parent, "SecureActionButtonTemplate")
	b:RegisterForClicks("LeftButtonUp")
	b:SetAttribute("useOnKeyDown", false)
	b:SetAttribute("type1", "item")
	local edge = UI.Rect(b, "quest", 1)
	edge:SetAllPoints(b)
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetPoint("TOPLEFT", 1, -1)
	b.icon:SetPoint("BOTTOMRIGHT", -1, 1)
	b.icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)
	b.cooldown = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
	b.cooldown:SetAllPoints(b.icon)
	local light = UI.Rect(b, "quest", 0.22, "HIGHLIGHT")
	light:SetAllPoints(b)
	b:SetScript("OnEnter", function(self)
		if not tip or not self.itemID then return end
		tip:SetOwner(self, "ANCHOR_RIGHT")
		tip:SetItemByID(self.itemID)
		tip:Show()
	end)
	b:SetScript("OnLeave", leave)
	b:HookScript("OnHide", leave)
	-- Never change a pending click to a different item if the log or focus changed.
	b:HookScript("OnMouseDown", function(self) self.pressed = self.itemID end)
	b:HookScript("PreClick", function(self)
		if UI.InCombat() then return end
		if self.pressed ~= self.itemID or Compat.QuestItem(self.quest) ~= self.itemID then
			clear(self)
			ns.After(0, UI.Refresh)
		end
		self.pressed = nil
	end)
	return b
end

-- A visible secure click cannot move or change quests during lockdown.
function UI.QuestItemsPinned()
	if visibility == "show" then
		for _, b in ipairs(buttons) do if b.itemID then return true end end
	end
	return false
end

function UI.UpdateItemCooldowns()
	for _, b in ipairs(buttons) do
		if b.itemID then
			local id, _, start, duration = Compat.QuestItem(b.quest)
			if id == b.itemID and duration then b.cooldown:SetCooldown(start, duration) end
			b.cooldown:SetShown(id == b.itemID and duration ~= nil)
		end
	end
end

function UI.CombatVisibilityRule()
	return ns.Get("ui.combat") == "hide" and "[combat] hide; show" or "show"
end

-- Secure buttons must not protect the guide or its rows through an anchor chain.
function UI.SyncQuestItems(goals, nearby)
	if UI.InCombat() then return end
	for _, b in ipairs(buttons) do restoreRow(b) end
	if not goals and not nearby then
		for _, b in ipairs(buttons) do if b.itemID then clear(b) end end
		return
	end
	local used, seen = 0, {}
	local parent = ns.UIParent or UIParent
	local function place(row, quest, small)
		if not quest or seen[quest] or not row:IsVisible() then return end
		seen[quest] = true
		local id, icon, start, duration = Compat.QuestItem(quest)
		if not id then return end
		local x, y = row:GetLeft(), row:GetTop()
		if not x or not y then return end
		local rule = UI.CombatVisibilityRule()
		if rule ~= visibility then
			local register = ns.Api.Resolve("RegisterStateDriver")
			if not register then return end
			if not holder then
				holder = CreateFrame("Frame", nil, parent, "SecureHandlerStateTemplate")
				holder:SetAllPoints(parent)
				holder:SetFrameStrata("MEDIUM")
			end
			register(holder, "visibility", rule)
			visibility = rule
		end
		used = used + 1
		local b = buttons[used] or createButton(holder)
		buttons[used] = b
		if b.itemID ~= id then leave(b) end
		b.row = row
		row.icon:Hide()
		if row.mark then row.mark:Hide() end
		b.quest, b.itemID = quest, id
		b:SetFrameLevel(row:GetFrameLevel() + 2)
		b:SetScale(row:GetEffectiveScale() / parent:GetEffectiveScale())
		local size = math.min(small and 26 or 32, row:GetHeight() - 4)
		b:SetSize(size, size)
		b:ClearAllPoints()
		b:SetPoint("CENTER", parent, "BOTTOMLEFT", x + (small and 14 or 23), y - row:GetHeight()/2)
		b.icon:SetTexture(icon)
		b:SetAttribute("item1", "item:" .. id)
		if duration then b.cooldown:SetCooldown(start, duration) end
		b.cooldown:SetShown(duration ~= nil)
		b:Show()
	end

	if goals then
		for _, row in ipairs(goals) do place(row, row.itemQuest, false) end
	end
	if nearby and nearby:IsShown() then
		for _, row in ipairs(nearby.rows) do
			local item = row.item
			if item and item.kind ~= "accept" then place(row, item.quest, true) end
		end
	end
	for i = used + 1, #buttons do
		if buttons[i].itemID then clear(buttons[i]) end
	end
end
