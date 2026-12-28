-- Loremaster Leveling Guides Nav: colours and fonts.
-- Adapted from Polestar v0.5.0.3 (GPL-3.0-only), Nav/Nav.lua; see UPSTREAM.md.
--
-- Colours come from ns.Theme when it offers them (read at call time, hazard 2
-- of PORT_AUDIT 7.1). FALLBACK is read when Theme is absent or its call fails;
-- with Theme, every name below comes from the active scheme and refreshes on
-- Theme.OnChanged. The Theme API shape is UNVERIFIED: only guarded reads.

local _, ns = ...
local STANDARD_TEXT_FONT = rawget(_G, "STANDARD_TEXT_FONT")
local Nav = ns.Nav
local pcall, type, pairs, ipairs = pcall, type, pairs, ipairs

local FALLBACK = {
	accent = { 0.902, 0.729, 0.4 }, -- Dusk gold, #e6ba66
	success = { 0.42, 0.85, 0.6 },
	-- The arrow's own colours (far, near; their legible text forms), which
	-- follow accent and success unless the player picked their own.
	arrow = { 0.902, 0.729, 0.4 },
	arrowNear = { 0.42, 0.85, 0.6 },
	arrowText = { 0.902, 0.729, 0.4 },
	arrowNearText = { 0.42, 0.85, 0.6 },
	text = { 0.969, 0.973, 0.992 },
	textDim = { 0.765, 0.793, 0.868 },
	place = { 0.96, 0.68, 0.52 },
	ink = { 1, 1, 1 },    -- hairlines and washes
	shade = { 0, 0, 0 },  -- text shadows
}
-- Wash alphas by role, as Theme.WASH has them.
local FALLBACK_WASH = { mover = 0.06, border = 0.08 }
local palette = {}
for name, c in pairs(FALLBACK) do palette[name] = { c[1], c[2], c[3] } end

local function themeColor(name)
	local T = ns.Theme
	if type(T) ~= "table" then return nil end
	local ok, r, g, b
	if type(T.WorldColor) == "function" then
		ok, r, g, b = pcall(T.WorldColor, name)
	elseif name == "accent" and type(T.Accent) == "function" then
		ok, r, g, b = pcall(T.Accent)
	elseif type(T.Color) == "function" then
		ok, r, g, b = pcall(T.Color, name)
	end
	if ok and type(r) == "number" and type(g) == "number" and type(b) == "number" then return r, g, b end
end

-- A light palette (a parchment skin: dark ink on paper) can't colour text
-- the 3D world shows through: its ink vanishes over a night zone. Nav's
-- text (the arrow's lines, the leg prompts' lines on the game's dark
-- tooltip) then takes the palette's paper, outlined and shadowed in its
-- ink, and its coloured lines are lifted toward the paper until they read
-- on a night zone (WORLD_NIGHT) at the subject colours' floor (4.5:1).
local WORLD_NIGHT = { 0.086, 0.098, 0.122 }
local PAPER_TEXT, LIFTED = { "text", "textDim" }, { "place", "arrowText", "arrowNearText" }
local function overTheWorld(T, pal)
	local ok, light = pcall(function() return T.IsLightPalette(T.Palette()) end)
	if not (ok and light) then return end
	local pr, pg, pb = themeColor("panel")
	if not pb then return end
	-- The ink (the palette's text, read above) goes to the shadow first.
	local ink, shade = pal.text, pal.shade
	shade[1], shade[2], shade[3] = ink[1], ink[2], ink[3]
	for _, name in ipairs(PAPER_TEXT) do
		local c = pal[name]
		c[1], c[2], c[3] = pr, pg, pb
	end
	for _, name in ipairs(LIFTED) do
		local c = pal[name]
		for _ = 1, 24 do
			if T.Contrast(c, WORLD_NIGHT) >= 4.5 then break end
			c[1], c[2], c[3] = c[1] + (pr - c[1]) * 0.15, c[2] + (pg - c[2]) * 0.15, c[3] + (pb - c[3]) * 0.15
		end
	end
end

-- Nav's colours (`pal`: Nav's own, or a module's own table) read from the
-- theme as it answers now. -> pal
local function refreshPalette(pal)
	pal = pal or palette
	for name, fb in pairs(FALLBACK) do
		local r, g, b = themeColor(name)
		local c = pal[name]
		if not c then
			c = {}
			pal[name] = c
		end
		c[1], c[2], c[3] = r or fb[1], g or fb[2], b or fb[3]
	end
	local T = ns.Theme
	if type(T) == "table" and T.IsLightPalette and T.Palette and T.Contrast then overTheWorld(T, pal) end
	return pal
end

-- Whether the palette moved since the last theme change looked (the
-- colours as they were then kept in `seen`).
local seen = {}
local function paletteMoved()
	local moved = false
	for name, c in pairs(palette) do
		local s = seen[name]
		if not s then
			s = {}
			seen[name] = s
		end
		if s[1] ~= c[1] or s[2] ~= c[2] or s[3] ~= c[3] then
			s[1], s[2], s[3] = c[1], c[2], c[3]
			moved = true
		end
	end
	return moved
end

function Nav.RGB(name)
	local c = palette[name] or palette.text
	return c[1], c[2], c[3]
end

-- (pal?) -> pal: the theme's colours read again into `pal`, as Nav's own on
-- every theme change: the arrow keeps its own, read in its theme
-- (nav.arrowTheme, Theme.DrawAs).
Nav.ReadPalette = refreshPalette

-- An ink wash at one of the house alphas (Theme.Wash): r, g, b, a; in
-- `pal`'s ink (Nav.ReadPalette), Nav's own by default.
function Nav.Wash(role, pal)
	local T = ns.Theme
	local a = type(T) == "table" and type(T.WASH) == "table" and T.WASH[role] or nil
	if type(a) ~= "number" then a = FALLBACK_WASH[role] or FALLBACK_WASH.border end
	local c = (pal or palette).ink
	return c[1], c[2], c[3], a
end

-- HUD text: the theme's typeface at a size chosen for reading over the 3D
-- world, outlined so it survives bright terrain; the shadow stays dark
-- (shade, in `pal` as Nav.Wash).
function Nav.SetHudFont(fs, role, size, pal)
	local T = ns.Theme
	local done = false
	if type(T) == "table" and type(T.SetFace) == "function" and type(T.FontSpec) == "function" then
		done = pcall(function() T.SetFace(fs, (T.FontSpec(role)), size, "OUTLINE") end)
	end
	if not done then fs:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", size, "OUTLINE") end
	local c = (pal or palette).shade
	fs:SetShadowColor(c[1], c[2], c[3], 0.8)
	fs:SetShadowOffset(1, -1)
end

Nav.PaletteMoved = paletteMoved
