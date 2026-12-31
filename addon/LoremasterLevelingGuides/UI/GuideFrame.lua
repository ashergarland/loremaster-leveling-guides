-- Loremaster Leveling Guides UI: chapter navigator, action card and nearby work.
-- Progress stays on the route even when the action card follows a nearby quest.
-- It draws what ns.Engine reports and changes nothing on its own: no route advance, no
-- quest accept or turn-in, no movement. Every Engine member is read at call time with a
-- nil guard; without an Engine the panel shows the "no guide" state.
--
--   UI.GuideFrame.Build() -> frame        (lazy; safe outside combat and in it: no protected frame)
--   UI.GuideFrame.SetWanted(bool) / IsShown() / Refresh() / Apply() / Frame()
--   settings (ns.Get "ui.*"): shown, locked, combat ("show"|"fade"|"hide"), x, y, scheme, opacity

local _, ns = ...
local UI, Theme = ns.UI, ns.Theme

local GF = {}
UI.GuideFrame = GF

local WIDTH, PAD = 340, 20
local ROW_H, MAX_TABS = 22, 4
local FADE_ALPHA = 0.35
local NOTE_MAX = 120

ns.RegisterDefaults("ui", { shown = true, locked = false, combat = "show", width = WIDTH,
	hideDungeons = false, hideRaids = false, hideBattlegrounds = false, hideArenas = false, hideOtherInstances = false,
	scale = 1, reduceMotion = false, targetList = true, targetPing = true, waypointHighlight = true,
	compact = false, showDone = false, upcoming = true })

local frame, inCombat, targetHolder, targetVisibility, dragging
local targetRows, MAX_TARGETS = {}, 6
local rows, tabs, itemRows = {}, {}, {}
local state = { index = nil, view = nil, levels = {} }

local SKIPPED = {
	manual = "Skipped", done = "Already done", credit = "Credited", inapplicable = "Not for you",
}

local MARK = { done = "check", blocked = "cross", unknown = "info", skipped = "skip", open = "circle" }

local function L(text) return ns.L[text] end

local function flag(api, ...)
	local ok, value = ns.Api.Call(api, ...)
	if ok and not ns.Api.IsSecret(value) and type(value) == "boolean" then return value end
end

local function targetMacro(name)
	-- Start from no target so a miss cannot ping the previous unit and a
	-- repeated click doesn't cycle past the nearest match.
	local target = "/cleartarget [nocombat]\n/targetexact [nocombat] " .. name
	local ping = rawget(_G, "SLASH_PING1")
	if ns.Get("ui.targetPing") == false or flag("IsInGroup") ~= true or
		(flag("IsInRaid") ~= false and not (flag("UnitIsGroupLeader", "player") or flag("UnitIsGroupAssistant", "player"))) or
		type(ping) ~= "string" or not ping:match("^/[A-Za-z\128-\255]+$") then return target end
	return target .. "\n/stopmacro [@target,noexists][combat]\n" .. ping .. " [@target]"
end

local tooltip = UI.Tooltip

-- The secure exact-name macro clears the old target before looking for a match.
-- A miss or an unreadable unit keeps the sword icon, never the previous portrait.
local function showPortrait(b, mouse, down)
	if down or mouse ~= "LeftButton" or not b.mob or UI.InCombat() then return end
	if flag("UnitExists", "target") ~= true or flag("UnitIsPlayer", "target") ~= false then return end
	local ok, level = ns.Api.Call("UnitLevel", "target")
	if ok then state.levels[b.mob] = ns.Compat.Read.integer(level, 1) end
	if ns.Api.Call("SetPortraitTexture", b.portrait, "target") then
		b.portrait:Show()
		b.sword:Hide()
	end
	GF.Refresh()
end

local function protectedLocked()
	return inCombat or UI.InCombat()
end

local function pinned()
	return protectedLocked() and UI.QuestItemsPinned()
end

local function targetGrip(button)
	-- A separate mouse region keeps a drag from firing the secure targeting macro.
	local grip = CreateFrame("Frame", nil, button)
	grip:SetPoint("RIGHT", -2, 0)
	grip:SetSize(20, 20)
	for x = -2, 2, 4 do
		for y = -4, 4, 4 do
			local dot = UI.Rect(grip, "accent", 0.85)
			dot:SetSize(2, 2)
			dot:SetPoint("CENTER", x, y)
		end
	end
	tooltip(grip, L("Drag to move the target list."))
	ns.DragWindow(grip, targetHolder, {
		locked = protectedLocked, cancel = protectedLocked,
		onStart = function(holder) holder.moving = true end,
		onStop = function(holder)
			holder.moving = nil
			local x, y = holder:GetLeft(), holder:GetTop()
			if x and y then ns.Set("ui.targetPosition", { x = x * holder:GetScale(), y = y * holder:GetScale() }) end
		end,
	})
	button.grip = grip
end

