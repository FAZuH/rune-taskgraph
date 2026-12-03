-- Card graph layout: a port of graph.ts. 190-pt cards in a top-down tidy tree, wide fan-outs wrapped into bands of
-- 2-4 columns to fit the panel, settled branches folded into one aggregate card.

local Text = require("./text")

local Graph = {}

Graph.CARD_W = 190
Graph.GAP_X = 28
Graph.GAP_Y = 53
Graph.PAD = 16
Graph.FIT_MIN = 0.78
--- border 2 + top padding 6 + badge row 16 + two title lines 36 + bottom padding 5 + bar 26
Graph.CARD_BASE = 91
Graph.FOLD_H = 73
local TEXT_LINE = 13
Graph.TEXT_LINE = TEXT_LINE

local CARD_W, GAP_X, GAP_Y, PAD, FIT_MIN = Graph.CARD_W, Graph.GAP_X, Graph.GAP_Y, Graph.PAD, Graph.FIT_MIN

export type CardState = "running" | "done" | "error" | "stopped" | "idle"

function Graph.stateOf(status: string): CardState
	if status == "running" then
		return "running"
	elseif status == "failed" then
		return "error"
	elseif status == "interrupted" then
		return "stopped"
	elseif status == "succeeded" then
		return "done"
	end
	return "idle"
end

export type FoldInfo = {
	count: number,
	errorCount: number,
	previews: { string },
	memberIds: { string },
}

export type Card = {
	id: string,
	kind: "agent" | "fold",
	node: any?,
	fold: FoldInfo?,
	parentID: string?,
	depth: number,
	lines: number,
	height: number,
	children: { Card },
	x: number,
	y: number,
	span: number,
}

--- Preview lines a card reserves: CJK counts 10 units, everything else 5.5, against the inner width; 0-3.
function Graph.textLines(text: string?, width: number?): number
	if type(text) ~= "string" or text == "" then
		return 0
	end
	local w = width or CARD_W
	local units = 0
	local ok = pcall(function()
		for _, code in utf8.codes(text) do
			units += if Text.isWide(code) then 10 else 5.5
		end
	end)
	if not ok then
		units = #text * 5.5
	end
	return math.min(3, math.max(1, math.ceil((units * 0.9) / (w - 18))))
end

function Graph.cardHeight(lines: number): number
	return Graph.CARD_BASE + (if lines > 0 then 2 + lines * TEXT_LINE else 0)
end

export type FoldOptions = {
	auto: boolean,
	folded: { [string]: boolean },
	expanded: { [string]: boolean },
	keep: { [string]: boolean },
}

local function settledTree(node: any): boolean
	if node.status == "running" then
		return false
	end
	for _, child in node.children do
		if not settledTree(child) then
			return false
		end
	end
	return true
end

local function agentsIn(node: any, out: { any })
	table.insert(out, node)
	for _, child in node.children do
		agentsIn(child, out)
	end
end

function Graph.foldID(parentID: string): string
	return "fold:" .. parentID
end

