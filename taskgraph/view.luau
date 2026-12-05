-- The Tasks panel: header, Tree view and Graph view (cards over an SVG of Bézier connectors), the node detail popover
-- and the prompt dialog. Every function here is a render: it never yields; presses run in `view:Handler` coroutines.

local ui = require("@opencode/ui")
local Graph = require("./graph")
local Model = require("./model")
local Text = require("./text")

-- The host camera (fork `ui.canvas`, contract 1.16) pans and zooms the graph by drag, wheel and pinch, as the
-- original's viewport does. The official 1.13 host has no `ui.canvas` and keeps the scroll view below.
local USE_HOST_CAMERA = true
local ZOOM_MIN = 0.4
local ZOOM_MAX = 2
local HEADER_H = 82
local RASTER_MAX = 3000

-- The official host has `ui.surface` (1.14): its pointer and wheel events drive a camera of the plugin's own, so the
-- graph pans by dragging the background or with the wheel, and zooms with Alt + wheel (the host keeps Ctrl + wheel).
local GRID = 16
-- Alt + wheel: zoom factor per point of wheel delta.
local WHEEL_ZOOM = 0.0015
-- The camera never takes the graph out of the panel: at least this many points of it stay in view (as the TSX graph).
local PAN_KEEP = 72

--- Clamps the origin (bx, by) of a graph of size lw×lh at zoom k, shown in a vw×vh panel.
local function clampCamera(bx: number, by: number, k: number, lw: number, lh: number, vw: number, vh: number): (number, number)
	local w, h = lw * k, lh * k
	return math.min(vw - PAN_KEEP, math.max(PAN_KEEP - w, bx)), math.min(vh - PAN_KEEP, math.max(PAN_KEEP - h, by))
end

local CARD_W = Graph.CARD_W

local View = {}

export type Deps = {
	ctx: any,
	family: any,
	t: (key: string, args: { [string]: any }?) -> string,
	prefs: any, -- StoreValue of { mode, fold, autofit, autoOpen, narrowNoAutoOpen }
	uiChanged: any, -- ScriptSignal: panel-local state changed
	openDetail: (id: string, anchorKey: string) -> (),
	openTranscript: (id: string, role: string) -> (),
	openPrompt: (id: string) -> (),
	panelId: string,
	chrome: boolean,
}

local STATE_COLOR = {
	done = "status-success",
	error = "status-danger",
	stopped = "status-warning",
	idle = "icon-weaker",
}

local HEADER_ROW = table.freeze({ w = "full", h = 36, px = 10, gap = 6, align = "center" })
local META = table.freeze({ size = 12, color = "text-weak", truncate = true })
local TREE_ROW = table.freeze({ w = "full", h = 28, pr = 6, gap = 6, align = "center", radius = 4, hover = "surface-hover", press = "surface-press", hoverGroup = true })