local function syncTarget(names, y, goalTop)
	if protectedLocked() then return 0 end
	local pos = ns.Get("ui.targetPosition")
	local detached = type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number"
	local hunt = goalTop ~= nil
	local filtered, seen = {}, {}
	local ok, locale = ns.Api.Call("GetLocale")
	if names and y and (not dragging or detached) and ns.Get("ui.targetList") ~= false and ok and not ns.Api.IsSecret(locale)
		and (locale == "enUS" or locale == "enGB") then
		for _, name in ipairs(names) do
			if type(name) == "string" and #name <= 80 and name:match("^[%w][%w .'-]*$") and not seen[name] then
				filtered[#filtered + 1], seen[name] = name, true
				if #filtered == MAX_TARGETS then break end
			end
		end
	end
	local parent = ns.UIParent or UIParent
	local left, top = frame:GetLeft(), frame:GetTop()
	if not left or not top then filtered = {} end
	if #filtered == 0 and not targetHolder then return 0 end
	local rule = UI.CombatVisibilityRule()
	if rule ~= targetVisibility then
		local register = ns.Api.Resolve("RegisterStateDriver")
		if not register then return 0 end
		if not targetHolder then
			-- An anchor to the guide panel would protect that panel in combat.
			targetHolder = CreateFrame("Frame", nil, parent, "SecureHandlerStateTemplate")
			targetHolder:SetMovable(true)
			targetHolder:SetClampedToScreen(true)
			targetHolder:SetFrameStrata("MEDIUM")
			targetHolder:SetFrameLevel(frame:GetFrameLevel() + 2)
		end
		register(targetHolder, "visibility", rule)
		targetVisibility = rule
	end
	local scale = frame:GetEffectiveScale() / parent:GetEffectiveScale()
	local side, w = nil, 205
	if hunt and not detached and left then
		if left >= w + 8 then side = left - w - 8
		elseif (left + frame:GetWidth() + w + 8) * scale <= parent:GetWidth() then side = left + frame:GetWidth() + 8 end
	end
	local h = hunt and 30 or 22
	local width = (detached or side) and w or frame:GetWidth() - 2 * PAD
	if #filtered > 0 and not targetHolder.moving then
		local height = #filtered * (h + 2) - 2
		local x = detached and pos.x / scale or side or left + PAD
		local t = detached and pos.y / scale or top - (side and goalTop or y)
		targetHolder:SetScale(scale)
		targetHolder:SetSize(width, height)
		targetHolder:ClearAllPoints()
		targetHolder:SetPoint("TOPLEFT", parent, "BOTTOMLEFT",
			math.max(0, math.min(x, parent:GetWidth() / scale - width)),
			math.min(parent:GetHeight() / scale, math.max(height, t)))
	end
	for i, name in ipairs(filtered) do
		local b = targetRows[i]
		if not b then
			b = CreateFrame("Button", nil, targetHolder, "SecureActionButtonTemplate")
			Theme.Trim(b)
			b.sword = UI.Glyph(b, "icon-kill", 22, "quest")
			b.sword:SetPoint("LEFT", 5, 0)
			b.portrait = b:CreateTexture(nil, "ARTWORK")
			b.portrait:SetPoint("LEFT", 3, 0)
			b.portrait:Hide()
			b.label = UI.Text(b, "label", "accent", "CENTER")
			b:RegisterForClicks("LeftButtonDown", "LeftButtonUp")
			b:SetAttribute("useOnKeyDown", false)
			b:SetAttribute("type1", "macro")
			b:HookScript("PostClick", showPortrait)
			tooltip(b, L("Target the nearest matching unit. Group ping follows if enabled and allowed."))
			targetGrip(b)
			targetRows[i] = b
		end
		b:SetSize(width, h)
		if not hunt or b.mob ~= name then b.portrait:Hide() end
		b.mob = hunt and name or nil
		b.portrait:SetSize(26, 26)
		b.sword:SetSize(19, 19)
		b.sword:SetShown(hunt and not b.portrait:IsShown() or false)
		b.label:ClearAllPoints()
		b.label:SetPoint("LEFT", b, "LEFT", hunt and 30 or 4, 0)
		b.label:SetPoint("RIGHT", b, "RIGHT", -22, 0)
		b.label:SetJustifyH(hunt and "LEFT" or "CENTER")
		b.label:SetTextColor(Theme.Color(hunt and "place" or "accent"))
		b.label:SetText(hunt and name or string.format(L("Target: %s"), name))
		b:ClearAllPoints()
		b:SetPoint("TOPLEFT", targetHolder, "TOPLEFT", 0, -(i - 1) * (h + 2))
		b:SetAttribute("macrotext1", targetMacro(name))
		b:Show()
	end
	for i = #filtered + 1, #targetRows do
		targetRows[i]:Hide()
		targetRows[i].mob = nil
		targetRows[i].portrait:Hide()
		targetRows[i]:SetAttribute("macrotext1", nil)
	end
	return (detached or side) and 0 or #filtered * (h + 2)
end

local function clip(text, max)
	if type(text) ~= "string" then return nil end
	if #text > max then
		local count, cut = 0
		for i in text:gmatch("()[^\128-\191]") do
			count = count + 1
			if count == max then cut = i end
			if count > max then return text:sub(1, cut - 1) .. "…" end
		end
	end
	return text
end

local function instructionHeight(label, text, minimum)
	label:SetHeight(0)
	label:SetText(text)
	local height = math.max(minimum, math.ceil(label:GetStringHeight()) + 2)
	label:SetHeight(height)
	return height
end

local function setMark(texture, kind, color)
	local path = Theme.Media("UI\\" .. (MARK[kind] or "circle"))
	texture:SetTexture(path or ns.Media.Fallback("white"))
	texture:SetVertexColor(Theme.Color(color))
end

-- The label of one goal: the Engine's display text, verbatim.
function GF.GoalLabel(goal)
	return type(goal.text) == "string" and goal.text or ""
end

-- "2/5" when there is a count to show; a goal that is unknown or blocked says so in one word.
function GF.GoalCount(goal)
	if goal.blocked then return L("blocked") end
	if goal.unknown then return L("unknown") end
	local need, have = goal.need, goal.have
	if type(need) == "number" and need > 1 then
		return string.format("%d/%d", type(have) == "number" and have or 0, need)
	end
	return ""
end

local function goalState(goal)
	if goal.blocked then return "blocked" end
	if goal.unknown then return "unknown" end
	if goal.done then return "done" end
	return "open"
end

-- ---- building ------------------------------------------------------------------------------------

local function makeRow(parent, i)
	local row = CreateFrame("Button", nil, parent)
	row:SetSize(WIDTH - 2 * PAD, ROW_H)
	row:RegisterForClicks("LeftButtonUp")
	row.current = UI.Rect(row, "accent", 0.10)
	row.current:SetAllPoints(row)
	row.outline = Theme.Trim(row, true)
	row.detail = UI.Text(row, "small", "textDim")
	row.detail:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 42, 4)
	row.detail:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 4)
	row.detail:SetWordWrap(true)
	row.hover = UI.Rect(row, "ink", 0.08)
	row.hover:SetAllPoints(row)
	row.hover:Hide()
	row.mark = row:CreateTexture(nil, "ARTWORK")
	row.mark:SetSize(14, 14)
	row.mark:SetPoint("LEFT", row, "LEFT", 8, 0)
	row.icon = row:CreateTexture(nil, "ARTWORK")
	row.icon:SetSize(14, 14)
	row.icon:SetPoint("LEFT", row.mark, "RIGHT", 6, 0)
	row.count = UI.Text(row, "number", "textDim", "RIGHT")
	row.count:SetPoint("RIGHT", row, "RIGHT", -9, 0)
	row.count:SetWidth(52)
	row.label = UI.Text(row, "goal", "text")
	row.label:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
	row.label:SetPoint("RIGHT", row.count, "LEFT", -4, 0)
	row.label:SetWordWrap(true)
	row:SetScript("OnEnter", function(self) if self.manual then self.hover:Show() end end)
	row:SetScript("OnLeave", function(self) self.hover:Hide() end)
	row:SetScript("OnClick", function(self)
		-- A manual goal is the player's own tick; nothing else is ever clicked for them.
		if not pinned() and self.manual and self.stepIndex and self.goalIndex then
			UI.EngineCall("ToggleGoal", self.stepIndex, self.goalIndex)
			GF.Refresh()
		end
	end)
	rows[i] = row
	return row
