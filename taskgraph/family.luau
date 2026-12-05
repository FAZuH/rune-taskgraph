-- The routed session's family as the panel shows it: loading, live states, prompts and activity, kept up to date from
-- server events and a visible-only poll. Every server call runs in a task; renders only read the fields here.

local Model = require("./model")
local Activity = require("./activity")
local Hierarchy = require("./hierarchy")

local POLL_SECONDS = 3
local SYNC_DEBOUNCE = 0.4
local LIST_CONCURRENCY = 4
local READ_CONCURRENCY = 6
local CACHE_LIMIT = 1000

export type Family = {
	changed: any,
	sessionId: string?,
	root: any?,
	infos: { [string]: any },
	sideChats: { [string]: boolean },
	running: { [string]: boolean },
	prompts: { [string]: string },
	details: { [string]: { detail: Model.NodeDetail, settled: boolean } },
	loading: boolean,
	failed: boolean,
	tree: Model.TaskNode?,
	treeVersion: number,
	stats: Model.TaskStats?,
	ensure: (self: Family, sessionId: string) -> (),
	refresh: (self: Family) -> (),
	ensurePolling: (self: Family) -> (),
	getTree: (self: Family) -> Model.TaskNode?,
}

local FamilyModule = {}

function FamilyModule.new(ctx: any, options: { panelId: string, t: (key: string, args: any?) -> string, onSubagent: ((parentId: string, data: any) -> ())? })
	local server = ctx:GetService("Server")
	local sessions = ctx:GetService("Sessions")
	local layout = ctx:GetService("Layout")
	local models = ctx:GetService("Models")
	local T = options.t

	local self = {
		changed = ctx:CreateSignal(),
		sessionId = nil :: string?,
		root = nil :: any?,
		infos = {} :: { [string]: any },
		sideChats = {} :: { [string]: boolean },
		running = {} :: { [string]: boolean },
		-- Prompts and details survive a family switch (bounded), as the original's module caches do.
		prompts = {} :: { [string]: string },
		details = {} :: { [string]: { detail: Model.NodeDetail, settled: boolean } },
		loading = false,
		failed = false,
		tree = nil :: Model.TaskNode?,
		treeVersion = -1,
		stats = nil :: Model.TaskStats?,
	}

	local generation = 0
	local disposed = false
	local scheduledFor: string? = nil
	local polling = false
	local pollQueued = false
	local promptCount, detailCount = 0, 0

	local function fire()
		self.changed:Fire()
	end

	local function fetch(path: string): (any?, string?)
		local ok, response = pcall(server.RequestAsync, server, "GET", path)
		if not ok then
			return nil, tostring(response)
		end
		if response.ok then
			return response.json, nil
		end
		return nil, response.error or tostring(response.status)
	end

	local function encode(text: string): string
		return server:EncodeUri(text)
	end

	local function remember(map: { [string]: any }, key: string, value: any, counter: "prompt" | "detail")
		if map[key] == nil then
			if counter == "prompt" then
				promptCount += 1
				if promptCount > CACHE_LIMIT then
					table.clear(map)
					promptCount = 1
				end
			else
				detailCount += 1
				if detailCount > CACHE_LIMIT then
					table.clear(map)
					detailCount = 1
				end
			end
		end
		map[key] = value
	end

	local function memberIds(): { string }
		local ids = {}
		for id in self.infos do
			table.insert(ids, id)
		end
		table.sort(ids)
		return ids
	end

	local function words()
		local active, done = {}, {}
		for _, category in Activity.CATEGORIES do
			active[category] = T("activity.active." .. category)
			done[category] = T("activity.done." .. category)
		end
		return { active = active, done = done, thinking = T("activity.thinking") }
	end

	--- Live state: the server's active list, plus `busy` of the sessions this window holds.
	local function refreshActive(cancelled: () -> boolean)
		local json = fetch("/api/session/active")
		if cancelled() or type(json) ~= "table" then
			return
		end
		local data = if type(json.data) == "table" then json.data else json
		local running = {}
		for id, value in data do
			if type(id) == "string" and self.infos[id] then
				running[id] = type(value) ~= "table" or value.type == nil or value.type == "running" or value.type == "busy"
			end
		end
		for id in self.infos do
			local held = sessions:Get(id)
			if held and held.busy then
				running[id] = true
			end
		end
		self.running = running
	end

	local function readPrompts(cancelled: () -> boolean)
		local missing = {}
		for _, id in memberIds() do
			if self.prompts[id] == nil and not self.sideChats[id] then
				table.insert(missing, id)
			end
		end
		if #missing == 0 then
			return
		end
		local values = Hierarchy.mapLimit(missing, READ_CONCURRENCY, function(id: string)
			local json = fetch(`/api/session/{encode(id)}/message?type=user&order=asc&limit=1`)
			local list = type(json) == "table" and (json.data or json) or nil
			if type(list) == "table" then
				for _, message in list do
					if type(message) == "table" and message.type == "user" then
						return Model.cleanPrompt(message.text, 20000)
					end
				end
			end
			return ""
		end, cancelled)
		if cancelled() then
			return
		end
		for i, id in missing do
			remember(self.prompts, id, values[i] or "", "prompt")
		end
		fire()
	end

	--- Re-reads running sessions, ones never read, and ones read while they still ran (once, after they settle).
	local function readDetails(cancelled: () -> boolean)
		local due = {}
		for _, id in memberIds() do
			local cached = self.details[id]
			if not cached or self.running[id] or not cached.settled then
				table.insert(due, id)
			end
		end
		if #due == 0 then
			return
		end
		local vocabulary = words()
		local live = table.clone(self.running)
		local values = Hierarchy.mapLimit(due, READ_CONCURRENCY, function(id: string)
			local json = fetch(`/api/session/{encode(id)}/message?type=assistant&order=desc&limit=4`)
			local list = type(json) == "table" and (json.data or json) or nil
			if type(list) ~= "table" then
				return nil
			end
			return Activity.detailFrom(list, live[id] == true, vocabulary)
		end, cancelled)
		if cancelled() then
			return
		end
		for i, id in due do
			local detail = values[i]
			if detail then
				remember(self.details, id, { detail = detail, settled = not live[id] }, "detail")
			end
		end
		fire()
	end

	--- Side chats of the family: private forks that name their parent in metadata, hung under that parent.
	local function readSideChats(cancelled: () -> boolean): { any }
		local out, seen = {}, {}
		for _, archived in { "true", "false" } do
			if cancelled() then
				break
			end
			local json = fetch("/api/session?archived=" .. archived .. "&limit=200&order=desc")
			if cancelled() or type(json) ~= "table" or type(json.data) ~= "table" then
				continue
			end
			for _, info in json.data do
				local side = type(info) == "table" and Model.sideChatOf(info) or nil
				if side and self.infos[side.parent] and type(info.id) == "string"
					and not self.infos[info.id] and not seen[info.id] then
					local copy = table.clone(info)
					copy.parentID = side.parent
					remember(self.prompts, info.id, Model.cleanPrompt(side.asked, 20000), "prompt")
					table.insert(out, copy)
					seen[info.id] = true
				end
			end
		end
		return out
	end

	local function load(sessionId: string, quiet: boolean?)
		generation += 1
		local mine = generation
		local function cancelled(): boolean
			return disposed or generation ~= mine
		end
		self.loading = true
		self.failed = false
		if not quiet then
			fire()
		end

		local root = Hierarchy.resolveRoot(fetch, encode, sessionId)
		if cancelled() then
			return
		end
		if not root then
			self.loading = false
			self.failed = true
			fire()
			return
		end
		local switched = not self.root or self.root.id ~= root.id
		local family = Hierarchy.loadSessionFamily(fetch, encode, root, LIST_CONCURRENCY, cancelled)
		if cancelled() then
			return
		end
		local infos = {}
		for _, info in family do
			infos[info.id] = info
		end
		self.root = root
		self.infos = infos
		if switched then
			self.sideChats = {}
		end
		local sides = readSideChats(cancelled)
		if cancelled() then
			return
		end
		local sideSet = {}
		for _, info in sides do
			infos[info.id] = info
			sideSet[info.id] = true
		end
		self.sideChats = sideSet
		refreshActive(cancelled)
		if cancelled() then
			return
		end
		self.loading = false
		fire()
		readPrompts(cancelled)
		if cancelled() then
			return
		end
		readDetails(cancelled)
	end

	--- Starts loading `sessionId`'s family once, after the current render (renders must not yield).
	function self.ensure(_: any, sessionId: string)
		if sessionId == self.sessionId or sessionId == scheduledFor then
			return
		end
		scheduledFor = sessionId
		task.defer(function()
			scheduledFor = nil
			if disposed or sessionId == self.sessionId then
				return
			end
			self.sessionId = sessionId
			-- Same family (a child of the one on screen): keep it drawn while it reloads.
			load(sessionId, self.infos[sessionId] ~= nil)
		end)
	end

	function self.refresh(_: any)
		self.details = {}
		detailCount = 0
		local id = self.sessionId
		if id then
			task.spawn(load, id)
		end
	end

	-- Debounced syncs from server events: refetch changed sessions, or the whole family when it grew or shrank.
	local dirty: { [string]: boolean } = {}
	local familyDirty = false
	local syncQueued = false
	local function flush()
		syncQueued = false
		if disposed or not self.sessionId then
			return
		end
		if familyDirty then
			familyDirty = false
			table.clear(dirty)
			load(self.sessionId :: string, true)
			return
		end
		local ids = {}
		for id in dirty do
			table.insert(ids, id)
		end
		table.clear(dirty)
		if #ids == 0 then
			return
		end
		local mine = generation
		local function cancelled(): boolean
			return disposed or generation ~= mine
		end
		local values = Hierarchy.mapLimit(ids, LIST_CONCURRENCY, function(id: string)
			local json = fetch(`/api/session/{encode(id)}`)
			return type(json) == "table" and (json.data or json) or nil
		end, cancelled)
		if cancelled() then
			return
		end
		for i, id in ids do
			local info = values[i]
			if type(info) == "table" and info.id == id and self.infos[id] then
				-- A side chat keeps the parent the graph hangs it under.
				info.parentID = self.infos[id].parentID
				self.infos[id] = info
				if self.root and self.root.id == id then
					self.root = info
				end
			end
		end
		refreshActive(cancelled)
		if cancelled() then
			return
		end
		fire()
		readDetails(cancelled)
	end
	local function schedule()
		if not syncQueued then
			syncQueued = true
			task.delay(SYNC_DEBOUNCE, flush)
		end
	end

	local function sessionOf(event: any): string?
		local data = event.data
		if type(data) ~= "table" then
			return nil
		end
		local id = data.sessionID or data.id
		return if type(id) == "string" then id else nil
	end

	local function onStart(event: any)
		local id = sessionOf(event)
		if id and self.infos[id] and not self.running[id] then
			self.running[id] = true
			dirty[id] = true
			fire()
			schedule()
		end
	end
	local function onSettle(event: any)
		local id = sessionOf(event)
		if id and self.infos[id] then
			self.running[id] = nil
			dirty[id] = true
			fire()
			schedule()
		end
	end
	local function onChange(event: any)
		local id = sessionOf(event)
		if id and self.infos[id] then
			dirty[id] = true
			schedule()
		end
	end
	local function onStatus(event: any)
		local id = sessionOf(event)
		local data = event.data
		if not id or not self.infos[id] or type(data) ~= "table" or type(data.status) ~= "table" then
			return
		end
		local live = data.status.type ~= "idle"
		if (self.running[id] == true) ~= live then
			self.running[id] = if live then true else nil
			dirty[id] = true
			fire()
			schedule()
		end
	end
	local function onCreated(event: any)
		local data = event.data
		if type(data) ~= "table" then
			return
		end
		local parent = data.parentID
		if type(parent) == "string" and self.infos[parent] then
			familyDirty = true
			schedule()
		end
		if type(parent) == "string" and options.onSubagent then
			options.onSubagent(parent, data)
		end
	end
	local function onRemoved(event: any)
		local id = sessionOf(event)
		if id and self.infos[id] then
			familyDirty = true
			schedule()
		end
	end

	-- Narrow prefixes keep the text/reasoning delta firehose out of Luau.
	server:OnEvent("session.execution.started"):Connect(onStart)
	server:OnEvent("session.execution.succeeded"):Connect(onSettle)
	server:OnEvent("session.execution.failed"):Connect(onSettle)
	server:OnEvent("session.execution.interrupted"):Connect(onSettle)
	server:OnEvent("session.idle"):Connect(onSettle)
	server:OnEvent("session.status"):Connect(onStatus)
	server:OnEvent("session.created"):Connect(onCreated)
	server:OnEvent("session.deleted"):Connect(onRemoved)
	server:OnEvent("session.archived"):Connect(onRemoved)
	server:OnEvent("session.renamed"):Connect(onChange)
	server:OnEvent("session.metadata.updated"):Connect(function(event)
		local side = type(event.data) == "table" and Model.sideChatOf(event.data) or nil
		if side and self.infos[side.parent] then
			familyDirty = true
			schedule()
		else
			onChange(event)
		end
	end)
	server:OnEvent("session.usage.updated"):Connect(onChange)
	server.Connected:Connect(function(up: boolean)
		if up and self.sessionId then
			familyDirty = true
			schedule()
		end
	end)

	-- Sessions this window holds report `busy` at once, before any event round trip.
	sessions.Changed:Connect(function(session: any)
		if self.infos[session.id] and (self.running[session.id] == true) ~= session.busy then
			self.running[session.id] = if session.busy then true else nil
			dirty[session.id] = true
			fire()
			schedule()
		end
	end)

	--- Polls the activity of running sessions every 3 s while the panel shows; stops as soon as it doesn't.
	function self.ensurePolling(_: any)
		if polling or pollQueued or disposed then
			return
		end
		pollQueued = true
		task.defer(function()
			pollQueued = false
			if polling or disposed then
				return
			end
			polling = true
			local tick = 0
			while not disposed do
				task.wait(POLL_SECONDS)
				local ok, state = pcall(layout.PanelState, layout, options.panelId)
				if disposed or not ok or state ~= "visible" then
					break
				end
				tick += 1
				local mine = generation
				local function cancelled(): boolean
					return disposed or generation ~= mine
				end
				local anyRunning = next(self.running) ~= nil
				if anyRunning or tick % 5 == 0 then
					refreshActive(cancelled)
				end
				if not cancelled() and (anyRunning or next(self.running) ~= nil) then
					readDetails(cancelled)
				end
			end
			polling = false
		end)
	end

	--- The catalog's display name for a session's model, falling back to its id before the catalog settles.
	local function modelName(info: any): string
		local ref = if type(info) == "table" then info.model else nil
		if type(ref) ~= "table" or type(ref.id) ~= "string" or ref.id == "" then
			return ""
		end
		local id, providerID = ref.id, ref.providerID
		local name = ""
		if type(providerID) == "string" then
			local ok, found = pcall(function()
				return models:Get(providerID, id)
			end)
			if ok and type(found) == "table" and type(found.modelName) == "string" and found.modelName ~= "" then
				name = found.modelName
			end
		end
		return if name ~= "" then name else id
	end

	if models and models.Changed then
		models.Changed:Connect(function()
			fire()
		end)
	end

	--- The task tree, rebuilt only when the family data changed. Pure: safe in a render.
	function self.getTree(_: any): Model.TaskNode?
		local version = self.changed:Version()
		if version == self.treeVersion then
			return self.tree
		end
		self.treeVersion = version
		local root = self.root
		if not root then
			self.tree = nil
			self.stats = nil
			return nil
		end
		local list, summaries, details, modelNames = {}, {}, {}, {}
		for id, info in self.infos do
			table.insert(list, info)
			summaries[id] = self.prompts[id]
			modelNames[id] = modelName(info)
			local cached = self.details[id]
			if cached then
				details[id] = cached.detail
			end
		end
		self.tree = Model.buildTaskTree({
			root = self.infos[root.id] or root,
			sessions = list,
			summaries = summaries,
			running = self.running,
			models = modelNames,
			sideChats = self.sideChats,
			details = details,
			words = {
				main = T("kind.main"),
				subagent = T("kind.subagent"),
				side = T("kind.side"),
				untitled = T("untitled"),
				noPrompt = T("prompt.none"),
				mainSession = T("main.session"),
			},
		})
		self.stats = Model.collectStats(self.tree :: Model.TaskNode, false)
		return self.tree
	end

	ctx.Disposing:Connect(function()
		disposed = true
		generation += 1
	end)

	return (self :: any) :: Family
end

return FamilyModule
