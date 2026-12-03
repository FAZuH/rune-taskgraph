-- A card's preview and activity line from its newest assistant messages: a port of activity.ts.

local Text = require("./text")

export type Category = "read" | "search" | "web" | "run" | "edit" | "agent" | "other"
export type ActivityWords = {
	active: { [string]: string },
	done: { [string]: string },
	thinking: string,
}

local Activity = {}

Activity.CATEGORIES = { "read", "search", "web", "run", "edit", "agent", "other" }

local function label(name: string): string
	local last = name
	for part in string.gmatch((string.gsub(name, "__", ".")), "[^%.]+") do
		last = part
	end
	return string.lower(last ~= "" and last or name)
end

local function startsWithAny(s: string, words: { string }): boolean
	for _, word in words do
		if string.sub(s, 1, #word) == word then
			return true
		end
	end
	return false
end

local function containsAny(s: string, words: { string }): boolean
	for _, word in words do
		if string.find(s, word, 1, true) then
			return true
		end
	end
	return false
end

function Activity.categoryOf(name: string): Category
	local tool = label(name)
	if startsWithAny(tool, { "bash", "shell", "command", "exec", "execute", "run", "terminal", "powershell" }) then
		return "run"
	elseif containsAny(tool, { "edit", "write", "patch", "apply", "todowrite" }) then
		return "edit"
	elseif containsAny(tool, { "websearch", "webfetch", "fetch", "browse", "url", "browser" }) then
		return "web"
	elseif containsAny(tool, { "subagent", "task", "agent" }) then
		return "agent"
	elseif containsAny(tool, { "grep", "glob", "search", "find", "list", "ls" }) then
		return "search"
	elseif containsAny(tool, { "read", "view", "cat", "open", "skill" }) then
		return "read"
	end
	return "other"
end

local HINT_KEYS = { "description", "command", "filePath", "path", "pattern", "query", "url", "file" }

--- The one input detail that says what a call is about: the command, the file it reads, the query.
function Activity.hintOf(input: any): string
	if type(input) ~= "table" then
		return ""
	end
	for _, key in HINT_KEYS do
		local value = input[key]
		if type(value) == "string" and Text.trim(value) ~= "" then
			local text = value
			if key == "filePath" or key == "path" or key == "file" then
				local tail = string.match(value, "([^\\/]+)[\\/]*$")
				text = tail or value
			end
			return Text.clip(Text.squash(text), 60)
		end
	end
	return ""
end

--- Markdown read as plain text: no table pipes or rules, list markers, emphasis, headings or code fences.
function Activity.collapse(text: string, limit: number?): string
	local s = Text.stripTag(text, "background-result")
	s = Text.stripFences(s)
	local lines = {}
	for line in string.gmatch(s .. "\n", "([^\n]*)\n") do
		-- Table rules: |---|:---:|
		if string.find(line, "%-%-%-") and string.match(line, "^[%s|:%-]+$") then
			line = " "
		end
		line = string.gsub(line, "|", " ")
		line = string.gsub(line, "^%s*[%-%*%+]%s+", "")
		line = string.gsub(line, "^%s*%d+[%.%)]%s+", "")
		table.insert(lines, line)
	end
	s = table.concat(lines, "\n")
	s = string.gsub(s, "%[([^%]]+)%]%([^%)]*%)", "%1")
	s = string.gsub(s, "[#%*_`>~]+", " ")
	return Text.clip(Text.squash(s), limit or 400)
end

--- Messages are newest first, as `/api/session/<id>/message?type=assistant&order=desc` lists them.
function Activity.detailFrom(messages: { any }, running: boolean, words: ActivityWords): { preview: string, activity: string }
	local assistants = {}
	for _, message in messages do
		if type(message) == "table" and message.type == "assistant" and type(message.content) == "table" then
			table.insert(assistants, message)
		end
	end

	local preview = ""
	for _, message in assistants do
		local content = message.content
		for i = #content, 1, -1 do
			local part = content[i]
			if part.type == "text" and type(part.text) == "string" and Text.trim(part.text) ~= "" then
				preview = Activity.collapse(part.text)
				break
			end
		end
		if preview ~= "" then
			break
		end
	end

	if running then
		local newest = assistants[1]
		if newest then
			local content = newest.content
			local tool
			for i = #content, 1, -1 do
				if content[i].type == "tool" then
					tool = content[i]
					break
				end
			end
			local state = tool and tool.state
			if state and (state.status == "running" or state.status == "streaming") then
				local hint = if state.status == "running" then Activity.hintOf(state.input) else ""
				local verb = words.active[Activity.categoryOf(tostring(tool.name or ""))]
				return { preview = preview, activity = if hint ~= "" then `{verb} · {hint}` else verb }
			end
			local last = content[#content]
			if last and last.type == "reasoning" then
				return { preview = preview, activity = words.thinking }
			end
		end
		return { preview = preview, activity = "" }
	end

	-- Settled: the three kinds of work it did most, most frequent first.
	local counts: { [string]: number } = {}
	local order: { string } = {}
	for _, message in assistants do
		for _, part in message.content do
			if part.type == "tool" then
				local category = Activity.categoryOf(tostring(part.name or ""))
				if not counts[category] then
					table.insert(order, category)
					counts[category] = 0
				end
				counts[category] += 1
			end
		end
	end
	local firstSeen = {}
	for i, category in order do
		firstSeen[category] = i
	end
	table.sort(order, function(a, b)
		if counts[a] ~= counts[b] then
			return counts[a] > counts[b]
		end
		return firstSeen[a] < firstSeen[b]
	end)
	local top = {}
	for i = 1, math.min(3, #order) do
		table.insert(top, words.done[order[i]])
	end
	local activity = table.concat(top, ", ")
	if activity ~= "" then
		activity = string.upper(string.sub(activity, 1, 1)) .. string.sub(activity, 2)
	end
	return { preview = preview, activity = activity }
end

return Activity