end

-- A quest's usable item belongs to the quest, not to one objective. The secure
-- button is placed over `icon`; the icon stays as a stand-in while it cannot be.
local ITEM_H = 32
local function makeItemRow(parent, i)
	local row = CreateFrame("Frame", nil, parent)
	row:SetSize(WIDTH - 2 * PAD, ITEM_H)
	row.icon = row:CreateTexture(nil, "ARTWORK")
	row.icon:SetSize(ITEM_H - 4, ITEM_H - 4)
	row.icon:SetPoint("LEFT", row, "LEFT", 9, 0)
	row.icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)
	row.label = UI.Text(row, "goal", "text")
	row.label:SetPoint("LEFT", row.icon, "RIGHT", 7, 0)
	row.label:SetPoint("RIGHT", row, "RIGHT", -6, 0)
	row.label:SetWordWrap(false)
	itemRows[i] = row
	return row
end

local function makeTab(parent, i)
	local tab = UI.Button(parent, 80, 20, "", function(self)
		if self.tabId ~= nil then
			UI.EngineCall("SelectTab", self.tabId)
			GF.Refresh()
		end
	end)
	tabs[i] = tab
	return tab
end

function GF.Frame() return frame end

function GF.Build()
	if frame then return frame end
	frame = CreateFrame("Frame", nil, ns.UIParent or UIParent)
	frame:SetSize(WIDTH, 120)
	frame:SetFrameStrata("MEDIUM")
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	-- Extend Moonwell's decorative crown above the shared controls.
	Theme.Window(frame, 52, 12)

	local header = CreateFrame("Frame", nil, frame)
	header:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
	header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
	header:SetHeight(52)
	frame.header = header
	frame.title = UI.Text(header, "title", "accent")
	frame.title:SetPoint("LEFT", header, "LEFT", 71, 4)
	frame.close = UI.IconButton(header, "close", L("Hide guide"), function() GF.SetWanted(false) end)
	frame.close:SetPoint("RIGHT", header, "RIGHT", -PAD, 4)
	frame.compact = UI.IconButton(header, "compact", L("Toggle compact layout"), function()
		ns.Set("ui.compact", not ns.Get("ui.compact"))
	end)
	frame.compact:SetPoint("RIGHT", frame.close, "LEFT", -2, 0)
	frame.gear = UI.IconButton(header, "gear", L("Settings"), function() UI.Options.Toggle() end)
	frame.gear:SetPoint("RIGHT", frame.compact, "LEFT", -2, 0)
	frame.title:SetPoint("RIGHT", frame.gear, "LEFT", -4, 0)

	frame.guides = UI.Button(frame, 82, 22, L("Guides"), function()
		if ns.Browser and ns.Browser.Open then ns.Browser.Open() end
	end)
	frame.guides:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -56)
	frame.settings = UI.Button(frame, 80, 22, L("Settings"), function()
		if UI.Options then UI.Options.Toggle() end
	end)
	frame.settings:SetPoint("LEFT", frame.guides, "RIGHT", 4, 0)
	frame.highlight = UI.Button(frame, 92, 22, L("Highlight"), function()
		if ns.Nav and ns.Nav.HighlightTarget then ns.Nav.HighlightTarget() end
	end)
	frame.highlight:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, -56)
	tooltip(frame.highlight, L("Highlight this waypoint for you only."))

	frame.barBg = Theme.Art(header, "track", "BORDER")
	frame.barBg:SetPoint("TOPLEFT", header, "TOPLEFT", 71, -36)
	frame.barBg:SetHeight(10)
	frame.barFill = Theme.Art(header, "fill", "ARTWORK")
	frame.barFill:SetPoint("LEFT", frame.barBg, "LEFT", 4, 0)
	frame.barFill:SetHeight(6)
	frame.progressFlash = UI.Rect(header, "ink", 0.38, "OVERLAY")
	frame.progressFlash:SetAllPoints(frame.barFill)
	frame.progressFlash:Hide()
	frame.progress = UI.Text(frame, "small", "textDim")
	frame.zone = UI.Text(frame, "small", "textDim", "RIGHT")

	frame.empty = UI.Text(frame, "body", "textDim", "CENTER")
	frame.empty:SetWordWrap(true)
	frame.empty:SetText(L("No guide"))
	frame.approachIcon = frame:CreateTexture(nil, "ARTWORK")
	frame.approachIcon:SetSize(16, 16)
	frame.approachIcon:Hide()

	frame.stepTitle = UI.Text(frame, "display", "text")
	frame.stepTitle:SetWordWrap(true)
	frame.focusMark = UI.Glyph(frame, "dart", 16)
	frame.upcoming = UI.Text(frame, "label", "textDim")
	frame.resume = UI.Button(frame, 200, 22, "", function() UI.WhileHere.Focus(nil) end)
	Theme.Repaint(function() frame.resume.label:SetTextColor(Theme.Color("accent")) end)
	frame.resume.label:SetTextColor(Theme.Color("accent"))
	frame.fold = UI.Button(frame, 90, 18, "", function()
		state.expanded = not state.expanded
		GF.Refresh()
	end)
	frame.note = UI.Text(frame, "note", "textDim")
	frame.note:SetWordWrap(true)
	frame.tip = CreateFrame("Frame", nil, frame)
	frame.tip:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, 6)
	frame.tip:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, 6)
	Theme.Trim(frame.tip)
	frame.tip.label = UI.Text(frame.tip, "body", "quest")
	frame.tip.label:SetPoint("LEFT", PAD, 0)
	frame.tip.label:SetWordWrap(true)
	frame.tip:Hide()
	frame.spots = UI.Button(frame, 190, 22, L("Next search spot"), function()
		if ns.Nav and ns.Nav.NextSpot then ns.Nav.NextSpot() end
	end)
	UI.Glyph(frame.spots, "pin", 14):SetPoint("LEFT", 6, 0)
	tooltip(frame.spots, L("Click here or on the arrow to check the next search spot."))
	frame.spots:Hide()
	frame.noteHit = CreateFrame("Frame", nil, frame)
	frame.noteHit:SetAllPoints(frame.note)
	frame.noteHit:EnableMouse(true)
	frame.noteHit:Hide()
	tooltip(frame.noteHit, function(self) return self.detail end)
	frame.reason = UI.Text(frame, "small", "warning")
	for i = 1, MAX_TABS do makeTab(frame, i) end

	frame.skip = UI.Button(frame, 90, 22, L("Skip step"), function()
		if pinned() then return end
		local index = state.index
		if not index then return end
		local view = state.view
		if view and view.deferred then return end
		if view and view.skipped == "manual" then UI.EngineCall("Unskip", index) else UI.EngineCall("SkipStep", index) end
		GF.Refresh()
	end)
	tooltip(frame.skip, function()
		if state.view and state.view.skipped == "manual" then return L("Restore this step.") end
		if frame.skip:IsEnabled() then return L("Skip this quest and any quests that require it.") end
		return L("This step is required or its quest type is unknown.")
	end)
	frame.steps = UI.Button(frame, 90, 22, L("Steps"), function()
		local SL = UI.StepList
		if SL and SL.Toggle then SL.Toggle() end
	end)
	frame.revisit = UI.Button(frame, 140, 22, L("Revisit skipped"), function()
		if not pinned() and UI.StepList then UI.StepList.Revisit() end
	end)
	frame.revisit:Hide()

	ns.DragWindow(header, frame, {
		locked = function() return pinned() or ns.Get("ui.locked") == true end,
		onStart = function()
			dragging = true
			if not ns.Get("ui.targetPosition") then syncTarget() end
			if not inCombat then UI.SyncQuestItems() end
		end,
		onStop = function(f)
			dragging = false
			local left, top = f:GetLeft(), f:GetTop()
			if left and top then
				local scale = f:GetScale()
				ns.Set("ui.x", left * scale)
				ns.Set("ui.y", top * scale)
			end
			GF.Refresh()
		end,
	})
	frame:SetScript("OnShow", function()
		GF.Refresh()
		UI.Launcher.Refresh()
	end)
	frame:SetScript("OnHide", function()
		ns.Fire(ns.MSG.GUIDE_PANEL_HIDDEN)
		if UI.StepList then UI.StepList.Hide() end
		UI.Launcher.Refresh()
		syncTarget()
		if not inCombat then UI.SyncQuestItems() end
	end)
	GF.Place()
	frame:Hide()
	return frame
