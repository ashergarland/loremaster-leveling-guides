-- Loremaster Leveling Guides: startup sequence.
-- Files load first (every module registers itself), then the client fires
-- ADDON_LOADED for this addon with SavedVariables restored, then PLAYER_LOGIN.
--
--   ADDON_LOADED (this addon)  SavedVars.Init, Settings.Apply (migrations, then defaults),
--                              module:OnInitialize(ns) in load order, the ns.OnInit
--                              callbacks in registration order, then ns.MSG.INITIALIZED
--   PLAYER_LOGIN               module:OnEnable(ns) in load order, the ns.OnLogin
--                              callbacks in registration order, then ns.MSG.ENABLED
--   Bootstrap.phase            "loading" -> "initialized" -> "enabled"
--   Bootstrap.OnInit(fn), Bootstrap.OnLogin(fn)
--       a callback runs after the modules' own hook of its phase; registered
--       when that phase has already begun, it runs at once. ns.OnInit and
--       ns.OnLogin are these.
--   Bootstrap.IsLoggedIn() -> boolean   the enabled phase has begun
--
-- Each hook and callback runs isolated (Events.SafeCall). Modules register while
-- files load; one that registers later is not called.

local _, ns = ...
local Events, Api = ns.Events, ns.Api
local MSG = ns.MSG

local Bootstrap = ns.NewModule("Bootstrap")
ns.Bootstrap = Bootstrap
Bootstrap.phase = "loading"

local initQueue, loginQueue = {}, {}

local function runHook(hook)
	for _, name in ipairs(ns.ModuleNames()) do
		local module = ns.GetModule(name)
		local fn = module[hook]
		if type(fn) == "function" then Events.SafeCall(fn, module, ns) end
	end
end

local function drain(queue)
	for i = 1, #queue do Events.SafeCall(queue[i]) end
end

function Bootstrap.Initialize()
	if Bootstrap.phase ~= "loading" then return end
	Events.SafeCall(ns.SavedVars.Init)
	Events.SafeCall(ns.Settings.Apply)
	Bootstrap.phase = "initialized"
	runHook("OnInitialize")
	local queue = initQueue
	initQueue = {}
	drain(queue)
	Events.Send(MSG.INITIALIZED)
	local loggedIn = Api.Resolve("IsLoggedIn")
	if loggedIn and loggedIn() then Bootstrap.Enable() end
end

function Bootstrap.Enable()
	if Bootstrap.phase == "loading" then Bootstrap.Initialize() end
	if Bootstrap.phase ~= "initialized" then return end
	Bootstrap.phase = "enabled"
	runHook("OnEnable")
	local queue = loginQueue
	loginQueue = {}
	drain(queue)
	Events.Send(MSG.ENABLED)
end

function Bootstrap.OnInit(fn)
	if type(fn) ~= "function" then return false end
	if Bootstrap.phase ~= "loading" then
		Events.SafeCall(fn)
	else
		initQueue[#initQueue + 1] = fn
	end
	return true
end

function Bootstrap.OnLogin(fn)
	if type(fn) ~= "function" then return false end
	if Bootstrap.phase == "enabled" then
		Events.SafeCall(fn)
	else
		loginQueue[#loginQueue + 1] = fn
	end
	return true
end

function Bootstrap.IsLoggedIn()
	return Bootstrap.phase == "enabled"
end

Events.Register("ADDON_LOADED", Bootstrap, function(_, _, addonName)
	if addonName == ns.NAME then Bootstrap.Initialize() end
end)

Events.Register("PLAYER_LOGIN", Bootstrap, function()
	Bootstrap.Enable()
end)
