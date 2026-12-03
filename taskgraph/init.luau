-- Task graph for OpenCode Rune: the routed session's subagent hierarchy, live, as a tree or a card graph.
-- Port of the OpenCode Desktop GUI plugin `opencode-taskgraph` (gui.tsx / graph-view.tsx).

local plugin = require("@opencode/plugin")
local ui = require("@opencode/ui")
local Model = require("@self/model")
local FamilyModule = require("@self/family")
local ViewModule = require("@self/view")

local PANEL_ID = "tasks"
--- A subagent's session lands a moment before its title; wait before deciding, as the original does.
local AUTO_OPEN_DEBOUNCE = 0.5

local DEFAULT_PREFS = table.freeze({ mode = "graph", fold = false, autofit = true, autoOpen = true, narrowNoAutoOpen = true })

return plugin.defineWindow(function(ctx)
	local i18n = ctx:GetService("I18n")
	local layout = ctx:GetService("Layout")
	local sessions = ctx:GetService("Sessions")
	local commands = ctx:GetService("Commands")
	local popover = ctx:GetService("Popover")
	local dialog = ctx:GetService("Dialog")
	local theme = ctx:GetService("Theme")
	local store = ctx:GetService("Store")

	local function T(key: string, args: { [string]: any }?): string
		return i18n:T(key, args)
	end

	local prefs = store:Value("view", DEFAULT_PREFS)
	local function pref(key: string): any
		local value = prefs:Get()
		if type(value) == "table" and value[key] ~= nil then
			return value[key]
		end
		return (DEFAULT_PREFS :: any)[key]
	end
	local function setPref(key: string, value: any)
		local current = prefs:Get()
		local nextValue = table.clone(if type(current) == "table" then current else DEFAULT_PREFS)
		nextValue[key] = value
		prefs:Set(nextValue)
	end

	local uiChanged = ctx:CreateSignal()
	local disposed = false
	ctx.Disposing:Connect(function()
		disposed = true
	end)

	-- Auto-open: only for a NEW direct subagent of the conversation on screen; a Tasks tab already showing stays, a tab
	-- the reader is on is not taken over (Tasks is added behind it), and narrow windows are left alone.
	local revealQueued = false
	local function reveal(sessionId: string)
		local routed = sessions:Routed()
		if disposed or not routed or routed.id ~= sessionId then
			return
		end
		if layout:Narrow() and pref("narrowNoAutoOpen") ~= false then
			return
		end
		local state = layout:PanelState(PANEL_ID)
		if state == "visible" then
			return
		end
		if layout:RegionOpen() then
			if state == "closed" then
				layout:OpenPanel(PANEL_ID, { background = true })
			end
			return
		end
		layout:OpenPanel(PANEL_ID)
	end
	local function onSubagent(parentId: string, data: any)
		if disposed or pref("autoOpen") == false or revealQueued then
			return
		end
		local routed = sessions:Routed()
		if not routed or routed.id ~= parentId then
			return
		end
		-- Side chats are forks, not children; a real child is a subagent.
		local title = if type(data.title) == "string" then data.title else ""
		if string.sub(title, 1, 9) == "Side chat" or string.sub(title, 1, 12) == "Chat lateral" then
			return
		end
		revealQueued = true
		task.delay(AUTO_OPEN_DEBOUNCE, function()
			revealQueued = false
			reveal(parentId)
		end)
	end

	local family = FamilyModule.new(ctx, { panelId = PANEL_ID, t = T, onSubagent = onSubagent })

	-- A running clock for the open detail popover (1 Hz, only while it is open).
	local clock = ctx:CreateSignal()
	local clockRunning = false
	local function startClock()
		if clockRunning or disposed then
			return
		end
		clockRunning = true
		task.spawn(function()
			while not disposed and popover:IsOpen("detail") do
				task.wait(1)
				if not disposed and popover:IsOpen("detail") then
					clock:Fire()
				end
			end
			clockRunning = false
		end)
	end

	local function openPrompt(id: string)
		popover:Close()
		dialog:Open("prompt", { id = id })
	end

	-- Layout:OpenSession is fork-only: the official Rune 1.15 reports contract 1.15 but has no
	-- such function, so detect the method itself rather than trusting the contract number.
	local canOpenSession = false
	do
		local ok, fn = pcall(function()
			return (layout :: any).OpenSession
		end)
		canOpenSession = ok and type(fn) == "function"
	end
	local function openSession(id: string): boolean
		return pcall(function()
			(layout :: any):OpenSession(id)
		end)
	end
	-- The host-drawn popover card (PopoverSpec.surface) is fork-only too: official Rune 1.15
	-- rejects the unknown key, so there the plugin draws its own frame.
	local chrome = canOpenSession

	-- A child or side chat is not a session tab, so Layout:OpenSession (fork-only) was the only way to reach its
	-- transcript. Cross-plugin panels arrived with 1.15: open the side chat plugin's transcript panel for the node
	-- instead. It shows any session from the same messages API, the fallback the original plugin used.
	local cmajor, cminor = string.match(ctx.contract, "^(%d+)%.(%d+)")
	local contractMajor, contractMinor = tonumber(cmajor) or 0, tonumber(cminor) or 0
	local canOpenOtherPanels = contractMajor > 1 or (contractMajor == 1 and contractMinor >= 15)
	--- Whether the side chat plugin is loaded, probed through its published command (no side effect).
	local function sideChatAvailable(): boolean
		if not canOpenOtherPanels then
			return false
		end
		local ok, keybind = pcall(commands.Keybind, commands, "sidechat.new")
		return ok and type(keybind) == "string" and keybind ~= ""
	end
	local function openSide(id: string): boolean
		local routed = sessions:Routed()
		local sessionId: string? = if routed then routed.id else family.sessionId
		if type(sessionId) ~= "string" or sessionId == "" then
			return false
		end
		return pcall(function()
			layout:OpenPanel("sidechat:chat", { sessionId = sessionId, instance = id })
		end)
	end

	--- Whether `openMain` can actually reach `id` on this host: the routed session, the fork's
	--- Layout:OpenSession, or (official 1.15) one of the first nine open tabs.
	local function reachable(id: string): boolean
		local routed = sessions:Routed()
		if routed ~= nil and routed.id == id then
			return true
		end
		if canOpenSession then
			return true
		end
		for index, session in sessions:Open() do
			if session.id == id then
				return index <= 9
			end
		end
		return false
	end

	--- A press on a card or a row shows its detail popover, as the original does. The popover's "Open transcript"
	--- button opens the session (`openTranscript`); the card itself never does.
	local function openDetail(id: string, anchorKey: string)
		local node = Model.find(family:getTree(), id)
		local side = node ~= nil and node.role ~= "main" and sideChatAvailable()
		popover:Open({
			id = "detail",
			anchorKey = anchorKey,
			side = "bottom",
			align = "start",
			gap = 6,
			data = { id = id, unreachable = not (side or reachable(id)) },
		})
		startClock()
	end

	--- Opens the transcript: a non-main node opens the side chat plugin's transcript panel, which can show any session.
	--- Otherwise the session's own tab (fork's Layout:OpenSession), or its tab among the first nine open ones.
	local function openTranscript(id: string, role: string)
		popover:Close()
		if role ~= "main" and sideChatAvailable() and openSide(id) then
			return
		end
		openMain(id)
	end

	local function openMain(id: string)
		popover:Close()
		local routed = sessions:Routed()
		if routed and routed.id == id then
			return
		end
		if canOpenSession and openSession(id) then
			return
		end
		for index, session in sessions:Open() do
			if session.id == id then
				if index <= 9 then
					commands:Run("tab." .. index)
				end
				break
			end
		end
	end

	local view = ViewModule.new({
		ctx = ctx,
		family = family,
		t = T,
		prefs = prefs,
		uiChanged = uiChanged,
		openDetail = openDetail,
		openTranscript = openTranscript,
		openPrompt = openPrompt,
		panelId = PANEL_ID,
		chrome = chrome,
	})

	-- Theme and language changes redraw the memoized panel (the edge SVG bakes theme colours in).
	theme.Changed:Connect(function()
		uiChanged:Fire()
	end)
	i18n.Changed:Connect(function()
		family.treeVersion = -1
		uiChanged:Fire()
	end)

	local function openTasks()
		layout:OpenPanel(PANEL_ID)
	end

	ctx:AddPanel({
		id = PANEL_ID,
		-- Right after the app's own entries (Review 10, Terminal 20, Open file 30).
		order = 35,
		title = T("panel.title"),
		description = T("panel.description"),
		icon = "task",
		-- The New tab card is the menu item below: title and the open command's shortcut, as the app's own cards.
		launcher = false,
		wide = true,
		width = 620,
		fallback = true,
		mobile = { title = T("panel.title"), order = 45, kind = "drawer", icon = "task" },
		tabTitle = function()
			return T("panel.title")
		end,
		render = function(v, props)
			return view.panel(v, props)
		end,
	})

	local detailSpec: any = {
		id = "detail",
		width = 300,
		render = function(v, props)
			clock:Version()
			return view.detail(v, props)
		end,
	}
	if chrome then
		detailSpec.surface = true
	end
	ctx:AddPopover(detailSpec)

	ctx:AddDialog({
		id = "prompt",
		size = "large",
		render = function(v, props)
			return view.prompt(v, props)
		end,
	})

	ctx:AddCommand({
		id = "open",
		title = T("command.open"),
		description = T("command.description"),
		keywords = "tasks subagents graph tree workflow tareas subagentes grafo arbol",
		bind = "mod+alt+shift+t",
		group = T("group.view"),
		section = "session",
		requiresSession = true,
		run = openTasks,
	})

	ctx:AddCommand({
		id = "settings",
		title = T("command.settings"),
		group = T("group.view"),
		section = "general",
		run = function()
			layout:OpenSettings("taskgraph")
		end,
	})

	-- The New tab card: the title and the open command's shortcut, as Review and Terminal draw theirs.
	ctx:AddMenuItem({
		menu = "session.panel",
		id = "open",
		order = 35,
		title = T("panel.title"),
		icon = "task",
		keybind = `{ctx.id}.open`,
		opened = function(sessionId: string)
			return layout:PanelState(PANEL_ID, sessionId) ~= "closed"
		end,
		run = openTasks,
	})

	-- No titlebar/sidebar-footer button, by the user's choice: the panel opens from the + menu and the palette.

	local SEGMENTS = {
		{ id = "graph", icon = "branch" },
		{ id = "tree", icon = "bullet-list" },
	}
	local function renderSettings(v)
		return v:Memo("settings", `{prefs:Version()}:{i18n:Locale().id}`, function()
			local items = {}
			for i, item in SEGMENTS do
				items[i] = { id = item.id, icon = item.icon, label = T("mode." .. item.id) }
			end
			local function toggle(key: string, default: boolean)
				return ui.switch({
					checked = if default then pref(key) ~= false else pref(key) == true,
					label = T("settings." .. key),
					onChange = v:Handler(function(event)
						setPref(key, event.checked == true)
					end),
				})
			end
			return ui.col({ w = "full", gap = 16 }, {
				ui.settingsList({ title = T("settings.section") }, {
					ui.settingsRow(
						{ id = "view", title = T("settings.view"), description = T("settings.view.description") },
						ui.segmented({
							items = items,
							value = if pref("mode") == "tree" then "tree" else "graph",
							label = T("settings.view"),
							onChange = v:Handler(function(event)
								if event.value == "graph" or event.value == "tree" then
									setPref("mode", event.value)
								end
							end),
						})
					),
					ui.settingsRow({ id = "fold", title = T("settings.fold"), description = T("settings.fold.description") }, toggle("fold", false)),
					ui.settingsRow({ id = "autofit", title = T("settings.autofit"), description = T("settings.autofit.description") }, toggle("autofit", true)),
				}),
				ui.settingsList({ title = T("settings.section.open") }, {
					ui.settingsRow({ id = "autoOpen", title = T("settings.autoOpen"), description = T("settings.autoOpen.description") }, toggle("autoOpen", true)),
					ui.settingsRow(
						{ id = "narrowNoAutoOpen", title = T("settings.narrowNoAutoOpen"), description = T("settings.narrowNoAutoOpen.description") },
						toggle("narrowNoAutoOpen", true)
					),
				}),
			})
		end)
	end

	ctx:AddSettingsPage({
		id = "taskgraph",
		title = T("settings.title"),
		description = T("settings.description"),
		icon = "task",
		entries = {
			{ id = "view", title = T("settings.view") },
			{ id = "fold", title = T("settings.fold") },
			{ id = "autofit", title = T("settings.autofit") },
			{ id = "autoOpen", title = T("settings.autoOpen") },
			{ id = "narrowNoAutoOpen", title = T("settings.narrowNoAutoOpen") },
		},
		render = function(v)
			return renderSettings(v)
		end,
	})

end)