end

function GF.Place()
	if pinned() then return end
	if not frame then return end
	local x, y = ns.Get("ui.x"), ns.Get("ui.y")
	frame:ClearAllPoints()
	if type(x) == "number" and type(y) == "number" then
		local scale = frame:GetScale()
		frame:SetPoint("TOPLEFT", ns.UIParent or UIParent, "BOTTOMLEFT", x / scale, y / scale)
	else
		frame:SetPoint("TOPRIGHT", ns.UIParent or UIParent, "TOPRIGHT", -40, -200)
	end
end

-- ---- state -----------------------------------------------------------------------------------------

local instanceSettings = {
	party = "ui.hideDungeons", raid = "ui.hideRaids", pvp = "ui.hideBattlegrounds", arena = "ui.hideArenas",
}

local function combatMode()
	local mode = ns.Get("ui.combat")
	return UI.COMBAT_MODES[mode] and mode or "show"
end

-- Whether the window may be on screen now: wanted, not hidden by the UI-hide switch, and
-- not hidden by the combat rule. Plain frames only, so combat changes no protected state.
function GF.ShouldShow()
	if ns.Get("ui.shown") == false then return false end
	if type(ns.Hidden) == "function" and ns.Hidden() then return false end
	if inCombat and combatMode() == "hide" then return false end
	if ns.Compat and ns.Compat.IsInInstance then
		local inside, kind = ns.Compat.IsInInstance()
		if inside and ns.Get(instanceSettings[kind] or "ui.hideOtherInstances") then return false end
	end
	return true
end

function GF.Apply()
	if not frame then return end
	local fade = inCombat and combatMode() == "fade"
	frame:SetAlpha(fade and FADE_ALPHA or Theme.GroundAlpha())
	if targetHolder then targetHolder:SetAlpha(fade and FADE_ALPHA or 1) end
	if not pinned() then frame:SetShown(GF.ShouldShow()) end
end

function GF.SetWanted(on)
	ns.Set("ui.shown", on and true or false)
	if on then GF.Build() end
	GF.Apply()
end

function GF.IsShown()
	return frame ~= nil and frame:IsShown() and true or false
end

-- ---- drawing ---------------------------------------------------------------------------------------

