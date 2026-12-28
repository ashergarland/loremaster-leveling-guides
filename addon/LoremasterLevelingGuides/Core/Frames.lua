-- Loremaster Leveling Guides: frame parents, the hidden state and window dragging.
-- Frames are made by UI code; Core owns only what several modules share.
--
--   ns.UIParent          the client's UIParent (nil only where the client has none)
--   ns.HiddenFrame       a frame that is never shown: park a frame under it to take it off screen
--   ns.Hidden() -> boolean   whether the user has hidden Loremaster Leveling Guides's windows.
--                            Session state; the windows themselves are the UI's:
--                            each one asks ns.Hidden() and listens for ns.MSG.HIDDEN_CHANGED
--   ns.SetHidden(on)         changes it and sends ns.MSG.HIDDEN_CHANGED(on) once per change
--   ns.DragWindow(handle, frame, opts)
--       the left button held on `handle` moves `frame` with the pointer from the first
--       pixel it travels. The frame must be movable (frame:SetMovable(true)). While it
--       moves it hangs by its top-left corner off UIParent's bottom-left, moved by exactly
--       the pointer's travel, kept on screen if it is clamped there (SetClampedToScreen);
--       the frame's scale and the UI scale are both counted. A press that wanders under
--       4 physical pixels is a click: the release puts the frame back where it stood and
--       nothing is saved. The move runs on a driver frame of the module's own, so the
--       frame's and the handle's OnUpdate scripts stay theirs. The handle's OnMouseDown
--       and OnMouseUp scripts are replaced (not hooked) and an OnHide is hooked.
--       opts.locked() -> true: the press does nothing
--       opts.cancel() -> true: stop without moving or restoring protected anchors
--       opts.onStart(frame): the first pixel past the click slop
--       opts.onStop(frame):  after a move that changed it (save the spot here)
--   ns.StartDrag(handle, frame, opts, x0, y0) -> true once a move is under way
--       the same move started by code (x0, y0: the pointer's start in physical pixels)
--   ns.StopDrag(keepPosition, handle)    ends the move at the pointer, or where the frame is
--   ns.DragMoved(handle) -> boolean      the last press on `handle` moved its frame, so the
--                                        release is not a click
--   Frames.IsDragging() -> boolean
--
-- GetCursorPosition and IsMouseButtonDown are looked up with Api.Resolve; without
-- GetCursorPosition nothing drags. The algorithm is upstream Polestar's, rewritten
-- (see UPSTREAM.md).

local _, ns = ...
local Api, Events = ns.Api, ns.Events

local Frames = ns.NewModule("Frames")
ns.Frames = Frames

ns.UIParent = rawget(_G, "UIParent")

local createFrame = Api.Resolve("CreateFrame")
if createFrame then
	ns.HiddenFrame = createFrame("Frame")
	ns.HiddenFrame:Hide()
end

function Frames:OnInitialize()
	ns.UIParent = ns.UIParent or rawget(_G, "UIParent")
end

-- ---- the hidden state ---------------------------------------------------------

local hidden = false

function ns.Hidden()
	return hidden
end

function ns.SetHidden(on)
	on = on and true or false
	if on == hidden then return end
	hidden = on
	Events.Send(ns.MSG.HIDDEN_CHANGED, on)
end

-- ---- dragging -----------------------------------------------------------------

local DRAG_SLOP = 4

local dragging -- { frame, handle, opts, x0, y0, left, top, points, moved, past }
local driver
local movedHandles = setmetatable({}, { __mode = "k" })

local function cursor()
	local get = Api.Resolve("GetCursorPosition")
	if not get then return nil end
	local ok, x, y = pcall(get)
	if not ok or type(x) ~= "number" or type(y) ~= "number" or Api.IsSecret(x) or Api.IsSecret(y) then return nil end
	return x, y
end

local function dragTo(d)
	if d.opts.cancel and d.opts.cancel() then
		dragging = nil
		driver:Hide()
		return
	end
	local frame = d.frame
	local scale = frame:GetEffectiveScale()
	if not scale or scale <= 0 then return end
	local cx, cy = cursor()
	if not cx then return end
	local dx, dy = (cx - d.x0) / scale, (cy - d.y0) / scale
	if dx == 0 and dy == 0 and not d.moved then return end
	d.moved = true
	if not d.past and (cx - d.x0) ^ 2 + (cy - d.y0) ^ 2 >= DRAG_SLOP * DRAG_SLOP then
		d.past = true
		movedHandles[d.handle] = true
		if d.opts.onStart then Events.SafeCall(d.opts.onStart, frame) end
	end
	local left, top = d.left + dx, d.top + dy
	local parent = ns.UIParent
	if frame.IsClampedToScreen and frame:IsClampedToScreen() then
		local uiScale = parent:GetEffectiveScale()
		local width, height = parent:GetWidth() * uiScale / scale, parent:GetHeight() * uiScale / scale
		local w, h = frame:GetWidth(), frame:GetHeight()
		left = math.min(math.max(left, 0), math.max(0, width - w))
		top = math.max(math.min(top, height), math.min(height, h))
	end
	frame:ClearAllPoints()
	frame:SetPoint("TOPLEFT", parent, "BOTTOMLEFT", left, top)
end

local function dragEnd()
	local d = dragging
	if not d then return end
	dragging = nil
	if driver then driver:Hide() end
	if d.opts.cancel and d.opts.cancel() then return end
	if d.past then
		if d.opts.onStop then Events.SafeCall(d.opts.onStop, d.frame) end
	elseif d.moved then
		local frame = d.frame
		frame:ClearAllPoints()
		for _, p in ipairs(d.points) do frame:SetPoint(p.point, p.relativeTo, p.relativePoint, p.x, p.y) end
	end
end

local function step()
	local d = dragging
	if not d then return end
	dragTo(d)
	-- A release the handle did not hear (the pointer let go over another window).
	local down = Api.Resolve("IsMouseButtonDown")
	if down and not down("LeftButton") then dragEnd() end
end

local function getDriver()
	if driver then return driver end
	driver = createFrame("Frame")
	driver:Hide()
	driver:SetScript("OnUpdate", ns.Safe(step))
	return driver
end

function Frames.IsDragging()
	return dragging ~= nil
end

function ns.StartDrag(handle, frame, opts, x0, y0)
	if dragging or type(handle) ~= "table" or type(frame) ~= "table" or not ns.UIParent or not createFrame then return false end
	if frame.IsMovable and not frame:IsMovable() then return false end
	local left, top = frame:GetLeft(), frame:GetTop()
	if not (left and top) then return false end
	if not (x0 and y0) then x0, y0 = cursor() end
	if not (x0 and y0) then return false end
	movedHandles[handle] = nil
	local points = {}
	for i = 1, frame:GetNumPoints() do
		local point, relativeTo, relativePoint, x, y = frame:GetPoint(i)
		points[i] = { point = point, relativeTo = relativeTo, relativePoint = relativePoint, x = x, y = y }
	end
	dragging = { frame = frame, handle = handle, opts = opts or {}, x0 = x0, y0 = y0, left = left, top = top, points = points, moved = false }
	getDriver():Show()
	return true
end

function ns.StopDrag(keepPosition, handle)
	if not dragging or (handle and dragging.handle ~= handle) then return end
	if not keepPosition then dragTo(dragging) end
	dragEnd()
end

function ns.DragMoved(handle)
	return movedHandles[handle] == true
end

function ns.DragWindow(handle, frame, opts)
	opts = opts or {}
	handle:EnableMouse(true)
	handle:SetScript("OnMouseDown", function(self, button)
		if dragging then return end
		-- Any new press forgets the last move: a right-click after a drag is a click.
		movedHandles[self] = nil
		if button ~= "LeftButton" then return end
		if opts.locked and opts.locked() then return end
		ns.StartDrag(self, frame, opts)
	end)
	handle:SetScript("OnMouseUp", function(_, button)
		if button ~= "LeftButton" or not dragging or dragging.handle ~= handle then return end
		ns.StopDrag()
	end)
	handle:HookScript("OnHide", function()
		if dragging and dragging.handle == handle then dragEnd() end
	end)
end