--- The visible card tree: agents, and per parent at most one fold card holding its settled branches.
--- `textOf(node)` is the text the card shows under its title (sizes the card).
function Graph.buildCards(root: any, options: FoldOptions, textOf: ((node: any) -> string)?): Card
	local function convert(node: any, depth: number, parentID: string?): Card
		local group = Graph.foldID(node.id)
		local function foldable(child: any): boolean
			return settledTree(child) and not options.keep[child.id]
		end
		local manual, auto = {}, {}
		for _, child in node.children do
			if options.folded[child.id] and foldable(child) then
				table.insert(manual, child)
			end
		end
		if options.auto and not options.expanded[group] then
			for _, child in node.children do
				if foldable(child) and not options.folded[child.id] then
					table.insert(auto, child)
				end
			end
		end
		-- Folding a lone settled card into "1 completed" hides it for nothing; auto-fold needs two.
		local members = table.clone(manual)
		if #auto + #manual >= 2 then
			for _, child in auto do
				table.insert(members, child)
			end
		end
		local memberSet = {}
		for _, member in members do
			memberSet[member.id] = true
		end
		local children: { Card } = {}
		for _, child in node.children do
			if not memberSet[child.id] then
				table.insert(children, convert(child, depth + 1, node.id))
			end
		end
		if #members > 0 then
			local swallowed = {}
			for _, member in members do
				agentsIn(member, swallowed)
			end
			local errors = 0
			for _, member in swallowed do
				if member.status == "failed" then
					errors += 1
				end
			end
			local previews, ids = {}, {}
			for i, member in members do
				if i <= 2 then
					table.insert(previews, member.title)
				end
				table.insert(ids, member.id)
			end
			table.insert(children, {
				id = group,
				kind = "fold",
				fold = { count = #swallowed, errorCount = errors, previews = previews, memberIds = ids },
				parentID = node.id,
				depth = depth + 1,
				lines = 0,
				height = Graph.FOLD_H,
				children = {},
				x = 0,
				y = 0,
				span = CARD_W,
			})
		end
		local lines = Graph.textLines(if textOf then textOf(node) else node.preview)
		return {
			id = node.id,
			kind = "agent",
			node = node,
			parentID = parentID,
			depth = depth,
			lines = lines,
			height = Graph.cardHeight(lines),
			children = children,
			x = 0,
			y = 0,
			span = CARD_W,
		}
	end
	return convert(root, 0, nil)
end

export type Edge = { from: string, to: string, fold: boolean, d: string }
export type CardLayout = { cards: { Card }, edges: { Edge }, width: number, height: number, cols: number }

--- Columns a band may hold at this width: 2 at 360 pt, 4 at 720 pt.
function Graph.bandColsFor(width: number): number
	return math.min(4, math.max(1, math.floor((width / FIT_MIN - 32 + GAP_X) / (CARD_W + GAP_X))))
end

local function chunk<T>(items: { T }, size: number): { { T } }
	local out = {}
	for i = 1, #items, size do
		table.insert(out, table.move(items, i, math.min(i + size - 1, #items), 1, {}))
	end
	return out
end

local function num(n: number): string
	local s = string.format("%.2f", n)
	s = string.gsub(s, "0+$", "")
	s = string.gsub(s, "%.$", "")
	return s
end

--- Parent -> child edge: a short stub out of the parent's bottom centre, a cubic curve, a stub into the child's top.
function Graph.edgePath(x1: number, y1: number, x2: number, y2: number): string
	local span = math.max(1, y2 - y1)
	local stub = math.min(8, span / 3)
	local dy = math.max(16, (span - 2 * stub) / 2)
	return `M {num(x1)} {num(y1)} L {num(x1)} {num(y1 + stub)} C {num(x1)} {num(y1 + stub + dy)}, {num(x2)} {num(
		y2 - stub - dy
	)}, {num(x2)} {num(y2 - stub)} L {num(x2)} {num(y2)}`
end

local function cloneTree(card: Card): Card
	local copy = table.clone(card)
	local children = {}
	for i, child in card.children do
		children[i] = cloneTree(child)
	end
	copy.children = children
	return copy
end

local function bandWidth(band: { Card }): number
	local total = 0
	for _, child in band do
		total += child.span
	end
	return total + GAP_X * (#band - 1)
end

local function run(source: Card, cols: number): CardLayout
	local root = cloneTree(source)
	local function measure(card: Card)
		for _, child in card.children do
			measure(child)
		end
		local span = CARD_W
		for _, band in chunk(card.children, cols) do
			span = math.max(span, bandWidth(band))
		end
		card.span = span
	end
	measure(root)

	local cards: { Card } = {}
	local rows: { [Card]: number } = {}
	local function place(card: Card, left: number, row: number): number
		card.x = left + (card.span - CARD_W) / 2
		rows[card] = row
		table.insert(cards, card)
		local nextRow = row + 1
		local deepest = row
		for _, band in chunk(card.children, cols) do
			local width = bandWidth(band)
			local cursor = left + (card.span - width) / 2
			local bandDeepest = nextRow
			for _, child in band do
				bandDeepest = math.max(bandDeepest, place(child, cursor, nextRow))
				cursor += child.span + GAP_X
			end
			deepest = math.max(deepest, bandDeepest)
			nextRow = bandDeepest + 1
		end
		return deepest
	end
	place(root, PAD, 0)

	-- Every row on one grid, sized by the tallest card.
	local tallest = 0
	for _, card in cards do
		tallest = math.max(tallest, card.height)
	end
	local stride = tallest + GAP_Y
	for _, card in cards do
		card.y = PAD + rows[card] * stride
	end

	local byID: { [string]: Card } = {}
	for _, card in cards do
		byID[card.id] = card
	end
	local edges: { Edge } = {}
	local width, height = 0, 0
	for _, card in cards do
		width = math.max(width, card.x + CARD_W)
		height = math.max(height, card.y + card.height)
		local parent = if card.parentID then byID[card.parentID] else nil
		if parent then
			table.insert(edges, {
				from = parent.id,
				to = card.id,
				fold = card.kind == "fold",
				d = Graph.edgePath(parent.x + CARD_W / 2, parent.y + parent.height, card.x + CARD_W / 2, card.y),
			})
		end
	end
	return { cards = cards, edges = edges, cols = cols, width = width + PAD, height = height + PAD }
end

--- The widest band count that still fits the panel at a readable scale (>= 0.78), then with 20% slack, then one column.
function Graph.layoutCards(root: Card, viewWidth: number): CardLayout
	local room = (viewWidth - 24) / FIT_MIN
	local widest = Graph.bandColsFor(viewWidth)
	for _, slack in { 1, 1.2 } do
		for cols = widest, 2, -1 do
			local layout = run(root, cols)
			if layout.width <= room * slack then
				return layout
			end
		end
	end
	return run(root, 1)
end

--- Auto-fit: fill the panel up to 1.3x, never under the readable 0.78 (0.4 in a short pane).
function Graph.fitView(content: { width: number, height: number }, view: { width: number, height: number }): number
	local innerW = math.max(1, content.width - 2 * PAD)
	local innerH = math.max(1, content.height - 2 * PAD)
	local floor = if view.height < 260 then 0.4 else FIT_MIN
	return math.max(floor, math.min((view.width - 48) / innerW, (view.height - 48) / innerH, 1.3))
end

return Graph