local function layoutTabs(y)
	local list = UI.EngineCall("GetTabs")
	local shown = 0
	if type(list) == "table" and #list > 1 then
		local x = PAD
		for i = 1, math.min(#list, MAX_TABS) do
			local entry = list[i]
			local tab = tabs[i]
			local label, id, active
			if type(entry) == "table" then
				label = entry.label or entry.name or entry.title
				id = entry.guideId
				if id == nil then id = entry.id end
				if id == nil then id = entry.key end
				if id == nil then id = i end
				active = entry.selected or entry.active
			else
				label, id = tostring(entry), i
			end
			tab.tabId = id
			tab.label:SetText(clip(tostring(label or i), 14))
			tab.label:SetTextColor(Theme.Color(active and "accent" or "textDim"))
			tab:ClearAllPoints()
			tab:SetPoint("TOPLEFT", frame, "TOPLEFT", x, -y)
			local tabWidth = math.min(80, (frame:GetWidth() - 2*PAD + 4)/math.min(#list, MAX_TABS) - 4)
			tab:SetWidth(tabWidth)
			tab:Show()
			x = x + tabWidth + 4
			shown = i
		end
	end
	for i = shown + 1, MAX_TABS do tabs[i]:Hide() end
	return shown > 0 and 26 or 0
end

local function fadeProgress(header, elapsed)
	header.flashTime = header.flashTime - elapsed
	if header.flashTime <= 0 or ns.Get("ui.reduceMotion") then
		frame.progressFlash:Hide()
		header:SetScript("OnUpdate", nil)
	else
		frame.progressFlash:SetAlpha(header.flashTime / 0.4)
	end
end

local function drawProgress(y, index)
	local p = UI.EngineCall("GetProgress")
	local total = type(p) == "table" and p.stepsTotal or nil
	local done = type(p) == "table" and p.stepsDone or 0
	local width = frame:GetWidth() - 2 * PAD
	local track = frame:GetWidth() - 71 - PAD
	frame.barBg:SetWidth(track)
	local frac = (type(total) == "number" and total > 0) and math.min(1, (done or 0) / total) or 0
	frame.barFill:SetWidth(math.max(0.001, (track - 8) * frac))
	frame.barFill:SetShown(frac > 0)
	if state.fraction and frac > state.fraction and not ns.Get("ui.reduceMotion") then
		frame.header.flashTime = 0.4
		frame.progressFlash:SetAlpha(1)
		frame.progressFlash:Show()
		frame.header:SetScript("OnUpdate", fadeProgress)
	elseif frac == 0 or ns.Get("ui.reduceMotion") then
		frame.progressFlash:Hide()
		frame.header:SetScript("OnUpdate", nil)
	end
	state.fraction = frac
	frame.progress:ClearAllPoints()
	frame.progress:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
	frame.progress:SetWidth(width / 2)
	if type(total) == "number" and total > 0 and index then
		local number = UI.EngineCall("StepNumber", index) or index
		frame.progress:SetText(string.format(L("Step %d of %d"), math.min(number, total), total))
	else
		frame.progress:SetText("")
	end
	return 18
end

local function hideCard()
	frame.tip:Hide()
	frame.spots:Hide()
	frame.focusMark:Hide()
	frame.fold:Hide()
	frame.resume:Hide()
	frame.upcoming:Hide()
	if frame.nearby then frame.nearby:Hide() end
	frame.noteHit:Hide()
	frame.stepTitle:Hide()
	frame.note:Hide()
	frame.reason:Hide()
	for _, row in ipairs(rows) do row:Hide() end
	for _, row in ipairs(itemRows) do row.itemQuest = nil row:Hide() end
	frame.skip:Hide()
	frame.steps:Hide()
end

local function pinnedCount(row, task)
	if not task or not task.have or task.need ~= row.taskNeed then return end
	row.count:SetText(GF.GoalCount(task))
	-- Some localized labels include the count too. Only change the numbers
	-- in the existing slot, never replace the label with a different task.
	if task.text and row.goalText and task.text ~= row.goalText
		and task.text:gsub("%d+%s*/%s*%d+", "#") == row.goalText:gsub("%d+%s*/%s*%d+", "#") then
		row.label:SetText(task.text)
	end
end

local function refreshPinnedCounts()
	if state.guide ~= UI.EngineCall("GetGuideId") then return end
	local step = state.index and UI.EngineCall("GetStepView", state.index)
	if not step then return end
	local final = {}
	for _, row in ipairs(rows) do
		local parent = step.goals and step.goals[row.parentIndex]
		local goal = parent and (parent.tasks or { parent })[row.taskIndex]
		if parent and row:IsShown() and row.parentQuest == parent.quest then
			-- Live labels can include changing counts. At readiness the view drops
			-- its tasks, but the pinned rows still need the last personal snapshot.
			if row.objectiveIndex and parent.quest and (parent.done or not goal or not goal.objectiveIndex) then
				local q = parent.quest
				final[q] = final[q] or ns.QuestState.Objectives(q) or {}
				pinnedCount(row, final[q][row.objectiveIndex])
			elseif goal and row.objectiveIndex and row.objectiveIndex == goal.objectiveIndex then
				pinnedCount(row, goal)
			elseif goal and not row.objectiveIndex and row.goalText == goal.text then
				row.count:SetText(GF.GoalCount(goal))
			end
		end
	end
end

-- The window is built on demand: when something is there to show (an Engine) or the player asks.
function GF.Refresh()
	if not frame then
		if not ns.Engine or ns.Get("ui.shown") == false then return end
		GF.Build()
		GF.Apply()
	end
	-- Keep the labels aligned with the secure click areas until combat ends.
	if not frame:IsShown() then return end
	if pinned() then refreshPinnedCounts() return end
	local width = math.max(320, math.min(540, tonumber(ns.Get("ui.width")) or WIDTH))
	local scale = math.max(0.75, math.min(1.5, tonumber(ns.Get("ui.scale")) or 1))
	frame:SetWidth(width)
	if frame:GetScale() ~= scale then frame:SetScale(scale) GF.Place() end
	local live = UI.EngineCall("GetStepIndex")
	local focus, manual = UI.EngineCall("GetNearbyFocus")
	local index = focus or live
	local view = index and UI.EngineCall("GetStepView", index) or nil
	if index ~= state.index then state.expanded, state.levels = false, {} end
	state.index, state.view = view and index or nil, view
	state.guide = UI.EngineCall("GetGuideId")

	local guide = UI.EngineCall("GetGuide")
	local starter = not guide and not view and UI.EngineCall("GetStarter")
	local title = type(guide) == "table" and (guide.title or guide.name) or nil
	if type(title) ~= "string" then title = nil end
	frame.title:SetWordWrap(not title and not starter)
	frame.title:SetText(clip(title or ns.DISPLAY_NAME, 40))
	UI.SetEnabled(frame.guides, ns.Browser and ns.Browser.Open ~= nil)
	local nav = ns.Nav
	frame.highlight:SetShown(ns.Get("ui.waypointHighlight") ~= false and nav and nav.GetTarget and nav.GetTarget() ~= nil)
	local compact = ns.Get("ui.compact") == true and view ~= nil
	frame.guides:SetShown(not compact)
	frame.settings:SetShown(not compact)
	frame.gear:SetShown(compact)
	if compact then frame.highlight:Hide() end
	local top = compact and 56 or 84
	frame.approachIcon:Hide()
	frame.revisit:Hide()

	if type(view) ~= "table" then
		hideCard()
		if not inCombat then UI.SyncQuestItems() end
		frame.barBg:Hide()
		frame.barFill:Hide()
		frame.progressFlash:Hide()
		frame.header:SetScript("OnUpdate", nil)
		state.fraction = nil
		frame.progress:Hide()
		frame.zone:Hide()
		for i = 1, MAX_TABS do tabs[i]:Hide() end
		frame.empty:ClearAllPoints()
		if starter and starter.travel and starter.detail then
			frame.title:SetText(starter.title)
			frame.approachIcon:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -top)
			frame.approachIcon:SetTexture(Theme.VerbIcon("accept"))
			frame.approachIcon:Show()
			frame.stepTitle:ClearAllPoints()
			frame.stepTitle:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + 22, -top)
			frame.stepTitle:SetWidth(width - 2 * PAD - 22)
			top = top + instructionHeight(frame.stepTitle, starter.instruction, 22) + 4
			frame.stepTitle:Show()
			frame.empty:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -top)
			frame.empty:SetWidth(width - 2 * PAD)
			top = top + instructionHeight(frame.empty, starter.detail, 18)
			frame.empty:Show()
			frame:SetHeight(top + PAD)
			syncTarget()
			return
		end
		frame.empty:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -top)
		frame.empty:SetWidth(width - 2 * PAD)
		local text = L("No guide")
		local co = ns.Coordinator
		local selection = not guide and co and co.Current and co.Current()
		if selection and selection.parked then
			frame.title:SetText(L("Guide paused"))
			text = selection.blockers[1].reasons[1]
		elseif guide then
			text = UI.EngineCall("IsFinished") and L("Guide complete") or L("No active step")
		elseif starter then
			frame.title:SetText(clip(starter.title or L("Starter quests"), 40))
			text = clip(starter.instruction or starter.text, NOTE_MAX)
		end
		local height = instructionHeight(frame.empty, text, 24)
		frame.empty:Show()
		local button = selection and selection.parked and frame.revisit or frame.steps
		button:ClearAllPoints()
		button:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, -(top + height + 6))
		UI.SetEnabled(button, button == frame.revisit)
		button:Show()
		frame:SetHeight(top + height + 28 + PAD)
		syncTarget()
		return
	end

	frame.empty:Hide()
	frame.barBg:Show()
	frame.progress:Show()
	local y = top
	y = y + drawProgress(y, live)
	frame.zone:ClearAllPoints()
	frame.zone:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, -top)
	frame.zone:SetWidth((width - 2 * PAD) / 2)
	frame.zone:SetText(view.travelZone or guide and guide.zoneName or "")
	frame.zone:Show()
	y = y + layoutTabs(y)
	frame.resume:SetShown(manual == true)
	if manual then
		local route = UI.EngineCall("GetStepView", UI.EngineCall("GetGroupedStep") or live)
		frame.resume:ClearAllPoints()
		frame.resume:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
		frame.resume:SetWidth(width - 2*PAD)
		frame.resume.label:SetText(string.format(L("Back to route: %s"), route and route.title or ""))
		y = y + 26
	end

	local skipped = view.skipped
	local tokenColor = skipped and "textMuted" or ((view.state == "done") and "success" or "text")
	frame.stepTitle:ClearAllPoints()
	frame.stepTitle:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD+21, -y)
	frame.stepTitle:SetWidth(width - 2 * PAD - 21)
	frame.focusMark:ClearAllPoints()
	frame.focusMark:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y-3)
	frame.focusMark:Show()
	local titleHeight = instructionHeight(frame.stepTitle, clip(view.title or "", 80), 22)
	frame.stepTitle:SetTextColor(Theme.Color(tokenColor))
	frame.stepTitle:Show()
	y = y + titleHeight + 3

	local visible, quests, done, first, hunt = {}, {}, 0, nil, false
	local parents, tasks = {}, {}
	local fold = not ns.Get("ui.showDone") and view.state ~= "done"
	for pi, parent in ipairs(view.goals or {}) do
		if not parent.inapplicable then
			for ti, goal in ipairs(parent.tasks or { parent }) do
				parents[goal], tasks[goal] = pi, ti
				local finished = goal.done and not goal.manual and goal.t ~= "achieve"
				if finished then done = done + 1 end
				if not first and not goal.done and not goal.optional and goal.t ~= "achieve" then first = goal end
				if goal.t == "kill" and not goal.done and goal.target and not skipped then hunt = true end
				if not skipped and not goal.done and not goal.manual and goal.t ~= "accept" then
					quests[goal] = parent.quest
				end
				if not finished or not fold or state.expanded then visible[#visible+1] = goal end
			end
		end
	end
	local items, itemSeen = 0, {}
	for _, goal in ipairs(visible) do
		local quest = quests[goal]
		if quest and not itemSeen[quest] then
			itemSeen[quest] = true
			local id, icon, _, _, name = ns.Compat.QuestItem(quest)
			if id then
				items = items + 1
				local row = itemRows[items] or makeItemRow(frame, items)
				row.itemQuest = quest
				row:ClearAllPoints()
				row:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
				row:SetWidth(width - 2 * PAD)
				row.icon:SetTexture(icon)
				row.label:SetText(name or L("Quest item"))
				row:Show()
				y = y + ITEM_H + 2
			end
		end
	end
	for i = items + 1, #itemRows do
		itemRows[i].itemQuest = nil
		itemRows[i]:Hide()
	end
	local note = clip(view.note, NOTE_MAX)
	frame.tip:Hide()
	if hunt and note and note ~= "" then
		frame.tip.label:SetWidth(width - 2 * PAD)
		local height = instructionHeight(frame.tip.label, note, 18) + 14
		local parent = ns.UIParent or UIParent
		if frame:GetTop() and (frame:GetTop() + height + 6) * scale <= parent:GetHeight() then
			frame.tip:SetHeight(height)
			frame.tip:Show()
		end
	end
	if note and note ~= "" and not skipped and not frame.tip:IsShown() then
		frame.note:ClearAllPoints()
		frame.note:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
		frame.note:SetWidth(width - 2 * PAD)
		local height = instructionHeight(frame.note, note, 16)
		frame.note:Show()
		frame.noteHit.detail = view.note
		frame.noteHit:SetShown(note ~= view.note)
		y = y + height + 2
	else
		frame.note:Hide()
		frame.noteHit:Hide()
	end

	-- One short status line for the step as a whole; never a paragraph.
	local reason
	if skipped then
		reason = L(SKIPPED[skipped] or "Skipped")
	elseif view.state == "blocked" then
		reason = L("Blocked")
	elseif view.state == "unknown" then
		reason = L("Can't tell yet")
	end
	if reason then
		frame.reason:ClearAllPoints()
		frame.reason:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
		frame.reason:SetWidth(width - 2 * PAD)
		frame.reason:SetHeight(14)
		frame.reason:SetText(reason)
		frame.reason:SetTextColor(Theme.StateColor(skipped and "skipped" or view.state))
		frame.reason:Show()
		y = y + 16
	else
		frame.reason:Hide()
	end

	local goalTop = y
	for i = 1, math.max(#visible, #rows) do
		if not rows[i] then makeRow(frame, i) end
		local row, goal = rows[i], visible[i]
		if goal then
			row.parentIndex, row.taskIndex = parents[goal], tasks[goal]
			row.parentQuest, row.goalText = view.goals[row.parentIndex].quest, goal.text
			row.objectiveIndex, row.taskNeed = goal.objectiveIndex, goal.need
			local gs = goalState(goal)
			local kill = goal.t == "kill" and not goal.done and not skipped and goal.target ~= nil
			row.current:SetShown(kill and goal ~= first)
			for _, edge in ipairs(row.outline) do
				edge:SetShown(goal == first)
			end
			row.stepIndex, row.goalIndex, row.manual = index, goal.index or i, goal.manual and true or false
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
			row:SetWidth(width - 2 * PAD)
			setMark(row.mark, MARK[gs] and gs or "open", gs == "open" and "textMuted" or (gs == "done" and "success" or (gs == "blocked" and "danger" or "warning")))
			local icon = Theme.VerbIcon(goal.t)
			if icon then
				row.icon:SetTexture(icon)
				row.icon:SetVertexColor(Theme.Color(goal == first and "accent" or "textMuted"))
			else
				row.icon:SetTexture(nil)
			end
			local label = GF.GoalLabel(goal)
			if goal.optional then label = label .. " (" .. L("optional") .. ")" end
			local detail = kill and not compact and goal.detail
			local level = kill and state.levels[goal.target]
			if level and not compact then
				local levelText = string.format(L("Level %d"), level)
				detail = detail and (detail .. "  " .. levelText) or levelText
			end
			local extra = detail and instructionHeight(row.detail, detail, 14) + 4 or 0
			row.detail:SetShown(extra > 0)
			row.label:ClearAllPoints()
			row.label:SetPoint("LEFT", row.icon, "RIGHT", 6, extra / 2)
			row.label:SetPoint("RIGHT", row.count, "LEFT", -4, extra / 2)
			local height = instructionHeight(row.label, label, kill and not compact and 30 or ROW_H) + extra
			if goal == first then height = height + (compact and 4 or 8) end
			row:SetHeight(height)
			row.label:SetTextColor(Theme.Color((gs == "done" or skipped) and "textMuted" or (goal == first and "text" or "textDim")))
			local count = GF.GoalCount(goal)
			if kill and goal.need == 1 and goal.have ~= nil then count = string.format("%d/1", goal.have) end
			row.count:SetText(count)
			if goal == first and gs == "open" and type(goal.need) == "number" and goal.need < 1000 then
				row.count:SetFont(Theme.Font("title"))
				row.count:SetTextColor(Theme.Color("quest"))
			else
				row.count:SetFont(Theme.Font("number"))
				row.count:SetTextColor(Theme.StateColor(gs))
			end
			row:Show()
			y = y + height + (kill and 4 or 0)
		else
			row.goalIndex, row.manual = nil, nil
			row:Hide()
		end
	end
	frame.fold:SetShown(fold and done > 0)
	if fold and done > 0 then
		frame.fold:ClearAllPoints()
		frame.fold:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y-2)
		frame.fold.label:SetText(string.format(state.expanded and L("- %d done") or L("+ %d done"), done))
		y = y + 21
	end

	local targets = view.targets or (view.targetName and { view.targetName })
	local targetHeight = syncTarget(targets, y + 4, hunt and goalTop or nil)
	y = y + 6 + targetHeight
	local point = nav and nav.GetTarget and nav.GetTarget()
	frame.spots:SetShown(point and point.stepIndex == index and point.spots and #point.spots > 1 and nav.NextSpot ~= nil or false)
	if frame.spots:IsShown() then
		frame.spots:ClearAllPoints()
		frame.spots:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
		frame.spots:SetWidth(width - 2*PAD)
		frame.spots.label:SetText(string.format(L("Next search spot (%d)"), #point.spots))
		y = y + 26
	end
	y = y + UI.WhileHere.Layout(frame, y, width - 2*PAD)
	frame.upcoming:Hide()
	if not focus and not compact and not view.travelZone and ns.Get("ui.upcoming") and guide and guide.steps then
		for i = live+1, #guide.steps do
			local nextView = UI.EngineCall("GetStepView", i)
			if nextView and not nextView.skipped and nextView.state ~= "done" then
				if UI.WhileHere.Shows(i) then break end
				frame.upcoming:ClearAllPoints()
				frame.upcoming:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
				frame.upcoming:SetSize(width-2*PAD, 18)
				frame.upcoming:SetText(string.format(L("Up next: %s"), nextView.title))
				frame.upcoming:Show()
				y = y + 22
				break
			end
		end
	end
	frame.skip:ClearAllPoints()
	frame.skip:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -y)
	frame.skip.label:SetText(skipped == "manual" and L("Undo skip") or L("Skip step"))
	local canSkip = ns.Engine and (not ns.Engine.CanSkipStep or UI.EngineCall("CanSkipStep", index))
	UI.SetEnabled(frame.skip, (not skipped and view.state ~= "done" and canSkip) or skipped == "manual" and not view.deferred)
	frame.skip:SetShown(not focus)
	frame.steps:ClearAllPoints()
	frame.steps:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, -y)
	UI.SetEnabled(frame.steps, UI.StepList ~= nil)
	frame.steps:Show()
	frame:SetHeight(y + 22 + PAD)
	if not inCombat and not dragging then UI.SyncQuestItems(itemRows, frame.nearby) end

	local SL = UI.StepList
	if SL and SL.Anchor then SL.Anchor() end
end

-- ---- wiring ---------------------------------------------------------------------------------------

local function refresh() UI.Refresh() end

local MSG = ns.MSG
ns.On(MSG.GUIDE_CHANGED, function()
	state.expanded, state.levels, state.fraction = false, {}, nil
	local GE = UI.GuideEnd
	if GE and GE.Hide then GE.Hide() end
	refresh()
end, GF)
ns.On(MSG.STEP_CHANGED, refresh, GF)
ns.On(MSG.STEP_STATE, refresh, GF)
ns.On(MSG.WAYPOINT_CHANGED, refresh, GF)
ns.On(ns.Constants.MESSAGE_PREFIX .. "NAV_TARGET_CHANGED", refresh, GF)
ns.On(MSG.MODE_CHANGED, refresh, GF)
ns.On(MSG.GUIDE_FINISHED, function(guideId, runId)
	-- The Coordinator may have already moved to another chapter in this event.
	if guideId ~= UI.EngineCall("GetGuideId") then return end
	local currentRun = UI.EngineCall("GetRunId")
	if runId and currentRun and runId ~= currentRun then return end
	UI.ShowGuideEnd(guideId)
end, GF)
ns.On(MSG.HIDDEN_CHANGED, function() GF.Apply() end, GF)
ns.On(MSG.SETTING_CHANGED, function(path)
	if path == "nav.distanceUnit" then refresh() end
	if type(path) == "string" and path:find("^ui%.") then
		if path == "ui.x" or path == "ui.y" then return end
		GF.Apply()
		refresh()
	end
end, GF)

ns.RegisterEvent("PLAYER_REGEN_DISABLED", function()
	inCombat = true
	if targetHolder then
		targetHolder.moving = nil
		for _, row in ipairs(targetRows) do ns.StopDrag(true, row.grip) end
	end
	GF.Apply()
end, GF)
ns.RegisterEvent("PLAYER_REGEN_ENABLED", function()
	inCombat = false
	if frame and UI.QuestItemsPinned() then GF.Place() end
	GF.Apply()
	if GF.IsShown() then GF.Refresh() else syncTarget() UI.SyncQuestItems() end
end, GF)
local itemUpdatePending
local function updateItems()
	if itemUpdatePending or not GF.IsShown() or not state.index then return end
	if inCombat and not UI.QuestItemsPinned() then return end
	itemUpdatePending = true
	ns.After(0, function()
		itemUpdatePending = nil
		if pinned() then UI.UpdateItemCooldowns()
		elseif GF.IsShown() and state.index and not inCombat and not dragging then UI.Refresh() end
	end)
end
ns.On(MSG.QUEST_STATE, updateItems, GF)
ns.RegisterEvent("BAG_UPDATE_DELAYED", updateItems, GF)
ns.RegisterEvent("BAG_UPDATE_COOLDOWN", updateItems, GF)
ns.RegisterEvent("GROUP_ROSTER_UPDATE", refresh, GF)
ns.RegisterEvent("DISPLAY_SIZE_CHANGED", refresh, GF)
ns.RegisterEvent("UI_SCALE_CHANGED", refresh, GF)
ns.RegisterEvent("PLAYER_ENTERING_WORLD", GF.Apply, GF)
ns.RegisterEvent("ZONE_CHANGED_NEW_AREA", GF.Apply, GF)

ns.OnLogin(function()
	inCombat = UI.InCombat()
	GF.Refresh()
	local lastMap, lastX, lastY, lastGen
	ns.NewTicker(1, function()
		if not GF.IsShown() or not state.index or ns.Get("ui.nearby") == false then return end
		local map, x, y = ns.Compat.GetPlayerMapPosition()
		local generation = UI.EngineCall("NearbyRevision")
		if generation ~= lastGen or map ~= lastMap or x ~= lastX or y ~= lastY then
			if map ~= lastMap or x ~= lastX or y ~= lastY then UI.EngineCall("RefreshNearbyPosition") end
			lastMap, lastX, lastY, lastGen = map, x, y, generation
			GF.Refresh()
		end
	end)
end)
