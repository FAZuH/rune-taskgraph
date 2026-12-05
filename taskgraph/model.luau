-- Task tree, statuses and stats: a port of model.ts.
-- Session infos are the server's JSON (`/api/session`): { id, parentID?, title?, agent?, outcome?, tokens?, time, metadata? }.

local Text = require("./text")

export type TaskStatus = "running" | "succeeded" | "failed" | "interrupted" | "idle"
export type TaskRole = "main" | "subagent" | "side"

export type NodeDetail = {
	preview: string,
	activity: string,
}

export type Tokens = { input: number, output: number, reasoning: number, cache: { read: number, write: number } }

export type TaskNode = {
	id: string,
	role: TaskRole,
	preview: string,
	activity: string,
	tokens: Tokens?,
	startedAt: number,
	endedAt: number?,
	parentID: string?,
	title: string,
	summary: string,
	prompt: string,
	agent: string,
	model: string,
	status: TaskStatus,
	createdAt: number,
	children: { TaskNode },
}

export type TaskStats = {
	sessions: number,
	completed: number,
	running: number,
	failed: number,
	interrupted: number,
}

local Model = {}

function Model.cleanPrompt(value: string?, limit: number?): string
	if type(value) ~= "string" or value == "" then
		return ""
	end
	local text = Text.stripTag(value, "background-result")
	text = Text.stripTag(text, "system-reminder")
	return Text.clip(Text.squash(text), limit or 220)
end

function Model.statusFor(info: any, running: boolean): TaskStatus
	if running then
		return "running"
	end
	local outcome = info.outcome
	if outcome == "succeeded" or outcome == "failed" or outcome == "interrupted" then
		return outcome
	end
	return "idle"
end

--- The server's own view of "busy": a busy mark newer than the last idle one.
function Model.busyFromTimes(info: any): boolean
	local time = info.time
	if type(time) ~= "table" or type(time.busy) ~= "number" then
		return false
	end
	return type(time.idle) ~= "number" or time.busy > time.idle
end

local GENERIC = { "child session", "new session", "untitled" }

local function genericTitle(title: string?): boolean
	if type(title) ~= "string" or Text.trim(title) == "" then
		return true
	end
	local t = string.lower(Text.trim(title))
	for _, prefix in GENERIC do
		if t == prefix or string.find(t, "^" .. prefix .. "%s+%-%s+") then
			return true
		end
	end
	return false
end

local function shortTitle(value: string, limit: number?): string
	local max = limit or 76
	local text = Model.cleanPrompt(value, max + 1)
	if Text.len(text) > max then
		return Text.trimEnd(Text.head(text, max)) .. "…"
	end
	return text
end

--- A side chat from the Side chat plugin: a private fork naming its parent in `metadata.sidechat.parent`.
function Model.sideChatOf(info: any): { parent: string, asked: string }?
	local meta = info.metadata
	local raw = type(meta) == "table" and meta.sidechat or nil
	if type(raw) ~= "table" or type(raw.parent) ~= "string" then
		return nil
	end
	return { parent = raw.parent, asked = if type(raw.asked) == "string" then raw.asked else "" }
end

local function created(info: any): number
	return if type(info.time) == "table" and type(info.time.created) == "number" then info.time.created else 0
end

export type TreeInput = {
	root: any,
	sessions: { any },
	summaries: { [string]: string },
	running: { [string]: boolean },
	agents: { [string]: string }?,
	models: { [string]: string }?,
	sideChats: { [string]: boolean }?,
	details: { [string]: NodeDetail }?,
	words: { main: string, subagent: string, side: string, untitled: string, noPrompt: string, mainSession: string }?,
}

