-- Loremaster Leveling Guides packs: the pack registry, handles, lifecycle and /llg packs (PACK_CONTRACT 2, 7.1 to 7.4).
-- Validation is Validate*.lua (pure); the guide registry is Guides.lua. This file owns everything
-- that touches state: who holds a pack id, what a handle may register, finalization, persistence.
--
--   RegisterPack(meta) -> handle | nil, err          (also published as ns.RegisterPack)
--   handle:RegisterGuide(def) -> ok, err            handle:RegisterCatalog(index) -> ok, err
--   List() GetCatalog(packId) Problems()            /llg packs [problems]
--   _Forget(packId)                                 test hook: makes the registry lose a pack (G02)
--
-- Nothing here raises to a pack file: every public entry point is pcall-wrapped and returns at most two values.

local ns = _G.LoremasterLevelingGuides
local Packs = ns.Packs
local K, V = Packs._K, Packs._V
local Guides = ns.Guides
local Events, SavedVars = ns.Events, ns.SavedVars

local E, W = K.ERROR, K.WARNING

local packs = {}       -- pack id -> record (accepted packs only)
local order = {}       -- accepted pack ids in registration order
local refusedList = {} -- records of refused packs, oldest first (capped at K.MAX_REFUSED)
local refusedTotal = 0 -- every refusal this session, listed or not
local states = setmetatable({}, { __mode = "k" }) -- handle -> record

local MAX_RECORDED_ERRORS = 20

-- Q8 (UNVERIFIED): the client fires ADDON_LOADED for an addon after every one of its files has run
-- (PACK_CONTRACT 2.7). This is the single place that assumption is made: finalizeAddon (a pack's own
-- ADDON_LOADED) and finalizeOpen (the safety net: PLAYER_LOGIN, and the next frame after a registration
-- that arrives after login) are the only triggers, and CLOSE_AFTER_FINALIZE decides whether a registration
-- after finalization is refused. If the assumption turns out wrong, change those three things.
local CLOSE_AFTER_FINALIZE = true

----------------------------------------------------------------------------------------------------
-- services (read at call time; A2's services may be absent, Core's Events is not)

local function say(text)
	local print = ns.Print
	if type(print) ~= "function" then return end
	if #text > K.PRINT_TEXT then text = text:sub(1, K.PRINT_TEXT - 3) .. "..." end
	pcall(print, text)
end

-- Refusal notices (a refused pack, refused guide or catalog data) share one budget per session, so a
-- flood of bad registrations cannot flood the chat. /llg packs problems always lists everything.
local refusalPrints, refusalSuppressed = 0, false

local function sayRefusal(lines)
	if refusalPrints >= K.MAX_PRINTED_REFUSALS then
		if not refusalSuppressed then
			refusalSuppressed = true
			say("packs: further refusals are not printed this session; /llg packs problems lists them all")
		end
		return
	end
	refusalPrints = refusalPrints + 1
	for i = 1, #lines do say(lines[i]) end
end

local function changedMessage()
	local msg = ns.MSG
	local name = type(msg) == "table" and msg.PACKS_CHANGED or nil
	if type(name) == "string" and name ~= "" then return name end
	return K.MSG_PACKS_CHANGED
end

local function fire(...)
	local message = changedMessage()
	if type(ns.Fire) == "function" then
		pcall(ns.Fire, message, ...)
	elseif Events and Events.Send then
		pcall(Events.Send, message, ...)
	end
end

local function cleanText(value, limit)
	if type(value) == "number" then return value end
	if type(value) ~= "string" then return nil end
	local s = value:gsub("[%c|]", "?")
	if #s > limit then s = s:sub(1, limit - 3) .. "..." end
	return s
end

----------------------------------------------------------------------------------------------------
-- problems