function View.new(deps: Deps)
	local api = {}
	local ctx = deps.ctx
	local family = deps.family
	local T = deps.t
	local images = ctx:GetService("Images")
	local theme = ctx:GetService("Theme")
	local i18n = ctx:GetService("I18n")
	local system = ctx:GetService("System")
	local toast = ctx:GetService("Toast")

	-- Panel-local state (not persisted): zoom, user folds, opened fold groups, closed tree branches.
	-- bx, by: where the graph's origin sits in the viewport once the reader moved the camera (nil: centred).
	-- shown: the camera as last drawn, so handlers and the zoom buttons start from what is on screen.
	local state = {
		k = nil :: number?,
		touched = false,
		bx = nil :: number?,
		by = nil :: number?,
		drag = nil :: { x: number, y: number, bx: number, by: number }?,
		shown = { k = 1, bx = 0, by = 0, w = 0, h = 0, lw = nil :: number?, lh = nil :: number? },
		rootId = nil :: string?,
		folded = {} :: { [string]: boolean },
		expanded = {} :: { [string]: boolean },
		closed = {} :: { [string]: boolean },
	}
	local function bump()
		deps.uiChanged:Fire()
	end

	local function prefs()
		local value = deps.prefs:Get()
		return if type(value) == "table" then value else {}
	end
	local function setPref(key: string, value: any)
		local next = table.clone(prefs())
		next[key] = value
		deps.prefs:Set(next)
	end

	local function stateWord(cardState: string): string
		return T("state." .. cardState)
	end
	local function kindLabel(node: any): string
		return T("kind." .. node.role)
	end

	--- The state mark: the host spinner while running, a coloured dot otherwise.
	local function stateMark(cardState: string, size: number): any
		if cardState == "running" then
			return ui.loader({ size = math.max(8, size + 3) })
		end
		return ui.box({ w = size, h = size, radius = size / 2, fill = STATE_COLOR[cardState] or "icon-weaker" })
	end

	------------------------------------------------------------------------------------------------------------------
	-- Derived layout, cached by data version, folds and width.

	local derivedKey = ""
	local derived: { cards: any?, layout: any? } = { cards = nil, layout = nil }
	local function keepSet(sessionId: string): { [string]: boolean }
		local ids = {}
		local id: string? = sessionId
		while id and not ids[id] do
			ids[id] = true
			local info = family.infos[id]
			id = info and info.parentID or nil
		end
		return ids
	end
	local function derive(tree: any, sessionId: string, width: number)
		local p = prefs()
		local key = `{family.changed:Version()}:{deps.uiChanged:Version()}:{deps.prefs:Version()}:{math.floor(width / 8)}:{sessionId}`
		if key == derivedKey then
			return derived
		end
		derivedKey = key
		local cards = Graph.buildCards(tree, {
			auto = p.fold == true,
			folded = state.folded,
			expanded = state.expanded,
			keep = keepSet(sessionId),
		}, function(node)
			return node.preview
		end)
		derived = { cards = cards, layout = Graph.layoutCards(cards, width) }
		return derived
	end

	------------------------------------------------------------------------------------------------------------------
	-- Edges: one SVG for every connector, re-rasterized only when the layout, the zoom or the theme changes.

	local edgeKey = ""
	local edgeImage: any = nil
	local function rgb(color: string): (string, string)
		local hex = theme:Resolve(color :: any)
		local rgbPart = string.sub(hex, 1, 7)
		local alpha = tonumber(string.sub(hex, 8, 9), 16) or 255
		return rgbPart, string.format("%.3f", alpha / 255)
	end
	--- The dot grid over a `w` by `h` area, drawn behind the whole canvas (the host's world), as the original's grid.
	local dotsKey = ""
	local dotsImage: any = nil
	local function dotsBackdrop(w: number, h: number, key: string): any
		if key == dotsKey and dotsImage then
			return dotsImage
		end
		local scale = math.min(2, RASTER_MAX / math.max(w, h, 1))
		local pw, ph = math.max(1, math.ceil(w * scale)), math.max(1, math.ceil(h * scale))
		local dot, dotAlpha = rgb("border-weak")
		local svg = table.concat({
			`<svg xmlns="http://www.w3.org/2000/svg" width="{pw}" height="{ph}" viewBox="0 0 {w} {h}">`,
			`<defs><pattern id="g" width="16" height="16" patternUnits="userSpaceOnUse"><circle cx="8" cy="8" r="0.8" fill="{dot}" fill-opacity="{dotAlpha}"/></pattern></defs>`,
			`<rect width="100%" height="100%" fill="url(#g)"/></svg>`,
		})
		local image = images:FromSvg(svg)
		if dotsImage then
			images:Release(dotsImage)
		end
		dotsImage = image
		dotsKey = key
		return image
	end

	local function edgesImage(layout: any, k: number, key: string, dots: boolean): any
		if key == edgeKey and edgeImage then
			return edgeImage
		end
		local w, h = layout.width * k, layout.height * k
		local scale = math.min(2, RASTER_MAX / math.max(w, h, 1))
		local pw, ph = math.max(1, math.ceil(w * scale)), math.max(1, math.ceil(h * scale))
		local line, lineAlpha = rgb("border-strong")
		local dot, dotAlpha = rgb("border-weak")
		local solid, dashed = {}, {}
		for _, edge in layout.edges do
			table.insert(if edge.fold then dashed else solid, `<path d="{edge.d}"/>`)
		end
		local svg = table.concat({
			`<svg xmlns="http://www.w3.org/2000/svg" width="{pw}" height="{ph}" viewBox="0 0 {layout.width} {layout.height}">`,
			dots and `<defs><pattern id="g" width="16" height="16" patternUnits="userSpaceOnUse"><circle cx="8" cy="8" r="0.8" fill="{dot}" fill-opacity="{dotAlpha}"/></pattern></defs><rect width="100%" height="100%" fill="url(#g)"/>` or "",
			`<g fill="none" stroke="{line}" stroke-opacity="{lineAlpha}" stroke-width="1.4" stroke-linecap="round">`,
			table.concat(solid),
			`</g><g fill="none" stroke="{line}" stroke-opacity="{lineAlpha}" stroke-width="1.4" stroke-dasharray="4 3">`,
			table.concat(dashed),
			"</g></svg>",
		})
		local image = images:FromSvg(svg)
		if edgeImage then
			images:Release(edgeImage)
		end
		edgeImage = image
		edgeKey = key
		return image
	end

	------------------------------------------------------------------------------------------------------------------
	-- Graph cards.

	local function agentCard(view: any, card: any, k: number, ox: number, oy: number, current: string): any
		local node = card.node
		local cardState = Graph.stateOf(node.status)
		local isCurrent = node.id == current
		local settled = cardState ~= "running" and cardState ~= "idle"
		local key = "card:" .. node.id
		local fs = function(n: number): number
			return math.max(6, n * k)
		end
		-- The root is the main session; subagents need no role mark at all, so only main and side chat get one.
		local badges = {}
		if node.role == "main" then
			table.insert(badges, ui.icon("speech-bubble", { size = fs(11), color = "icon-weak", label = kindLabel(node), help = kindLabel(node) }))
		elseif node.role == "side" then
			table.insert(badges, ui.icon("fork", { size = fs(11), color = "icon-weak", label = kindLabel(node), help = kindLabel(node) }))
		end
		if node.model ~= "" then
			table.insert(
				badges,
				ui.text("{1}", { size = fs(9.5), color = "text-weaker", truncate = true, help = node.model }, node.model)
			)
		end
		if node.role == "subagent" then
			table.insert(
				badges,
				ui.box({ px = 5 * k, radius = 4 * k, fill = "surface-2" }, {
					ui.text("{1}", { size = fs(9.5), color = "text-weak", noWrap = true }, T("mode.continuable")),
				})
			)
		end
		local top = {
			ui.row({ w = "full", h = 16 * k, gap = 5 * k, align = "center", clip = true }, badges),
			ui.box({ w = "full", maxH = 36 * k, clip = true }, {
				ui.text("{1}", { size = fs(12), weight = "semibold", lineHeight = 18 * k, color = "text-strong", wrap = true, w = "full" }, node.title),
			}),
		}
		if card.lines > 0 then
			table.insert(
				top,
				ui.box({
					w = "full",
					h = card.lines * Graph.TEXT_LINE * k + 2 * k,
					clip = true,
					radius = 3 * k,
				}, {
					ui.text("{1}", { size = fs(10), lineHeight = Graph.TEXT_LINE * k, color = "text-weak", wrap = true, w = "full" }, node.preview),
				})
			)
		end
		local bar = { stateMark(cardState, 7 * k) }
		if node.activity == "" or cardState == "idle" or cardState == "error" then
			table.insert(bar, ui.text("{1}", { size = fs(11), color = "text-base", noWrap = true }, stateWord(cardState)))
		end
		if node.activity ~= "" then
			table.insert(
				bar,
				ui.box({ grow = 1, shrink = true, minW = 0, clip = true }, {
					ui.text("{1}", { size = fs(11), color = "text-weak", truncate = true }, node.activity),
				})
			)
		else
			table.insert(bar, ui.spacer())
		end
		if node.role ~= "main" and cardState ~= "running" and not isCurrent then
			table.insert(
				bar,
				ui.box({
					w = 18 * k,
					h = 18 * k,
					center = true,
					radius = 4 * k,
					hover = "surface-hover",
					help = T("fold.one"),
					label = T("fold.one"),
					onPress = view:Handler(function()
						state.folded[node.id] = true
						bump()
					end),
				}, { ui.icon("chevron-down", { size = fs(12), color = "icon-weak" }) })
			)
		end
		local help = if node.preview ~= "" then node.preview else nil
		-- The key sits on a keyed wrapper: the detail popover anchors to it, and the card is its only child.
		return ui.row({ key = key, pin = { left = ox + card.x * k, top = oy + card.y * k }, w = CARD_W * k, h = card.height * k }, { ui.col({
			w = "full",
			h = "full",
			fill = if isCurrent then "surface-selected" else "surface-1",
			hover = "surface-hover",
			border = if isCurrent or node.role == "main" then "accent" elseif cardState == "error" then "status-danger" else "border-weak",
			radius = 8 * k,
			shadow = if isCurrent then "raised" else nil,
			opacity = if settled and not isCurrent then 0.86 else 1,
			clip = true,
			role = "button",
			label = node.title,
			onPress = view:Handler(function()
				deps.openDetail(node.id, key)
			end),
		}, {
			ui.col({ w = "full", grow = 1, px = 8 * k, pt = 6 * k, gap = 1 * k, clip = true }, top),
			ui.divider(),
			ui.row({ w = "full", h = 26 * k, px = 8 * k, gap = 5 * k, align = "center", help = help }, bar),
		}) })
	end

	local function foldCard(view: any, card: any, k: number, ox: number, oy: number): any
		local fold = card.fold
		local fs = function(n: number): number
			return math.max(6, n * k)
		end
		local names = table.concat(fold.previews, " / ")
		if #fold.memberIds > #fold.previews then
			names ..= ` +{#fold.memberIds - #fold.previews}`
		end
		local bar = {
			ui.icon("checklist", { size = fs(12), color = "icon-weak" }),
			ui.text("{1}", { size = fs(11), color = "text-weak" }, T("fold.open")),
			ui.spacer(),
		}
		if fold.errorCount > 0 then
			table.insert(bar, ui.text("{1}", { size = fs(11), color = "status-danger" }, T("fold.errors", { count = fold.errorCount })))
		end
		return ui.col({
			key = card.id,
			pin = { left = ox + card.x * k, top = oy + card.y * k },
			w = CARD_W * k,
			h = card.height * k,
			fill = "bg-weak",
			hover = "surface-hover",
			border = "border-base",
			radius = 8 * k,
			clip = true,
			role = "button",
			label = T("fold.expand"),
			onPress = view:Handler(function()
				state.expanded[card.id] = true
				for _, id in fold.memberIds do
					state.folded[id] = nil
				end
				bump()
			end),
		}, {
			ui.col({ w = "full", grow = 1, px = 8 * k, pt = 6 * k, gap = 2 * k, clip = true }, {
				ui.row({ h = 16 * k, gap = 4 * k, align = "center" }, {
					ui.icon("check-small", { size = fs(12), color = "status-success" }),
					ui.text("{1}", { size = fs(10), weight = "medium", color = "text-weak" }, T("fold.completed", { count = fold.count })),
				}),
				ui.text("{1}", { size = fs(12), color = "text-base", truncate = true }, names),
			}),
			ui.divider(),
			ui.row({ w = "full", h = 26 * k, px = 8 * k, gap = 5 * k, align = "center" }, bar),
		})
	end

	local function zoomFor(layout: any, viewW: number, viewH: number, rootId: string): number
		if rootId ~= state.rootId then
			state.rootId = rootId
			state.touched = false
			state.k = nil
			state.bx = nil
			state.by = nil
			state.drag = nil
		end
		local fit = Graph.fitView(layout, { width = viewW, height = viewH })
		if not state.touched and prefs().autofit ~= false then
			return fit
		end
		if state.k == nil then
			state.k = fit
		end
		return state.k :: number
	end

	--- The host's camera (`ui.canvas`, the fork's Rune): the world is laid out in points at zoom 1, and the host pans
	--- and zooms it by drag, wheel and pinch, with its own zoom cluster. Without it, the scroll view below.
	local function canvasBody(view: any, tree: any, props: any, layout: any, viewW: number, viewH: number): any
		-- The world is wider than the graph by a viewport's worth, so the dot grid fills the panel at the zoom-out
		-- limit; the graph sits centred in it (ox, oy), and the camera centres the world.
		local marginX = math.max(viewW, layout.width) / 2 + 96
		local marginY = math.max(viewH, layout.height) / 2 + 96
		local worldW, worldH = layout.width + 2 * marginX, layout.height + 2 * marginY
		local ox, oy = marginX, marginY
		local children = {}
		local scheme = theme:IsDark() and "d" or "l"
		local grid = dotsBackdrop(worldW, worldH, `{worldW}:{worldH}:{scheme}:{theme:Current().id}`)
		if grid then
			table.insert(children, ui.image({ image = grid, pin = { left = 0, top = 0 }, w = worldW, h = worldH, fit = "fill" }))
		end
		local image = edgesImage(layout, 1, `{derivedKey}:1:{scheme}:{theme:Current().id}:n`, false)
		if image then
			table.insert(children, ui.image({ image = image, pin = { left = ox, top = oy }, w = layout.width, h = layout.height, fit = "fill" }))
		end
		for _, card in layout.cards do
			if card.kind == "fold" then
				table.insert(children, foldCard(view, card, 1, ox, oy))
			else
				table.insert(children, agentCard(view, card, 1, ox, oy, props.sessionId))
			end
		end
		local body = ui.canvas({
			key = `canvas:{props.sessionId}`,
			w = "full",
			grow = 1,
			minH = 0,
			contentW = worldW,
			contentH = worldH,
			fitZoom = Graph.fitView(layout, { width = viewW, height = viewH }),
			autofit = prefs().autofit ~= false,
			resetKey = tree.id,
			controls = true,
		}, children)
		return body
	end

	------------------------------------------------------------------------------------------------------------------
	-- The plugin's own camera (official host): screen = (bx, by) + k * world.

	--- Freezes the camera where it is drawn, so autofit stops following once the reader moves it.
	local function holdCamera()
		local shown = state.shown
		state.k = shown.k
		state.bx = shown.bx
		state.by = shown.by
		state.touched = true
	end

	--- Keeps the origin (bx, by) at zoom k within the panel, using the size of the graph as last drawn.
	local function keepInView(bx: number, by: number, k: number): (number, number)
		local shown = state.shown
		if shown.lw == nil or shown.lh == nil then
			return bx, by
		end
		return clampCamera(bx, by, k, shown.lw, shown.lh, shown.w, shown.h)
	end

	--- Zooms by `factor` keeping the world point under (px, py) in place.
	local function zoomAt(factor: number, px: number, py: number)
		holdCamera()
		local k = state.k :: number
		local nextK = math.clamp(k * factor, ZOOM_MIN, ZOOM_MAX)
		if nextK == k then
			return
		end
		local wx = (px - (state.bx :: number)) / k
		local wy = (py - (state.by :: number)) / k
		state.k = nextK
		state.bx, state.by = keepInView(px - wx * nextK, py - wy * nextK, nextK)
		bump()
	end

	local function onPointerDown(event: any)
		if type(event) ~= "table" or (event.button ~= "left" and event.button ~= "middle") then
			return
		end
		holdCamera()
		state.drag = { x = event.x, y = event.y, bx = state.bx :: number, by = state.by :: number }
	end
	local function onPointerMove(event: any)
		local drag = state.drag
		if drag == nil or type(event) ~= "table" then
			return
		end
		-- A release outside the panel never reaches onPointerUp: no button down means the drag is over.
		if type(event.buttons) == "number" and bit32.band(event.buttons, 5) == 0 then
			state.drag = nil
			return
		end
		state.bx, state.by = keepInView(drag.bx + (event.x - drag.x), drag.by + (event.y - drag.y), state.k :: number)
		bump()
	end
	local function onPointerUp()
		state.drag = nil
	end
	local function onScroll(event: any)
		if type(event) ~= "table" then
			return
		end
		local dx = tonumber(event.dx) or 0
		local dy = tonumber(event.dy) or 0
		-- The host reports a wheel turned towards the reader (scroll down) as a negative dy: the content follows it up.
		-- The official host keeps Ctrl + wheel for itself; Alt + wheel zooms there.
		if event.ctrl or event.mod or event.alt then
			zoomAt(math.exp(dy * WHEEL_ZOOM), tonumber(event.x) or state.shown.w / 2, tonumber(event.y) or state.shown.h / 2)
			return
		end
		holdCamera()
		-- Shift turns a mouse wheel's vertical turn into a horizontal pan.
		if event.shift and dx == 0 then
			state.bx = (state.bx :: number) + dy
		else
			state.bx = (state.bx :: number) + dx
			state.by = (state.by :: number) + dy
		end
		state.bx, state.by = keepInView(state.bx :: number, state.by :: number, state.k :: number)
		bump()
	end

	--- The graph under the plugin's camera: a surface behind the cards takes drags and the wheel.
	local function surfaceBody(view: any, layout: any, props: any, viewW: number, viewH: number, k: number): any
		local cw, ch = layout.width * k, layout.height * k
		local bx, by = state.bx, state.by
		if not state.touched or bx == nil or by == nil then
			bx = (viewW - cw) / 2
			by = math.max(12, (viewH - ch) / 2)
		end
		-- Clamped on every draw, so a panel that shrinks (or a window resize) cannot leave the graph out of view.
		local ox, oy = clampCamera(bx :: number, by :: number, k, layout.width, layout.height, viewW, viewH)
		state.shown = { k = k, bx = ox, by = oy, w = viewW, h = viewH, lw = layout.width, lh = layout.height }
		local scheme = theme:IsDark() and "d" or "l"
		local children = {}
		-- The dot grid is one viewport (plus a cell) wide and slides by the pan modulo a cell, so it never re-rasterizes.
		local gw, gh = math.ceil(viewW + 2 * GRID), math.ceil(viewH + 2 * GRID)
		local grid = dotsBackdrop(gw, gh, `{gw}:{gh}:{scheme}:{theme:Current().id}`)
		if grid then
			table.insert(children, ui.image({ image = grid, pin = { left = (ox % GRID) - GRID, top = (oy % GRID) - GRID }, w = gw, h = gh, fit = "fill" }))
		end
		local image = edgesImage(layout, k, `{derivedKey}:{k}:{scheme}:{theme:Current().id}:n`, false)
		if image then
			table.insert(children, ui.image({ image = image, pin = { left = ox, top = oy }, w = cw, h = ch, fit = "fill" }))
		end
		table.insert(
			children,
			ui.surface({
				key = "camera",
				pin = { left = 0, top = 0 },
				w = viewW,
				h = viewH,
				onPointerDown = onPointerDown,
				onPointerMove = onPointerMove,
				onPointerUp = onPointerUp,
				onScroll = onScroll,
			})
		)
		for _, card in layout.cards do
			if card.kind == "fold" then
				table.insert(children, foldCard(view, card, k, ox, oy))
			else
				table.insert(children, agentCard(view, card, k, ox, oy, props.sessionId))
			end
		end
		return ui.box({ w = "full", grow = 1, minH = 0, clip = true, key = "canvas" }, children)
	end

	local function graphBody(view: any, tree: any, props: any): any
		local viewW, viewH = props.width, math.max(120, props.height - HEADER_H)
		local d = derive(tree, props.sessionId, viewW)
		local layout = d.layout
		if USE_HOST_CAMERA and ui.canvas then
			return canvasBody(view, tree, props, layout, viewW, viewH), nil
		end
		if ui.surface then
			local kk = zoomFor(layout, viewW, viewH, tree.id)
			return surfaceBody(view, layout, props, viewW, viewH, kk), kk
		end
		local k = zoomFor(layout, viewW, viewH, tree.id)
		local cw, ch = layout.width * k, layout.height * k
		local ox = math.max(0, (viewW - cw) / 2)
		local oy = math.max(12, (viewH - ch) / 2)
		local children = {}
		local scheme = theme:IsDark() and "d" or "l"
		local image = edgesImage(layout, k, `{derivedKey}:{k}:{scheme}:{theme:Current().id}:n`, false)
		if image then
			table.insert(children, ui.image({ image = image, pin = { left = ox, top = oy }, w = cw, h = ch, fit = "fill" }))
		end
		for _, card in layout.cards do
			if card.kind == "fold" then
				table.insert(children, foldCard(view, card, k, ox, oy))
			else
				table.insert(children, agentCard(view, card, k, ox, oy, props.sessionId))
			end
		end
		-- The dot grid covers the whole scroll area, behind the graph, so the panel's back is dotted too.
		local boxW, boxH = math.max(viewW - 2, cw + 2 * ox), math.max(viewH - 2, ch + oy + 12)
		local grid = dotsBackdrop(boxW, boxH, `{boxW}:{boxH}:{scheme}:{theme:Current().id}`)
		if grid then
			table.insert(children, 1, ui.image({ image = grid, pin = { left = 0, top = 0 }, w = boxW, h = boxH, fit = "fill" }))
		end
		local body = {
			ui.box({ w = boxW, h = boxH }, children),
		}
		return ui.box({ w = "full", grow = 1, minH = 0, scrollX = true, scrollY = true, clip = true, key = "canvas" }, body), k
	end

	------------------------------------------------------------------------------------------------------------------
	-- Tree view.

	local function treeBody(view: any, tree: any, props: any): any
		local rows = {}
		local function walk(node: any, depth: number)
			table.insert(rows, { node = node, depth = depth })
			if #node.children > 0 and not state.closed[node.id] then
				for _, child in node.children do
					walk(child, depth + 1)
				end
			end
		end
		walk(tree, 0)
		local current = props.sessionId
		local nodes = ui.each(rows, function(row)
			return "row:" .. row.node.id
		end, function(row)
			local n = row.node
			return `{n.status}|{n.title}|{n.model}|{n.activity}|{row.depth}|{state.closed[n.id] and 1 or 0}|{n.id == current and 1 or 0}|{#n.children}|{n.prompt ~= "" and 1 or 0}|{i18n:Locale().id}`
		end, function(row)
			local node = row.node
			local cardState = Graph.stateOf(node.status)
			local key = "row:" .. node.id
			local open = not state.closed[node.id]
			local cells = {
				stateMark(cardState, 7),
				ui.box({ grow = 1, shrink = true, minW = 0, clip = true }, {
					ui.text("{1}", { size = 13, color = "text-strong", truncate = true }, node.title),
				}),
				ui.box({ shrink = true, minW = 0, maxW = 180, clip = true }, {
					ui.text("{1}", META, if node.activity ~= "" then node.activity else stateWord(cardState)),
				}),
			}
			if node.model ~= "" then
				table.insert(cells, 3, ui.box({ shrink = true, minW = 0, maxW = 120, clip = true }, {
					ui.text("{1}", { size = 11, color = "text-weaker", truncate = true, help = node.model }, node.model),
				}))
			end
			if node.prompt ~= "" then
				table.insert(
					cells,
					ui.box({
						w = 22,
						h = 22,
						center = true,
						radius = 4,
						hover = "surface-hover",
						revealOnHover = true,
						help = T("prompt.show"),
						label = T("prompt.show"),
						onPress = view:Handler(function()
							deps.openPrompt(node.id)
						end),
					}, { ui.icon("speech-bubble", { size = 14, color = "icon-weak" }) })
				)
			end
			if #node.children > 0 then
				table.insert(
					cells,
					ui.iconButton({
						icon = if open then "chevron-down" else "chevron-right",
						size = "small",
						variant = "ghost",
						label = if open then T("collapse") else T("expand"),
						help = if open then T("collapse") else T("expand"),
						onPress = view:Handler(function()
							state.closed[node.id] = if open then true else nil
							bump()
						end),
					})
				)
			else
				table.insert(cells, ui.box({ w = 24 }))
			end
			return ui.row(TREE_ROW, {
				key = key,
				pl = 10 + row.depth * 18,
				selected = node.id == current,
				role = "button",
				label = node.title,
				onPress = view:Handler(function()
					deps.openDetail(node.id, key)
				end),
			}, cells)
		end)
		return ui.col({ w = "full", grow = 1, minH = 0, scrollY = true, px = 6, py = 6, gap = 1, key = "tree" }, nodes)
	end

	------------------------------------------------------------------------------------------------------------------
	-- Header and panel.

	local function header(view: any, tree: any?, mode: string, k: number?): any
		local stats = family.stats
		local title = {
			ui.icon("checklist", { size = 16, color = "icon-base" }),
			ui.text("{1}", { size = 13, weight = "semibold", color = "text-strong", noWrap = true }, T("panel.title")),
		}
		if tree and tree.title ~= "" then
			table.insert(title, ui.text("·", { color = "text-weaker" }))
			table.insert(
				title,
				ui.box({ grow = 1, shrink = true, minW = 0, clip = true, help = tree.title }, {
					ui.text("{1}", { size = 13, color = "text-base", truncate = true }, tree.title),
				})
			)
		else
			table.insert(title, ui.spacer())
		end
		if stats and stats.sessions > 0 then
			local count = T("subagents", { count = stats.sessions })
			if stats.running > 0 then
				count ..= " · " .. T("count.running", { count = stats.running })
			end
			table.insert(title, ui.text("{1}", { size = 12, color = "text-weak", noWrap = true }, count))
		end
		if family.loading then
			table.insert(title, ui.box({ w = 28, h = 28, center = true }, { ui.loader({ size = 14 }) }))
		else
			table.insert(
				title,
				ui.iconButton({
					icon = "outline-rotate-clockwise",
					variant = "ghost",
					label = T("refresh"),
					help = T("refresh"),
					onPress = view:Handler(function()
						family:refresh()
					end),
				})
			)
		end

		local foldOn = prefs().fold == true
		local controls = {
			ui.segmented({
				key = "mode",
				value = mode,
				items = {
					{ id = "graph", icon = "branch", label = T("mode.graph") },
					{ id = "tree", icon = "bullet-list", label = T("mode.tree") },
				},
				onChange = view:Handler(function(event)
					if event.value == "graph" or event.value == "tree" then
						setPref("mode", event.value)
					end
				end),
			}),
			ui.text("{1}", { size = 12, color = "text-weak", noWrap = true }, if mode == "graph" then T("mode.graph") else T("mode.tree")),
			ui.spacer(),
			ui.iconButton({
				icon = "checklist",
				variant = "ghost",
				pressed = foldOn,
				label = if foldOn then T("fold.unfoldAll") else T("fold.all"),
				help = if foldOn then T("fold.unfoldAll") else T("fold.all"),
				onPress = view:Handler(function()
					local nextValue = not foldOn
					if not nextValue then
						table.clear(state.folded)
					end
					table.clear(state.expanded)
					setPref("fold", nextValue)
					bump()
				end),
			}),
		}
		if mode == "graph" and k then
			local function zoom(factor: number)
				if ui.surface then
					-- Around the middle of the view, as the host camera's cluster does.
					zoomAt(factor, state.shown.w / 2, state.shown.h / 2)
					return
				end
				state.k = math.clamp(k * factor, ZOOM_MIN, ZOOM_MAX)
				state.touched = true
				bump()
			end
			table.insert(
				controls,
				ui.iconButton({
					icon = "outline-magnifier-minus",
					variant = "ghost",
					label = T("zoom.out"),
					help = T("zoom.out"),
					disabled = k <= ZOOM_MIN + 0.001,
					onPress = view:Handler(function()
						zoom(1 / 1.2)
					end),
				})
			)
			table.insert(controls, ui.box({ w = 40, center = true }, { ui.text("{1}%", { size = 12, color = "text-weak", tabular = true }, math.floor(k * 100 + 0.5)) }))
			table.insert(
				controls,
				ui.iconButton({
					icon = "outline-magnifier-plus",
					variant = "ghost",
					label = T("zoom.in"),
					help = T("zoom.in"),
					disabled = k >= ZOOM_MAX - 0.001,
					onPress = view:Handler(function()
						zoom(1.2)
					end),
				})
			)
			table.insert(
				controls,
				ui.iconButton({
					icon = "outline-maximize",
					variant = "ghost",
					label = T("fit"),
					help = T("fit"),
					onPress = view:Handler(function()
						state.touched = false
						state.k = nil
						state.bx = nil
						state.by = nil
						bump()
					end),
				})
			)
		end
		return ui.col({ w = "full", h = HEADER_H - 1 }, {
			ui.row(HEADER_ROW, title),
			ui.row(HEADER_ROW, controls),
		})
	end

	function api.panel(view: any, props: any): any
		family:ensure(props.sessionId)
		family:ensurePolling()
		local version = table.concat({
			family.changed:Version(),
			deps.uiChanged:Version(),
			deps.prefs:Version(),
			math.floor(props.width),
			math.floor(props.height),
			props.sessionId,
		}, ":")
		return view:Memo("panel", version, function()
			local tree = family:getTree()
			local mode = if prefs().mode == "tree" then "tree" else "graph"
			local body, k
			if family.failed and not tree then
				body = ui.col({ w = "full", grow = 1, center = true, gap = 8 }, {
					ui.text("{1}", { color = "text-weak" }, T("error.body")),
					ui.button({
						text = T("retry"),
						icon = "outline-rotate-clockwise",
						size = "small",
						onPress = view:Handler(function()
							family:refresh()
						end),
					}),
				})
			elseif not tree then
				body = ui.col({ w = "full", grow = 1, center = true }, { ui.shimmer(T("loading.title"), { color = "text-weak" }) })
			elseif mode == "graph" then
				body, k = graphBody(view, tree, props)
			else
				body = treeBody(view, tree, props)
			end
			local children = { header(view, tree, mode, k), ui.divider() }
			if family.failed and tree then
				table.insert(
					children,
					ui.row({ w = "full", px = 10, py = 6, gap = 8, align = "center", fill = "status-danger-bg" }, {
						ui.box({ grow = 1, shrink = true, minW = 0 }, { ui.text("{1}", { size = 12, color = "text-base" }, T("error.body")) }),
						ui.button({
							text = T("retry"),
							size = "small",
							variant = "neutral",
							onPress = view:Handler(function()
								family:refresh()
							end),
						}),
					})
				)
			end
			table.insert(children, body)
			return ui.col({ w = "full", h = "full" }, children)
		end)
	end

	------------------------------------------------------------------------------------------------------------------
	-- Node detail popover and prompt dialog.

	local GRID_LABEL = table.freeze({ size = 12, color = "text-weak", w = 72 })
	local GRID_VALUE = table.freeze({ size = 12, color = "text-base", truncate = true })
	local function gridRow(label: string, value: any): any
		return ui.row({ w = "full", gap = 8, align = "center", h = 20 }, {
			ui.text("{1}", GRID_LABEL, label),
			if type(value) == "string" then ui.box({ grow = 1, shrink = true, minW = 0, clip = true }, { ui.text("{1}", GRID_VALUE, value) }) else value,
		})
	end

	function api.detail(view: any, props: any): any
		local data = props.data or {}
		local id = data.id
		local node = if type(id) == "string" then Model.find(family:getTree(), id) else nil
		if not node then
			return ui.col({ pad = 12 }, { ui.text("{1}", { color = "text-weak" }, T("loading.title")) })
		end
		local cardState = Graph.stateOf(node.status)
		local rows = {
			ui.text("{1}", { size = 11, weight = "medium", color = "text-weaker" }, T("detail.title")),
			ui.row({ w = "full", gap = 6, align = "center" }, {
				ui.icon(if node.role == "main" then "speech-bubble" else "checklist", { size = 14, color = "icon-base" }),
				ui.box({ grow = 1, shrink = true, minW = 0 }, { ui.text("{1}", { size = 13, weight = "semibold", color = "text-strong", wrap = true, w = "full" }, node.title) }),
			}),
		}
		if node.activity ~= "" then
			table.insert(rows, ui.text("{1}", { size = 12, color = "text-interactive", wrap = true, w = "full" }, node.activity))
		end
		if node.preview ~= "" then
			table.insert(rows, ui.box({ w = "full", maxH = 64, clip = true }, { ui.text("{1}", { size = 12, color = "text-weak", wrap = true, w = "full" }, node.preview) }))
		end
		table.insert(rows, ui.divider())
		table.insert(rows, gridRow(T("detail.state"), ui.row({ gap = 6, align = "center" }, { stateMark(cardState, 7), ui.text("{1}", GRID_VALUE, stateWord(cardState)) })))
		table.insert(rows, gridRow(T("detail.mode"), if node.role == "subagent" then T("mode.continuable") else kindLabel(node)))
		if node.role ~= "main" then
			table.insert(rows, gridRow(T("detail.agent"), node.agent))
		end
		if node.model ~= "" then
			table.insert(rows, gridRow(T("detail.model"), node.model))
		end
		local tokens = node.tokens
		if tokens then
			local cache = tokens.cache or {}
			local total = (tokens.input or 0) + (tokens.output or 0) + (tokens.reasoning or 0) + (cache.read or 0) + (cache.write or 0)
			if total > 0 then
				table.insert(rows, gridRow(T("detail.tokens"), Text.tokens(total)))
			end
		end
		if node.startedAt > 0 then
			local elapsed = (node.endedAt or system:Now()) - node.startedAt
			if elapsed > 0 then
				table.insert(rows, gridRow(T("detail.duration"), Text.duration(elapsed)))
			end
		end
		if data.unreachable then
			table.insert(rows, ui.text("{1}", { size = 11, color = "text-weaker", wrap = true }, T("detail.notInTab")))
		end
		local actions = {}
		table.insert(
			actions,
			ui.button({
				text = T("detail.open"),
				icon = "outline-arrow-up-right",
				size = "small",
				variant = "contrast",
				-- A child or side chat opens in the side chat plugin's transcript panel; a session that
				-- is neither routed nor open as a tab and has no panel says so above and stays disabled.
				disabled = data.unreachable == true,
				onPress = view:Handler(function()
					deps.openTranscript(node.id, node.role)
				end),
			})
		)
		if node.prompt ~= "" then
			table.insert(
				actions,
				ui.button({
					text = T("prompt.show"),
					icon = "speech-bubble",
					size = "small",
					variant = "neutral",
					onPress = view:Handler(function()
						deps.openPrompt(node.id)
					end),
				})
			)
		end
		table.insert(
			actions,
			ui.button({
				text = T("detail.copy"),
				icon = "outline-copy",
				size = "small",
				variant = "ghost",
				onPress = view:Handler(function()
					system:CopyText(node.id)
					toast:Success(T("detail.copied"), node.id)
				end),
			})
		)
		table.insert(rows, ui.row({ w = "full", gap = 6, pt = 4, wrap = true }, actions))
		local content = ui.col({ w = "full", pad = 12, gap = 6, maxH = 520, scrollY = true }, rows)
		-- 1.15+: the host draws the popover card and material; 1.13: this plugin's own frame, as Pond does.
		if deps.chrome then
			return ui.col({ key = "detail", w = 300, maxH = 520, clip = true }, { content })
		end
		return ui.frame({ key = "detail", w = 300, maxH = 520, fill = "surface-1", radius = 12, border = "border-weak", shadow = "floating", clip = true }, { content })
	end

	function api.prompt(view: any, props: any): any
		local data = props.data or {}
		local id = data.id
		local node = if type(id) == "string" then Model.find(family:getTree(), id) else nil
		local prompt = if type(id) == "string" then family.prompts[id] else nil
		local title = if node then node.title else T("prompt.title")
		local body
		if prompt == nil then
			body = ui.shimmer(T("loading.title"), { color = "text-weak" })
		elseif prompt == "" then
			body = ui.text("{1}", { color = "text-weak" }, T("prompt.none"))
		else
			body = ui.markdown({ source = prompt, selectable = true, size = 13 })
		end
		return ui.col({ w = "full", h = "full" }, {
			ui.dialogHeader({ title = title, description = if node then `{T("prompt.title")} · {node.agent}` else nil }),
			ui.col({ w = "full", grow = 1, shrink = true, minH = 0, scrollY = true, px = 20, pb = 20, pt = 4 }, { body }),
		})
	end

	return api
end

return View