function Model.buildTaskTree(input: TreeInput): TaskNode
	local root = input.root
	local words = input.words
		or {
			main = "Main agent",
			subagent = "Subagent",
			side = "Side chat",
			untitled = "Subagent {{n}}",
			noPrompt = "No prompt preview available",
			mainSession = "Main session",
		}
	local agents = input.agents or {}
	local models = input.models or {}
	local sideChats = input.sideChats or {}
	local details = input.details or {}

	local known: { [string]: boolean } = { [root.id] = true }
	for _, session in input.sessions do
		known[session.id] = true
	end
	local byParent: { [string]: { any } } = {}
	for _, session in input.sessions do
		local parent = session.parentID
		if session.id ~= root.id and type(parent) == "string" and known[parent] then
			local siblings = byParent[parent]
			if not siblings then
				siblings = {}
				byParent[parent] = siblings
			end
			table.insert(siblings, session)
		end
	end
	for _, siblings in byParent do
		table.sort(siblings, function(a, b)
			local ca, cb = created(a), created(b)
			if ca ~= cb then
				return ca < cb
			end
			return a.id < b.id
		end)
	end

	local visited: { [string]: boolean } = {}
	local function make(info: any, isRoot: boolean, index: number, parentID: string?): TaskNode?
		if visited[info.id] then
			return nil
		end
		visited[info.id] = true

		local prompt = Model.cleanPrompt(input.summaries[info.id], 20000)
		local title: string
		if isRoot then
			title = if type(info.title) == "string" and info.title ~= ""
				then info.title
				else (Model.cleanPrompt(prompt, 76) ~= "" and Model.cleanPrompt(prompt, 76) or words.mainSession)
		elseif genericTitle(info.title) then
			local fromPrompt = Model.cleanPrompt(prompt, 76)
			title = if fromPrompt ~= "" then fromPrompt else (string.gsub(words.untitled, "{{n}}", tostring(index)))
		else
			title = info.title
		end

		local children: { TaskNode } = {}
		for i, child in byParent[info.id] or {} do
			local node = make(child, false, i, info.id)
			if node then
				table.insert(children, node)
			end
		end

		local live = input.running[info.id] == true
		local detail = details[info.id]
		local side = sideChats[info.id] == true
		local time = if type(info.time) == "table" then info.time else {}
		local agent = if isRoot then words.main elseif side then words.side else (agents[info.agent or ""] or info.agent or words.subagent)
		return {
			id = info.id,
			role = if isRoot then "main" elseif side then "side" else "subagent",
			preview = if detail then detail.preview else "",
			activity = if detail then detail.activity else "",
			tokens = if type(info.tokens) == "table" then info.tokens else nil,
			startedAt = created(info),
			endedAt = if live then nil else (time.idle or time.updated),
			parentID = parentID,
			title = shortTitle(title),
			summary = if prompt ~= "" then Model.cleanPrompt(prompt) elseif isRoot then words.mainSession else words.noPrompt,
			prompt = prompt,
			agent = agent,
			model = models[info.id] or "",
			status = Model.statusFor(info, live),
			createdAt = created(info),
			children = children,
		}
	end

	return make(root, true, 1, nil) :: TaskNode
end

local function addStats(a: TaskStats, b: TaskStats): TaskStats
	return {
		sessions = a.sessions + b.sessions,
		completed = a.completed + b.completed,
		running = a.running + b.running,
		failed = a.failed + b.failed,
		interrupted = a.interrupted + b.interrupted,
	}
end

function Model.collectStats(node: TaskNode, includeRoot: boolean?): TaskStats
	local self = includeRoot ~= false
	local own: TaskStats = {
		sessions = if self then 1 else 0,
		completed = if self and node.status == "succeeded" then 1 else 0,
		running = if self and node.status == "running" then 1 else 0,
		failed = if self and node.status == "failed" then 1 else 0,
		interrupted = if self and node.status == "interrupted" then 1 else 0,
	}
	for _, child in node.children do
		own = addStats(own, Model.collectStats(child))
	end
	return own
end

--- A node by id anywhere in the tree.
function Model.find(node: TaskNode?, id: string): TaskNode?
	if not node then
		return nil
	end
	if node.id == id then
		return node
	end
	for _, child in node.children do
		local hit = Model.find(child, id)
		if hit then
			return hit
		end
	end
	return nil
end

return Model