local function record(rec, kind, id, message, code, severity)
	rec.count = rec.count + 1
	if #rec.list >= K.MAX_STORED_PROBLEMS then
		if not rec.overflow then
			rec.overflow = true
			rec.list[#rec.list + 1] = {
				kind = "warning",
				pack = rec.id,
				message = "pack " .. rec.id .. ": more than " .. K.MAX_STORED_PROBLEMS .. " problems; the rest are counted but not listed",
				severity = W,
			}
		end
		return
	end
	rec.list[#rec.list + 1] = { kind = kind, pack = rec.id, id = id, message = message, code = code, severity = severity }
end

-- Drops stored entries of one guide (a replacement or a successful retry supersedes them).
local function dropGuideProblems(rec, gid)
	local kept, removed = {}, 0
	for i = 1, #rec.list do
		local e = rec.list[i]
		if e.id == gid and (e.kind == "warning" or e.kind == "guide-refused") then
			removed = removed + 1
		else
			kept[#kept + 1] = e
		end
	end
	if removed > 0 then
		rec.list = kept
		rec.count = rec.count - removed
	end
end

local function split(list)
	local errors, warnings = {}, {}
	for i = 1, #list do
		if list[i].severity == E then
			errors[#errors + 1] = list[i]
		else
			warnings[#warnings + 1] = list[i]
		end
	end
	return errors, warnings
end

local function summary(errors)
	local text = errors[1].message
	if #errors > 1 then text = text .. " (+" .. (#errors - 1) .. " more)" end
	return text
end

-- A problem of a registry-only code (G02, G03, P05), in the message style of section 9.
local function registryProblem(scope, id, code, where, what)
	local r = V.report(scope, V.idText(id))
	V.add(r, code, E, where, where, what)
	return r.list[1]
end

----------------------------------------------------------------------------------------------------
-- persistence (account DB: progress.packs; never a name or a GUID)

-- The table installed at progress.packs. SavedVars.Set installs it once; every later write goes into it in
-- place, so a registration costs one record, not a copy of the whole table.
local saved

local function savedTable()
	local db = ns.DB
	if type(db) ~= "table" or type(db.progress) ~= "table" then return nil end
	local current = SavedVars.Get("progress", K.PROGRESS_KEY, nil)
	if saved ~= nil and current == saved then return saved end
	local target = type(current) == "table" and current or {}
	if SavedVars.Set("progress", K.PROGRESS_KEY, target) ~= true then return nil end
	saved = target
	return saved
end

-- The stored record of a pack from an earlier session, read before anything is written. A database from a newer
-- runtime is read here as well, though it is never written.
local function readPrevious(rec)
	if rec.previousSeen or type(ns.DB) ~= "table" or type(ns.DB.progress) ~= "table" then return end
	rec.previousSeen = true
	local stored = SavedVars.Get("progress", K.PROGRESS_KEY, nil)
	local old = type(stored) == "table" and stored[rec.id] or nil
	if type(old) == "table" and (type(old.version) == "string" or type(old.dataSchema) == "number") then
		rec.previous = {
			version = type(old.version) == "string" and old.version or nil,
			dataSchema = type(old.dataSchema) == "number" and old.dataSchema or nil,
		}
	end
end

local function persist(recs)
	if #recs == 0 then return false end
	for i = 1, #recs do
		if not SavedVars.IsForbiddenKey(recs[i].id) then readPrevious(recs[i]) end
	end
	local into = savedTable()
	if not into then return false end
	for i = 1, #recs do
		local rec = recs[i]
		if not SavedVars.IsForbiddenKey(rec.id) then
			into[rec.id] = {
				id = rec.id,
				version = rec.version,
				dataSchema = rec.dataSchema,
				gameBuild = rec.gameBuild,
				status = rec.status,
				state = rec.finalized and "ok" or "pending",
				problems = rec.count,
			}
		end
	end
	return true
end

local function accepted()
	local out = {}
	for i = 1, #order do out[#out + 1] = packs[order[i]] end
	return out
end

-- Writes every accepted pack once; `prune` also drops stored ids that no pack registered this session.
-- With no accepted pack nothing is written or pruned: the stored history stays (all pack addons disabled).
local function flush(prune)
	local recs = accepted()
	if #recs == 0 or not persist(recs) then return false end
	local into = savedTable()
	if prune and into then
		for key in pairs(into) do
			if packs[key] == nil then into[key] = nil end
		end
	end
	return true
end

----------------------------------------------------------------------------------------------------
-- finalization (the Q8 assumption lives in finalizeAddon)

local function finalize(rec, reason)
	if rec.finalized then return end
	rec.finalized = true
	if CLOSE_AFTER_FINALIZE then rec.closed = true end

	local defs = Guides._PackGuides(rec.id)
	if #defs == 0 then
		record(rec, "no-guides", nil, "pack " .. rec.id .. ": no guide was registered (no-guides)", nil, W)
	end

	local catalog = rec.catalog
	local list = V.linkCheck({ pack = rec.meta, defs = defs, catalog = catalog, mode = "registry", resolve = Guides.Exists })
	local errors, warnings = split(list)
	if #errors > 0 then
		for i = 1, math.min(#errors, MAX_RECORDED_ERRORS) do
			record(rec, "catalog-refused", nil, errors[i].message, errors[i].code, errors[i].severity)
		end
		rec.catalog = nil
	elseif catalog then
		Guides._SetCatalog(rec.id, catalog)
		rec.finalCatalog = catalog
	end
	for i = 1, #warnings do
		record(rec, "warning", nil, warnings[i].message, warnings[i].code, warnings[i].severity)
	end
	if not catalog and not rec.catalogAttempted then
		record(rec, "no-catalog", nil, "pack " .. rec.id .. ": no catalog was registered; the browser lists its guides flat (no-catalog)", nil, W)
	end

	if reason == "login" or reason == "late" then
		local when = reason == "login" and "at login" or "on the frame after it registered"
		record(rec, "warning", nil, "pack " .. rec.id .. ": no ADDON_LOADED of its addon " .. V.show(rec.addon)
			.. " finalized it, so it was finalized " .. when .. "; check that meta.addon is the pack's own addon folder ("
			.. reason .. "-finalize)", nil, W)
	end

	persist({ rec })

	local refused = 0
	for i = 1, #rec.list do
		local kind = rec.list[i].kind
		if kind == "guide-refused" or kind == "catalog-refused" then refused = refused + 1 end
	end
	if refused > 0 then
		sayRefusal({ "pack " .. rec.id .. ": " .. refused .. " problem(s) refused guide or catalog data; /llg packs problems lists them" })
	end
	fire(reason or "finalized", rec.id)
end

local function finalizeAddon(addonName)
	local due = {}
	for i = 1, #order do
		local rec = packs[order[i]]
		if rec and rec.addon == addonName and not rec.finalized then due[#due + 1] = rec end
	end
	for i = 1, #due do finalize(due[i]) end
end

-- The safety net: `addon` in a pack's meta is the pack's own claim, so a pack that names an addon that never
-- reports ADDON_LOADED would stay open to registrations indefinitely. Everything still open at PLAYER_LOGIN is
-- finalized (reason "login"); a pack registered after login gets the same net one frame later (reason "late").
local function finalizeOpen(reason)
	local due = {}
	for i = 1, #order do
		local rec = packs[order[i]]
		if rec and not rec.finalized then due[#due + 1] = rec end
	end
	for i = 1, #due do finalize(due[i], reason) end
end

local lateSweepPending = false

local function loggedIn()
	local bootstrap = ns.Bootstrap
	return type(bootstrap) == "table" and type(bootstrap.IsLoggedIn) == "function" and bootstrap.IsLoggedIn() == true
end

-- Core's timer service (ns.After) when present, else the client timer through Core's Api; nil when neither exists.
local function timerAfter()
	if type(ns.After) == "function" then return ns.After end
	local api = ns.Api
	local after = type(api) == "table" and type(api.Resolve) == "function" and api.Resolve("C_Timer.After") or nil
	if type(after) ~= "function" then return nil end
	return function(delay, fn) return pcall(after, delay, fn) end
end

-- One sweep at a time, on the next frame. With no timer the sweep is not scheduled (ns.After would run it at once,
-- inside the registration call, before the rest of the pack's files have run), so the pack waits for its ADDON_LOADED.
local function scheduleLateSweep()
	if lateSweepPending or not loggedIn() then return end
	local after = timerAfter()
	if not after then return end
	lateSweepPending = true
	local scheduling = true
	local function sweep()
		if scheduling then return end
		lateSweepPending = false
		(Events and Events.SafeCall or pcall)(finalizeOpen, "late")
	end
	local ok, scheduled = pcall(after, 0, sweep)
	scheduling = false
	if not ok or scheduled ~= true then lateSweepPending = false end
end

----------------------------------------------------------------------------------------------------
-- handles

local methods = {}
local handleMeta = { __index = methods, __metatable = "locked" }

local function stateOf(handle)
	local rec = type(handle) == "table" and states[handle] or nil
	if not rec then return nil, "not a pack handle (use the handle RegisterPack returned, with a colon call)" end
	return rec
end

-- A handle must still belong to the registry's holder of its pack id (G02) and the pack must be open.
local function openState(handle, scope, id)
	local rec, why = stateOf(handle)
	if not rec then return nil, why end
	if packs[rec.id] ~= rec then
		local p = registryProblem(scope, id, "G02", "pack", "pack " .. V.show(rec.id) .. " is not registered or was refused")
		return nil, p.message, p, rec
	end
	if rec.closed then
		return nil, scope .. " " .. V.idText(id) .. ": registration is closed; pack " .. rec.id .. " was finalized when its addon finished loading", nil, rec
	end
	return rec
end

local function registerGuide(handle, def)
	local gid = type(def) == "table" and def.id or nil
	local rec, why, problem, owner = openState(handle, "guide", gid)
	if not rec then
		if owner then record(owner, "guide-refused", type(gid) == "string" and gid or nil, why, problem and problem.code, E) end
		return false, why
	end

	local list = V.validateGuide(def, { pack = rec.meta })
	local errors, warnings = split(list)
	local id = type(gid) == "string" and gid or nil
	if #errors == 0 then
		local holder = Guides._Holder(gid)
		if holder ~= nil and holder ~= rec.id then
			errors[1] = registryProblem("guide", gid, "G03", "id", "id " .. V.show(gid) .. " is already held by pack " .. V.show(holder))
		end
	end
	if #errors > 0 then
		for i = 1, math.min(#errors, MAX_RECORDED_ERRORS) do
			record(rec, "guide-refused", id, errors[i].message, errors[i].code, errors[i].severity)
		end
		return false, summary(errors)
	end

	local added, replaced, conflicts = Guides._Add(def, rec.id)
	if not added then
		local p = registryProblem("guide", gid, "G03", "id", "id " .. V.show(gid) .. " is already held by pack " .. V.show(replaced))
		record(rec, "guide-refused", id, p.message, p.code, E)
		return false, p.message
	end
	dropGuideProblems(rec, gid)
	if replaced then
		record(rec, "guide-replaced", gid, "guide " .. V.idText(gid) .. ": replaced an earlier registration by the same pack")
	else
		rec.guides = rec.guides + 1
	end
	for i = 1, #warnings do
		record(rec, "warning", gid, warnings[i].message, warnings[i].code, warnings[i].severity)
	end
	for i = 1, #(conflicts or {}) do
		local c = conflicts[i]
		record(rec, "warning", gid, "guide " .. V.idText(gid) .. ": goals: " .. c.kind .. " " .. c.id .. " is named " .. V.show(c.kept)
			.. " by guide " .. V.idText(c.by) .. " and " .. V.show(c.other) .. " here; the first name is kept (name conflict)", nil, W)
	end
	return true
end

local function registerCatalog(handle, index)
	local known = type(handle) == "table" and states[handle] or nil
	local rec, why, problem, owner = openState(handle, "catalog", known and known.id or nil)
	if not rec then
		if owner then record(owner, "catalog-refused", nil, why, problem and problem.code, E) end
		return false, why
	end
	if rec.catalog then return false, "catalog already registered" end
	rec.catalogAttempted = true

	local list = V.validateCatalog(index, { pack = rec.meta })
	local errors, warnings = split(list)
	if #errors > 0 then
		for i = 1, math.min(#errors, MAX_RECORDED_ERRORS) do
			record(rec, "catalog-refused", nil, errors[i].message, errors[i].code, errors[i].severity)
		end
		return false, summary(errors)
	end
	rec.catalog = index
	for i = 1, #warnings do
		record(rec, "warning", nil, warnings[i].message, warnings[i].code, warnings[i].severity)
	end
	return true
end

function methods.RegisterGuide(self, def)
	local ok, a, b = pcall(registerGuide, self, def)
	if ok then return a, b end
	return false, "guide: internal error: " .. tostring(a)
end

function methods.RegisterCatalog(self, index)
	local ok, a, b = pcall(registerCatalog, self, index)
	if ok then return a, b end
	return false, "catalog: internal error: " .. tostring(a)
end

----------------------------------------------------------------------------------------------------
-- RegisterPack

local function copyMeta(meta)
	local copy = {}
	for key, value in pairs(meta) do
		if Packs._Grammar.KNOWN_PACK[key] then
			if type(value) == "table" then
				local t = {}
				for k, v in pairs(value) do t[k] = v end
				copy[key] = t
			else
				copy[key] = value
			end
		end
	end
	return copy
end

local function newRecord(id, meta)
	return {
		id = id,
		addon = meta and cleanText(meta.addon, K.MAX_ADDON) or nil,
		version = meta and cleanText(meta.version, K.MAX_VERSION) or nil,
		dataSchema = meta and type(meta.dataSchema) == "number" and meta.dataSchema or nil,
		gameBuild = meta and cleanText(meta.gameBuild, K.MAX_VERSION) or nil,
		status = meta and cleanText(meta.status, K.META_LIMITS.status) or nil,
		title = meta and cleanText(meta.title, K.MAX_TITLE_PACK) or nil,
		guides = 0,
		list = {},
		count = 0,
		finalized = false,
		closed = false,
		catalogAttempted = false,
	}
end

local function refusePack(meta, errors)
	local isTable = type(meta) == "table"
	local rec = newRecord(V.idText(isTable and meta.id or nil), isTable and meta or nil)
	rec.refused = true
	for i = 1, math.min(#errors, MAX_RECORDED_ERRORS) do
		record(rec, errors[i].kind or "pack-refused", nil, errors[i].message, errors[i].code, errors[i].severity)
	end
	rec.count = #errors
	rec.message = errors[1].message
	refusedTotal = refusedTotal + 1
	if #refusedList < K.MAX_REFUSED then refusedList[#refusedList + 1] = rec end
	local lines = {}
	for i = 1, math.min(#errors, K.MAX_PRINTED) do lines[#lines + 1] = errors[i].message end
	if #errors > K.MAX_PRINTED then
		lines[#lines + 1] = "pack " .. rec.id .. ": +" .. (#errors - K.MAX_PRINTED) .. " more reasons, see /llg packs"
	end
	sayRefusal(lines)
	return nil, summary(errors)
end

local function limitProblem(id)
	return {
		kind = "pack-limit",
		severity = E,
		message = "pack " .. V.idText(id) .. ": id: at most " .. K.MAX_PACKS .. " packs are accepted per session; this one is refused (pack-limit)",
	}
end

local function registerPack(meta)
	local id = type(meta) == "table" and meta.id or nil
	local holder = type(id) == "string" and packs[id] or nil
	if holder and meta.addon == holder.addon then
		return nil, "pack " .. V.idText(id) .. ": already registered"
	end

	local errors, warnings = split(V.validatePack(meta))
	if holder then
		table.insert(errors, 1, registryProblem("pack", id, "P05", "id",
			"id " .. V.show(id) .. " is already registered by addon " .. V.show(holder.addon) .. "; addon " .. V.show(meta.addon) .. " is refused"))
	end
	if #errors == 0 and #order >= K.MAX_PACKS then errors[1] = limitProblem(id) end
	if #errors > 0 then return refusePack(meta, errors) end

	local rec = newRecord(id, meta)
	rec.meta = copyMeta(meta)
	packs[id] = rec
	order[#order + 1] = id
	for i = 1, #warnings do
		record(rec, "warning", nil, warnings[i].message, warnings[i].code, warnings[i].severity)
	end

	local handle = setmetatable({}, handleMeta)
	states[handle] = rec
	persist({ rec })
	scheduleLateSweep()
	return handle
end

function Packs.RegisterPack(meta)
	local ok, a, b = pcall(registerPack, meta)
	if ok then return a, b end
	return nil, "pack: internal error: " .. tostring(a)
end
ns.RegisterPack = Packs.RegisterPack

----------------------------------------------------------------------------------------------------
-- queries

local function describe(rec)
	local out = {
		id = rec.id,
		addon = rec.addon,
		title = rec.title,
		version = rec.version,
		dataSchema = rec.dataSchema,
		gameBuild = rec.gameBuild,
		status = rec.status,
		guides = rec.guides,
		problems = rec.count,
	}
	if rec.refused then
		out.state = "refused"
		out.message = rec.message
	else
		out.state = rec.finalized and "ok" or "pending"
		if rec.previous then out.previous = { version = rec.previous.version, dataSchema = rec.previous.dataSchema } end
	end
	return out
end

function Packs.List()
	local out = {}
	for i = 1, #order do out[#out + 1] = describe(packs[order[i]]) end
	for i = 1, #refusedList do out[#out + 1] = describe(refusedList[i]) end
	return out
end

function Packs.GetCatalog(packId)
	local rec = type(packId) == "string" and packs[packId] or nil
	return rec and rec.finalCatalog or nil
end

function Packs.Problems()
	local out = {}
	local function emit(rec)
		for i = 1, #rec.list do
			local e = rec.list[i]
			out[#out + 1] = { kind = e.kind, pack = e.pack, id = e.id, message = e.message, code = e.code, severity = e.severity }
		end
	end
	for i = 1, #order do emit(packs[order[i]]) end
	for i = 1, #refusedList do emit(refusedList[i]) end
	if refusedTotal > #refusedList then
		out[#out + 1] = {
			kind = "warning",
			message = "packs: " .. (refusedTotal - #refusedList) .. " further refused registrations are not listed (the first "
				.. K.MAX_REFUSED .. " are kept)",
			severity = W,
		}
	end
	return out
end

-- Test hook: the registry loses a pack, so its handle meets G02 (the defensive check of 2.3).
function Packs._Forget(packId)
	if not packs[packId] then return false end
	packs[packId] = nil
	for i = #order, 1, -1 do
		if order[i] == packId then table.remove(order, i) end
	end
	return true
end

----------------------------------------------------------------------------------------------------
-- /llg packs

local function showPacks(rest)
	local entries = Packs.List()
	if #entries == 0 then
		say("packs: none registered")
	else
		say("packs: " .. #entries .. " listed (/llg packs problems lists every problem)")
		for i = 1, #entries do
			local e = entries[i]
			if e.state == "refused" then
				say("  " .. tostring(e.id) .. " [refused] addon " .. tostring(e.addon) .. ": " .. tostring(e.message))
			else
				say("  " .. e.id .. " " .. tostring(e.version) .. " [" .. e.state .. "] addon " .. tostring(e.addon) .. ", " .. e.guides
					.. " guide(s), " .. e.problems .. " problem(s), data schema " .. tostring(e.dataSchema) .. ", build " .. tostring(e.gameBuild))
			end
		end
	end
	local problems = Packs.Problems()
	local all = type(rest) == "string" and rest:lower():match("^%s*(%S*)") == "problems"
	local limit = all and #problems or K.MAX_LISTED
	for i = 1, math.min(limit, #problems) do say("  " .. problems[i].message) end
	if #problems > limit then say("  +" .. (#problems - limit) .. " more: /llg packs problems") end
end

-- ns.RegisterCommand (A2's service) wins when present; Core's Commands.Register is the fallback. Read at call time.
local function registerCommand()
	local register = type(ns.RegisterCommand) == "function" and ns.RegisterCommand
	if not register then
		local commands = ns.Commands
		register = type(commands) == "table" and type(commands.Register) == "function" and commands.Register
	end
	if register then pcall(register, K.COMMAND, showPacks, "registered packs and their problems (add 'problems' for every one)") end
end

----------------------------------------------------------------------------------------------------
-- lifecycle

function Packs:OnInitialize()
	registerCommand()
	flush()
end

function Packs:OnEnable()
	flush(true)
end

if Events then
	Events.Register("ADDON_LOADED", Packs, function(_, _, addonName)
		if type(addonName) == "string" then finalizeAddon(addonName) end
	end)
	Events.Register("PLAYER_LOGIN", Packs, function()
		finalizeOpen("login")
	end)
end
