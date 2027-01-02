-- Loremaster Leveling Guides: the slash command and its subcommand registry.
-- Other modules add subcommands with Commands.Register (ns.RegisterCommand)
-- instead of owning a slash command of their own. The slash word is
-- Constants.SLASH ("/llg").
--
--   /llg           version and pack contract
--   /llg help      this runtime's subcommands
--   /llg diag      Diagnostics.Lines()
--   /llg get, /llg set    settings (Core/Settings.lua)
--   Commands.Register(name, handler, help)   handler(rest) ; name is one lowercase word
--   Commands.Run(message)                    what the slash handler calls

local _, ns = ...
local Constants = ns.Constants
local SLASH = Constants.SLASH

local Commands = ns.NewModule("Commands")
ns.Commands = Commands

local subcommands, names = {}, {}

function Commands.Register(name, handler, help)
	if type(name) ~= "string" or not name:match("^%l[%l%d%-]*$") then error("subcommand must be one lowercase word", 2) end
	if type(handler) ~= "function" then error("subcommand handler must be a function", 2) end
	if not subcommands[name] then names[#names + 1] = name end
	subcommands[name] = { handler = handler, help = help or "" }
end

local function showHelp()
	ns.Print(SLASH .. ": version and pack contract")
	local sorted = {}
	for i = 1, #names do sorted[i] = names[i] end
	table.sort(sorted)
	for _, name in ipairs(sorted) do
		local help = subcommands[name].help
		ns.Print(SLASH .. " " .. name .. (help ~= "" and (": " .. help) or ""))
	end
end

local function showVersion()
	ns.Print(ns.VERSION .. ", pack API " .. ns.PACK_API .. " (a pack loads only when its packApi equals this). " .. SLASH .. " help lists commands.")
end

function Commands.Run(message)
	local word, rest = tostring(message or ""):match("^%s*(%S*)%s*(.-)%s*$")
	word = word:lower()
	if word == "" then return showVersion() end
	local entry = subcommands[word]
	if not entry then
		ns.Print("unknown command '" .. word .. "'")
		return showHelp()
	end
	ns.Events.SafeCall(entry.handler, rest)
end

Commands.Register("help", showHelp, "list commands")
Commands.Register("diag", function()
	for _, line in ipairs(ns.Diagnostics.Lines()) do ns.Print(line) end
end, "client build, locale, faction and API probes")

_G["SLASH_" .. Constants.SLASH_KEY .. "1"] = SLASH
-- Never assign SlashCmdList itself: that taints it, and Blizzard blocks /target macros that read it.
SlashCmdList[Constants.SLASH_KEY] = function(message) Commands.Run(message) end
