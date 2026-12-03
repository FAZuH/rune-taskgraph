-- Recursive family loading with bounded concurrency: a port of hierarchy.ts.
-- Every function here yields (it calls the server), so call them from a task or a handler only.

local Hierarchy = {}

export type Fetch = (path: string) -> (any?, string?)
export type Cancelled = () -> boolean

--- Runs `mapper` over `items` on at most `limit` concurrent tasks; results keep the items' order.
--- Stops handing out items once `cancelled()` turns true. Waits on the frame clock in 30 ms steps (never per frame).
function Hierarchy.mapLimit<T, R>(items: { T }, limit: number, mapper: (item: T) -> R, cancelled: Cancelled?): { R? }
	local results: { R? } = {}
	local count = #items
	if count == 0 then
		return results
	end
	local nextIndex = 0
	local width = math.max(1, math.min(limit, count))
	local active = width
	for _ = 1, width do
		task.spawn(function()
			while true do
				if cancelled and cancelled() then
					break
				end
				nextIndex += 1
				local index = nextIndex
				if index > count then
					break
				end
				local ok, value = pcall(mapper, items[index])
				if ok then
					results[index] = value
				end
			end
			active -= 1
		end)
	end
	while active > 0 do
		task.wait(0.03)
	end
	return results
end

--- The first page of children and every page after it, as `session.list({ parentID })` and its cursors.
local function listChildren(fetch: Fetch, encode: (string) -> string, parentID: string, cancelled: Cancelled?): { any }
	local out = {}
	local used: { [string]: boolean } = {}
	local path = `/api/session?parentID={encode(parentID)}&limit=100`
	for _ = 1, 50 do
		if cancelled and cancelled() then
			break
		end
		local page = fetch(path)
		if type(page) ~= "table" or type(page.data) ~= "table" then
			break
		end
		for _, info in page.data do
			table.insert(out, info)
		end
		local cursor = type(page.cursor) == "table" and page.cursor.next or nil
		if type(cursor) ~= "string" or cursor == "" or used[cursor] then
			break
		end
		used[cursor] = true
		path = `/api/session?cursor={encode(cursor)}`
	end
	return out
end

--- The root of `sessionID`'s family: its topmost ancestor (bounded, cycles ignored).
function Hierarchy.resolveRoot(fetch: Fetch, encode: (string) -> string, sessionID: string): (any?, string?)
	local info, err = fetch(`/api/session/{encode(sessionID)}`)
	local seen = {}
	for _ = 1, 32 do
		local data = type(info) == "table" and (info.data or info) or nil
		if type(data) ~= "table" or type(data.id) ~= "string" then
			return nil, err or "no session"
		end
		seen[data.id] = true
		local parent = data.parentID
		if type(parent) ~= "string" or seen[parent] then
			return data, nil
		end
		local up = fetch(`/api/session/{encode(parent)}`)
		if type(up) ~= "table" then
			return data, nil
		end
		info = up
	end
	return nil, "too deep"
end

--- The whole family under `root`, grandchildren included, breadth first: each level's parents are listed on at most
--- `limit` concurrent requests. Returns the root first.
function Hierarchy.loadSessionFamily(fetch: Fetch, encode: (string) -> string, root: any, limit: number, cancelled: Cancelled?): { any }
	local sessions = { root }
	local seen: { [string]: boolean } = { [root.id] = true }
	local level = { root.id }
	while #level > 0 do
		if cancelled and cancelled() then
			break
		end
		local pages = Hierarchy.mapLimit(level, limit, function(parentID: string)
			return { parent = parentID, children = listChildren(fetch, encode, parentID, cancelled) }
		end, cancelled)
		local nextLevel = {}
		for i = 1, #level do
			local page = pages[i]
			if page then
				for _, info in page.children do
					if type(info) == "table" and type(info.id) == "string" and not seen[info.id] then
						-- A page that ignored the filter must not adopt strangers.
						if info.parentID == nil or info.parentID == page.parent then
							info.parentID = page.parent
							seen[info.id] = true
							table.insert(sessions, info)
							table.insert(nextLevel, info.id)
						end
					end
				end
			end
		end
		level = nextLevel
	end
	return sessions
end

return Hierarchy
