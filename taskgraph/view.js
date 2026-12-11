// The Tasks panel: header, Tree view and Graph view (cards over an SVG of Bézier connectors), the node detail popover
// and the prompt dialog. Every function here is a render: it never awaits; presses run in plain (handler) functions.

const ui = require("@opencode/ui");
const Graph = require("./graph");
const Model = require("./model");
const Text = require("./text");

// The host camera (fork `ui.canvas`, contract 1.16) pans and zooms the graph by drag, wheel and pinch, as the
// original's viewport does. The official host has no `ui.canvas` and keeps the scroll view below.
const USE_HOST_CAMERA = true;
const ZOOM_MIN = 0.4;
const ZOOM_MAX = 2;
const HEADER_H = 82;
const RASTER_MAX = 3000;

const CARD_W = Graph.CARD_W;

// Fork-only `ui.canvas`: probed, never assumed.
let hasCanvas = false;
try {
  hasCanvas = typeof ui.canvas === "function";
} catch (e) {
  hasCanvas = false;
}
// The official host has `ui.surface` (1.14): its pointer and wheel events drive a camera of the plugin's own, so the
// graph pans by dragging the background or with the wheel, and zooms with Alt + wheel (the host keeps Ctrl + wheel).
let hasSurface = false;
try {
  hasSurface = typeof ui.surface === "function";
} catch (e) {
  hasSurface = false;
}
const GRID = 16;
// Alt + wheel: zoom factor per point of wheel delta.
const WHEEL_ZOOM = 0.0015;

const View = {};

/**
 * Deps: { ctx, family, t(key, args?), prefs (StoreValue of { mode, fold, autofit, autoOpen, narrowNoAutoOpen }),
 *   uiChanged (ScriptSignal: panel-local state changed), openDetail(id, anchorKey), openTranscript(id, role),
 *   openPrompt(id), panelId, chrome }
 */

const STATE_COLOR = {
  done: "status-success",
  error: "status-danger",
  stopped: "status-warning",
  idle: "icon-weaker",
};

const HEADER_ROW = Object.freeze({ w: "full", h: 36, px: 10, gap: 6, align: "center" });
const META = Object.freeze({ size: 12, color: "text-weak", truncate: true });
const TREE_ROW = Object.freeze({ w: "full", h: 28, pr: 6, gap: 6, align: "center", radius: 4, hover: "surface-hover", press: "surface-press", hoverGroup: true });

function isTable(value) {
  return typeof value === "object" && value !== null;
}

function clearObject(map) {
  for (const key of Object.keys(map)) {
    delete map[key];
  }
}

// Luau leaves a `nil` field out of a props table; strict props want it absent too.
function defined(props) {
  for (const key of Object.keys(props)) {
    if (props[key] === undefined) {
      delete props[key];
    }
  }
  return props;
}

View.new = function (deps) {
  const api = {};
  const ctx = deps.ctx;
  const family = deps.family;
  const T = deps.t;
  const images = ctx.GetService("Images");
  const theme = ctx.GetService("Theme");
  const i18n = ctx.GetService("I18n");
  const system = ctx.GetService("System");
  const toast = ctx.GetService("Toast");

  // Panel-local state (not persisted): zoom, user folds, opened fold groups, closed tree branches.
  // bx, by: where the graph's origin sits in the viewport once the reader moved the camera (undefined: centred).
  // shown: the camera as last drawn, so handlers and the zoom buttons start from what is on screen.
  const state = {
    k: undefined,
    touched: false,
    bx: undefined,
    by: undefined,
    drag: undefined,
    shown: { k: 1, bx: 0, by: 0, w: 0, h: 0 },
    rootId: undefined,
    folded: {},
    expanded: {},
    closed: {},
  };
  function bump() {
    deps.uiChanged.Fire();
  }

  function prefs() {
    const value = deps.prefs.Get();
    return isTable(value) ? value : {};
  }
  function setPref(key, value) {
    const next = Object.assign({}, prefs());
    next[key] = value;
    deps.prefs.Set(next);
  }

  function stateWord(cardState) {
    return T("state." + cardState);
  }
  function kindLabel(node) {
    return T("kind." + node.role);
  }

  /** Total tokens of a node (0 when the server reported none yet). */
  function tokenTotal(node) {
    const tokens = node.tokens;
    if (!tokens) {
      return 0;
    }
    const cache = tokens.cache ?? {};
    return (tokens.input ?? 0) + (tokens.output ?? 0) + (tokens.reasoning ?? 0) + (cache.read ?? 0) + (cache.write ?? 0);
  }

  /** Compact node stats for cards and tree rows: "84K Tokens · 4m 12s" (each part only when known). */
  function nodeStats(node) {
    const parts = [];
    const total = tokenTotal(node);
    if (total > 0) {
      parts.push(`${Text.tokens(total)} ${T("detail.tokens")}`);
    }
    if (node.startedAt > 0) {
      const elapsed = (node.endedAt ?? system.Now()) - node.startedAt;
      if (elapsed > 0) {
        parts.push(Text.duration(elapsed));
      }
    }
    return parts.join(" · ");
  }

  /** The state mark: the host spinner while running, a coloured dot otherwise. */
  function stateMark(cardState, size) {
    if (cardState === "running") {
      return ui.loader({ size: Math.max(8, size + 3) });
    }
    return ui.box({ w: size, h: size, radius: size / 2, fill: STATE_COLOR[cardState] ?? "icon-weaker" });
  }

  // ----------------------------------------------------------------------------------------------------------------
  // Derived layout, cached by data version, folds and width.

  let derivedKey = "";
  let derived = { cards: undefined, layout: undefined };
  function keepSet(sessionId) {
    const ids = {};
    let id = sessionId;
    while (id && !ids[id]) {
      ids[id] = true;
      const info = family.infos[id];
      id = info ? info.parentID : undefined;
    }
    return ids;
  }
  function derive(tree, sessionId, width) {
    const p = prefs();
    const key = `${family.changed.Version()}:${deps.uiChanged.Version()}:${deps.prefs.Version()}:${Math.floor(width / 8)}:${sessionId}`;
    if (key === derivedKey) {
      return derived;
    }
    derivedKey = key;
    const cards = Graph.buildCards(
      tree,
      {
        auto: p.fold === true,
        folded: state.folded,
        expanded: state.expanded,
        keep: keepSet(sessionId),
      },
      (node) => node.preview
    );
    derived = { cards: cards, layout: Graph.layoutCards(cards, width) };
    return derived;
  }

  // ----------------------------------------------------------------------------------------------------------------
  // Edges: one SVG for every connector, re-rasterized only when the layout, the zoom or the theme changes.

  let edgeKey = "";
  let edgeImage = undefined;
  /** Returns `[#rrggbb, alpha]`. */
  function rgb(color) {
    const hex = theme.Resolve(color);
    const rgbPart = hex.slice(0, 7);
    let alpha = parseInt(hex.slice(7, 9), 16);
    if (Number.isNaN(alpha)) {
      alpha = 255;
    }
    return [rgbPart, (alpha / 255).toFixed(3)];
  }
  /** The dot grid over a `w` by `h` area, drawn behind the whole canvas (the host's world), as the original's grid. */
  let dotsKey = "";
  let dotsImage = undefined;
  function dotsBackdrop(w, h, key) {
    if (key === dotsKey && dotsImage) {
      return dotsImage;
    }
    const scale = Math.min(2, RASTER_MAX / Math.max(w, h, 1));
    const pw = Math.max(1, Math.ceil(w * scale));
    const ph = Math.max(1, Math.ceil(h * scale));
    const [dot, dotAlpha] = rgb("border-weak");
    const svg = [
      `<svg xmlns="http://www.w3.org/2000/svg" width="${pw}" height="${ph}" viewBox="0 0 ${w} ${h}">`,
      `<defs><pattern id="g" width="16" height="16" patternUnits="userSpaceOnUse"><circle cx="8" cy="8" r="0.8" fill="${dot}" fill-opacity="${dotAlpha}"/></pattern></defs>`,
      `<rect width="100%" height="100%" fill="url(#g)"/></svg>`,
    ].join("");
    const image = images.FromSvg(svg);
    if (dotsImage) {
      images.Release(dotsImage);
    }
    dotsImage = image;
    dotsKey = key;
    return image;
  }

  function edgesImage(layout, k, key, dots) {
    if (key === edgeKey && edgeImage) {
      return edgeImage;
    }
    const w = layout.width * k;
    const h = layout.height * k;
    const scale = Math.min(2, RASTER_MAX / Math.max(w, h, 1));
    const pw = Math.max(1, Math.ceil(w * scale));
    const ph = Math.max(1, Math.ceil(h * scale));
    const [line, lineAlpha] = rgb("border-strong");
    const [dot, dotAlpha] = rgb("border-weak");
    const solid = [];
    const dashed = [];
    for (const edge of layout.edges) {
      (edge.fold ? dashed : solid).push(`<path d="${edge.d}"/>`);
    }
    const svg = [
      `<svg xmlns="http://www.w3.org/2000/svg" width="${pw}" height="${ph}" viewBox="0 0 ${layout.width} ${layout.height}">`,
      dots
        ? `<defs><pattern id="g" width="16" height="16" patternUnits="userSpaceOnUse"><circle cx="8" cy="8" r="0.8" fill="${dot}" fill-opacity="${dotAlpha}"/></pattern></defs><rect width="100%" height="100%" fill="url(#g)"/>`
        : "",
      `<g fill="none" stroke="${line}" stroke-opacity="${lineAlpha}" stroke-width="1.4" stroke-linecap="round">`,
      solid.join(""),
      `</g><g fill="none" stroke="${line}" stroke-opacity="${lineAlpha}" stroke-width="1.4" stroke-dasharray="4 3">`,
      dashed.join(""),
      "</g></svg>",
    ].join("");
    const image = images.FromSvg(svg);
    if (edgeImage) {
      images.Release(edgeImage);
    }
    edgeImage = image;
    edgeKey = key;
    return image;
  }

  // ----------------------------------------------------------------------------------------------------------------
  // Graph cards.

  function agentCard(card, k, ox, oy, current) {
    const node = card.node;
    const cardState = Graph.stateOf(node.status);
    const isCurrent = node.id === current;
    const settled = cardState !== "running" && cardState !== "idle";
    const key = "card:" + node.id;
    const fs = (n) => Math.max(6, n * k);
    // The root is the main session; subagents need no role mark at all, so only main and side chat get one.
    const badges = [];
    if (node.role === "main") {
      badges.push(ui.icon("speech-bubble", { size: fs(11), color: "icon-weak", label: kindLabel(node), help: kindLabel(node) }));
    } else if (node.role === "side") {
      badges.push(ui.icon("fork", { size: fs(11), color: "icon-weak", label: kindLabel(node), help: kindLabel(node) }));
    }
    if (node.agent !== "") {
      badges.push(
        ui.text("{1}", { size: fs(9.5), color: "text-weak", truncate: true, help: node.agent }, node.agent)
      );
    }
    if (node.role === "subagent") {
      badges.push(
        ui.box({ px: 5 * k, radius: 4 * k, fill: "surface-2" }, [
          ui.text("{1}", { size: fs(9.5), color: "text-weak", noWrap: true }, T("mode.continuable")),
        ])
      );
    }
    const top = [
      ui.box({ w: "full", maxH: 36 * k, clip: true }, [
        ui.text("{1}", { size: fs(12), weight: "semibold", lineHeight: 18 * k, color: "text-strong", wrap: true, w: "full" }, node.title),
      ]),
    ];
    if (node.model !== "") {
      top.push(
        ui.row({ w: "full", h: 16 * k, gap: 5 * k, align: "center", clip: true }, [
          ui.text("{1}", { size: fs(9.5), color: "text-weaker", truncate: true, help: node.model }, node.model),
        ])
      );
    }
    const stats = nodeStats(node);
    if (stats !== "") {
      top.push(
        ui.box({ w: "full", h: 13 * k, clip: true }, [
          ui.text("{1}", { size: fs(10), lineHeight: 13 * k, color: "text-weak", mono: true, truncate: true, w: "full" }, stats),
        ])
      );
    }
    top.push(ui.row({ w: "full", h: 16 * k, gap: 5 * k, align: "center", clip: true }, badges));
    if (card.lines > 0) {
      top.push(
        ui.box(
          {
            w: "full",
            h: card.lines * Graph.TEXT_LINE * k + 2 * k,
            clip: true,
            radius: 3 * k,
          },
          [ui.text("{1}", { size: fs(10), lineHeight: Graph.TEXT_LINE * k, color: "text-weak", wrap: true, w: "full" }, node.preview)]
        )
      );
    }
    const bar = [stateMark(cardState, 7 * k)];
    if (node.activity === "" || cardState === "idle" || cardState === "error") {
      bar.push(ui.text("{1}", { size: fs(11), color: "text-base", noWrap: true }, stateWord(cardState)));
    }
    if (node.activity !== "") {
      bar.push(
        ui.box({ grow: 1, shrink: true, minW: 0, clip: true }, [
          ui.text("{1}", { size: fs(11), color: "text-weak", truncate: true }, node.activity),
        ])
      );
    } else {
      bar.push(ui.spacer());
    }
    if (node.role !== "main" && cardState !== "running" && !isCurrent) {
      bar.push(
        ui.box(
          {
            w: 18 * k,
            h: 18 * k,
            center: true,
            radius: 4 * k,
            hover: "surface-hover",
            help: T("fold.one"),
            label: T("fold.one"),
            onPress: () => {
              state.folded[node.id] = true;
              bump();
            },
          },
          [ui.icon("chevron-down", { size: fs(12), color: "icon-weak" })]
        )
      );
    }
    const help = node.preview !== "" ? node.preview : undefined;
    // The key sits on a keyed wrapper: the detail popover anchors to it, and the card is its only child.
    return ui.row({ key: key, pin: { left: ox + card.x * k, top: oy + card.y * k }, w: CARD_W * k, h: card.height * k }, [
      ui.col(
        defined({
          w: "full",
          h: "full",
          fill: isCurrent ? "surface-selected" : "surface-1",
          hover: "surface-hover",
          border: isCurrent || node.role === "main" ? "accent" : cardState === "error" ? "status-danger" : "border-weak",
          radius: 8 * k,
          shadow: isCurrent ? "raised" : undefined,
          opacity: settled && !isCurrent ? 0.86 : 1,
          clip: true,
          role: "button",
          label: node.title,
          onPress: () => {
            deps.openDetail(node.id, key);
          },
        }),
        [
          ui.col({ w: "full", grow: 1, px: 8 * k, pt: 6 * k, gap: 1 * k, clip: true }, top),
          ui.divider(),
          ui.row(defined({ w: "full", h: 26 * k, px: 8 * k, gap: 5 * k, align: "center", help: help }), bar),
        ]
      ),
    ]);
  }

  function foldCard(card, k, ox, oy) {
    const fold = card.fold;
    const fs = (n) => Math.max(6, n * k);
    let names = fold.previews.join(" / ");
    if (fold.memberIds.length > fold.previews.length) {
      names += ` +${fold.memberIds.length - fold.previews.length}`;
    }
    const bar = [
      ui.icon("checklist", { size: fs(12), color: "icon-weak" }),
      ui.text("{1}", { size: fs(11), color: "text-weak" }, T("fold.open")),
      ui.spacer(),
    ];
    if (fold.errorCount > 0) {
      bar.push(ui.text("{1}", { size: fs(11), color: "status-danger" }, T("fold.errors", { count: fold.errorCount })));
    }
    return ui.col(
      {
        key: card.id,
        pin: { left: ox + card.x * k, top: oy + card.y * k },
        w: CARD_W * k,
        h: card.height * k,
        fill: "bg-weak",
        hover: "surface-hover",
        border: "border-base",
        radius: 8 * k,
        clip: true,
        role: "button",
        label: T("fold.expand"),
        onPress: () => {
          state.expanded[card.id] = true;
          for (const id of fold.memberIds) {
            delete state.folded[id];
          }
          bump();
        },
      },
      [
        ui.col({ w: "full", grow: 1, px: 8 * k, pt: 6 * k, gap: 2 * k, clip: true }, [
          ui.row({ h: 16 * k, gap: 4 * k, align: "center" }, [
            ui.icon("check-small", { size: fs(12), color: "status-success" }),
            ui.text("{1}", { size: fs(10), weight: "medium", color: "text-weak" }, T("fold.completed", { count: fold.count })),
          ]),
          ui.text("{1}", { size: fs(12), color: "text-base", truncate: true }, names),
        ]),
        ui.divider(),
        ui.row({ w: "full", h: 26 * k, px: 8 * k, gap: 5 * k, align: "center" }, bar),
      ]
    );
  }

  function zoomFor(layout, viewW, viewH, rootId) {
    if (rootId !== state.rootId) {
      state.rootId = rootId;
      state.touched = false;
      state.k = undefined;
      state.bx = undefined;
      state.by = undefined;
      state.drag = undefined;
    }
    const fit = Graph.fitView(layout, { width: viewW, height: viewH });
    if (!state.touched && prefs().autofit !== false) {
      return fit;
    }
    if (state.k === undefined) {
      state.k = fit;
    }
    return state.k;
  }

  /**
   * The host's camera (`ui.canvas`, the fork's Rune): the world is laid out in points at zoom 1, and the host pans
   * and zooms it by drag, wheel and pinch, with its own zoom cluster. Without it, the scroll view below.
   */
  function canvasBody(tree, props, layout, viewW, viewH) {
    // The world is wider than the graph by a viewport's worth, so the dot grid fills the panel at the zoom-out
    // limit; the graph sits centred in it (ox, oy), and the camera centres the world.
    const marginX = Math.max(viewW, layout.width) / 2 + 96;
    const marginY = Math.max(viewH, layout.height) / 2 + 96;
    const worldW = layout.width + 2 * marginX;
    const worldH = layout.height + 2 * marginY;
    const ox = marginX;
    const oy = marginY;
    const children = [];
    const scheme = theme.IsDark() ? "d" : "l";
    const grid = dotsBackdrop(worldW, worldH, `${worldW}:${worldH}:${scheme}:${theme.Current().id}`);
    if (grid) {
      children.push(ui.image({ image: grid, pin: { left: 0, top: 0 }, w: worldW, h: worldH, fit: "fill" }));
    }
    const image = edgesImage(layout, 1, `${derivedKey}:1:${scheme}:${theme.Current().id}:n`, false);
    if (image) {
      children.push(ui.image({ image: image, pin: { left: ox, top: oy }, w: layout.width, h: layout.height, fit: "fill" }));
    }
    for (const card of layout.cards) {
      if (card.kind === "fold") {
        children.push(foldCard(card, 1, ox, oy));
      } else {
        children.push(agentCard(card, 1, ox, oy, props.sessionId));
      }
    }
    return ui.canvas(
      {
        key: `canvas:${props.sessionId}`,
        w: "full",
        grow: 1,
        minH: 0,
        contentW: worldW,
        contentH: worldH,
        fitZoom: Graph.fitView(layout, { width: viewW, height: viewH }),
        autofit: prefs().autofit !== false,
        resetKey: tree.id,
        controls: true,
      },
      children
    );
  }

  // ----------------------------------------------------------------------------------------------------------------
  // The plugin's own camera (official host): screen = (bx, by) + k * world.

  // Ported from the retired Luau tree (2026-12-08): keep a margin of the graph
  // on screen so a drag or zoom can never pan the whole world out of the viewport.
  const PAN_KEEP = 72;

  function clampCamera(bx, by, k, lw, lh, vw, vh) {
    const w = lw * k;
    const h = lh * k;
    return [Math.min(vw - PAN_KEEP, Math.max(PAN_KEEP - w, bx)), Math.min(vh - PAN_KEEP, Math.max(PAN_KEEP - h, by))];
  }

  function keepInView(bx, by, k) {
    const shown = state.shown;
    if (!shown || shown.lw === undefined) {
      return [bx, by];
    }
    return clampCamera(bx, by, k, shown.lw, shown.lh, shown.w, shown.h);
  }

  /** Freezes the camera where it is drawn, so autofit stops following once the reader moves it. */
  function holdCamera() {
    const shown = state.shown;
    state.k = shown.k;
    state.bx = shown.bx;
    state.by = shown.by;
    state.touched = true;
  }

  /** Zooms by `factor` keeping the world point under (px, py) in place. */
  function zoomAt(factor, px, py) {
    holdCamera();
    const k = state.k;
    const nextK = Math.min(Math.max(k * factor, ZOOM_MIN), ZOOM_MAX);
    if (nextK === k) {
      return;
    }
    const wx = (px - state.bx) / k;
    const wy = (py - state.by) / k;
    state.k = nextK;
    [state.bx, state.by] = keepInView(px - wx * nextK, py - wy * nextK, nextK);
    bump();
  }

  function onPointerDown(event) {
    if (!isTable(event) || (event.button !== "left" && event.button !== "middle")) {
      return;
    }
    holdCamera();
    state.drag = { x: event.x, y: event.y, bx: state.bx, by: state.by };
  }
  function onPointerMove(event) {
    const drag = state.drag;
    if (!drag || !isTable(event)) {
      return;
    }
    // A release outside the panel never reaches onPointerUp: no button down means the drag is over.
    if (typeof event.buttons === "number" && (event.buttons & 5) === 0) {
      state.drag = undefined;
      return;
    }
    [state.bx, state.by] = keepInView(drag.bx + (event.x - drag.x), drag.by + (event.y - drag.y), state.k);
    bump();
  }
  function onPointerUp() {
    state.drag = undefined;
  }
  function onScroll(event) {
    if (!isTable(event)) {
      return;
    }
    const dx = Number(event.dx) || 0;
    const dy = Number(event.dy) || 0;
    // The host reports a wheel turned towards the reader (scroll down) as a negative dy: the content follows it up.
    // The official host keeps Ctrl + wheel for itself; Alt + wheel zooms there.
    if (event.ctrl || event.mod || event.alt) {
      zoomAt(Math.exp(dy * WHEEL_ZOOM), Number(event.x) || state.shown.w / 2, Number(event.y) || state.shown.h / 2);
      return;
    }
    holdCamera();
    // Shift turns a mouse wheel's vertical turn into a horizontal pan.
    if (event.shift && dx === 0) {
      state.bx += dy;
    } else {
      state.bx += dx;
      state.by += dy;
    }
    [state.bx, state.by] = keepInView(state.bx, state.by, state.k);
    bump();
  }

  /** The graph under the plugin's camera: a surface behind the cards takes drags and the wheel. */
  function surfaceBody(layout, props, viewW, viewH, k) {
    const cw = layout.width * k;
    const ch = layout.height * k;
    let bx = state.bx;
    let by = state.by;
    if (!state.touched || bx === undefined || by === undefined) {
      bx = (viewW - cw) / 2;
      by = Math.max(12, (viewH - ch) / 2);
    }
    state.shown = { k: k, bx: bx, by: by, w: viewW, h: viewH, lw: layout.width, lh: layout.height };
    const scheme = theme.IsDark() ? "d" : "l";
    const children = [];
    // The dot grid is one viewport (plus a cell) wide and slides by the pan modulo a cell, so it never re-rasterizes.
    const gw = Math.ceil(viewW + 2 * GRID);
    const gh = Math.ceil(viewH + 2 * GRID);
    const grid = dotsBackdrop(gw, gh, `${gw}:${gh}:${scheme}:${theme.Current().id}`);
    if (grid) {
      const gx = (((bx % GRID) + GRID) % GRID) - GRID;
      const gy = (((by % GRID) + GRID) % GRID) - GRID;
      children.push(ui.image({ image: grid, pin: { left: gx, top: gy }, w: gw, h: gh, fit: "fill" }));
    }
    const image = edgesImage(layout, k, `${derivedKey}:${k}:${scheme}:${theme.Current().id}:n`, false);
    if (image) {
      children.push(ui.image({ image: image, pin: { left: bx, top: by }, w: cw, h: ch, fit: "fill" }));
    }
    children.push(
      ui.surface({
        key: "camera",
        pin: { left: 0, top: 0 },
        w: viewW,
        h: viewH,
        onPointerDown: onPointerDown,
        onPointerMove: onPointerMove,
        onPointerUp: onPointerUp,
        onScroll: onScroll,
      })
    );
    for (const card of layout.cards) {
      if (card.kind === "fold") {
        children.push(foldCard(card, k, bx, by));
      } else {
        children.push(agentCard(card, k, bx, by, props.sessionId));
      }
    }
    return ui.box({ w: "full", grow: 1, minH: 0, clip: true, key: "canvas" }, children);
  }

  /** Returns `[body, k]` (`k` is undefined under the host camera). */
  function graphBody(tree, props) {
    const viewW = props.width;
    const viewH = Math.max(120, props.height - HEADER_H);
    const d = derive(tree, props.sessionId, viewW);
    const layout = d.layout;
    if (USE_HOST_CAMERA && hasCanvas) {
      return [canvasBody(tree, props, layout, viewW, viewH), undefined];
    }
    if (hasSurface) {
      const kk = zoomFor(layout, viewW, viewH, tree.id);
      return [surfaceBody(layout, props, viewW, viewH, kk), kk];
    }
    const k = zoomFor(layout, viewW, viewH, tree.id);
    const cw = layout.width * k;
    const ch = layout.height * k;
    const ox = Math.max(0, (viewW - cw) / 2);
    const oy = Math.max(12, (viewH - ch) / 2);
    const children = [];
    const scheme = theme.IsDark() ? "d" : "l";
    const image = edgesImage(layout, k, `${derivedKey}:${k}:${scheme}:${theme.Current().id}:n`, false);
    if (image) {
      children.push(ui.image({ image: image, pin: { left: ox, top: oy }, w: cw, h: ch, fit: "fill" }));
    }
    for (const card of layout.cards) {
      if (card.kind === "fold") {
        children.push(foldCard(card, k, ox, oy));
      } else {
        children.push(agentCard(card, k, ox, oy, props.sessionId));
      }
    }
    // The dot grid covers the whole scroll area, behind the graph, so the panel's back is dotted too.
    const boxW = Math.max(viewW - 2, cw + 2 * ox);
    const boxH = Math.max(viewH - 2, ch + oy + 12);
    const grid = dotsBackdrop(boxW, boxH, `${boxW}:${boxH}:${scheme}:${theme.Current().id}`);
    if (grid) {
      children.unshift(ui.image({ image: grid, pin: { left: 0, top: 0 }, w: boxW, h: boxH, fit: "fill" }));
    }
    const body = [ui.box({ w: boxW, h: boxH }, children)];
    return [ui.box({ w: "full", grow: 1, minH: 0, scrollX: true, scrollY: true, clip: true, key: "canvas" }, body), k];
  }

  // ----------------------------------------------------------------------------------------------------------------
  // Tree view.

  function treeBody(tree, props) {
    const rows = [];
    function walk(node, depth) {
      rows.push({ node: node, depth: depth });
      if (node.children.length > 0 && !state.closed[node.id]) {
        for (const child of node.children) {
          walk(child, depth + 1);
        }
      }
    }
    walk(tree, 0);
    const current = props.sessionId;
    const nodes = ui.each(
      rows,
      (row) => "row:" + row.node.id,
      (row) => {
        const n = row.node;
        return `${n.status}|${n.title}|${n.model}|${n.activity}|${row.depth}|${state.closed[n.id] ? 1 : 0}|${n.id === current ? 1 : 0}|${n.children.length}|${n.prompt !== "" ? 1 : 0}|${i18n.Locale().id}|${nodeStats(n)}`;
      },
      (row) => {
        const node = row.node;
        const cardState = Graph.stateOf(node.status);
        const key = "row:" + node.id;
        const open = !state.closed[node.id];
        const cells = [
          stateMark(cardState, 7),
          ui.box({ grow: 1, shrink: true, minW: 0, clip: true }, [
            ui.text("{1}", { size: 13, color: "text-strong", truncate: true }, node.title),
          ]),
          ui.box({ shrink: true, minW: 0, maxW: 180, clip: true }, [
            ui.text("{1}", META, node.activity !== "" ? node.activity : stateWord(cardState)),
          ]),
        ];
        if (node.model !== "") {
          cells.splice(
            2,
            0,
            ui.box({ shrink: true, minW: 0, maxW: 120, clip: true }, [
              ui.text("{1}", { size: 11, color: "text-weaker", truncate: true, help: node.model }, node.model),
            ])
          );
        }
        const stats = nodeStats(node);
        if (stats !== "") {
          cells.push(
            ui.box({ shrink: true, minW: 0, maxW: 150, clip: true }, [
              ui.text("{1}", { size: 11, color: "text-weak", mono: true, truncate: true }, stats),
            ])
          );
        }
        if (node.prompt !== "") {
          cells.push(
            ui.box(
              {
                w: 22,
                h: 22,
                center: true,
                radius: 4,
                hover: "surface-hover",
                revealOnHover: true,
                help: T("prompt.show"),
                label: T("prompt.show"),
                onPress: () => {
                  deps.openPrompt(node.id);
                },
              },
              [ui.icon("speech-bubble", { size: 14, color: "icon-weak" })]
            )
          );
        }
        if (node.children.length > 0) {
          cells.push(
            ui.iconButton({
              icon: open ? "chevron-down" : "chevron-right",
              size: "small",
              variant: "ghost",
              label: open ? T("collapse") : T("expand"),
              help: open ? T("collapse") : T("expand"),
              onPress: () => {
                if (open) {
                  state.closed[node.id] = true;
                } else {
                  delete state.closed[node.id];
                }
                bump();
              },
            })
          );
        } else {
          cells.push(ui.box({ w: 24 }));
        }
        return ui.row(
          TREE_ROW,
          {
            key: key,
            pl: 10 + row.depth * 18,
            selected: node.id === current,
            role: "button",
            label: node.title,
            onPress: () => {
              deps.openDetail(node.id, key);
            },
          },
          cells
        );
      }
    );
    return ui.col({ w: "full", grow: 1, minH: 0, scrollY: true, px: 6, py: 6, gap: 1, key: "tree" }, nodes);
  }

  // ----------------------------------------------------------------------------------------------------------------
  // Header and panel.

  function header(tree, mode, k) {
    const stats = family.stats;
    const title = [
      ui.icon("checklist", { size: 16, color: "icon-base" }),
      ui.text("{1}", { size: 13, weight: "semibold", color: "text-strong", noWrap: true }, T("panel.title")),
    ];
    if (tree && tree.title !== "") {
      title.push(ui.text("·", { color: "text-weaker" }));
      title.push(
        ui.box({ grow: 1, shrink: true, minW: 0, clip: true, help: tree.title }, [
          ui.text("{1}", { size: 13, color: "text-base", truncate: true }, tree.title),
        ])
      );
    } else {
      title.push(ui.spacer());
    }
    if (stats && stats.sessions > 0) {
      let count = T("subagents", { count: stats.sessions });
      if (stats.running > 0) {
        count += " · " + T("count.running", { count: stats.running });
      }
      title.push(ui.text("{1}", { size: 12, color: "text-weak", noWrap: true }, count));
    }
    if (family.loading) {
      title.push(ui.box({ w: 28, h: 28, center: true }, [ui.loader({ size: 14 })]));
    } else {
      title.push(
        ui.iconButton({
          icon: "outline-rotate-clockwise",
          variant: "ghost",
          label: T("refresh"),
          help: T("refresh"),
          onPress: () => {
            family.refresh();
          },
        })
      );
    }

    const foldOn = prefs().fold === true;
    const controls = [
      ui.segmented({
        key: "mode",
        value: mode,
        items: [
          { id: "graph", icon: "branch", label: T("mode.graph") },
          { id: "tree", icon: "bullet-list", label: T("mode.tree") },
        ],
        onChange: (event) => {
          if (event.value === "graph" || event.value === "tree") {
            setPref("mode", event.value);
          }
        },
      }),
      ui.text("{1}", { size: 12, color: "text-weak", noWrap: true }, mode === "graph" ? T("mode.graph") : T("mode.tree")),
      ui.spacer(),
      ui.iconButton({
        icon: "checklist",
        variant: "ghost",
        pressed: foldOn,
        label: foldOn ? T("fold.unfoldAll") : T("fold.all"),
        help: foldOn ? T("fold.unfoldAll") : T("fold.all"),
        onPress: () => {
          const nextValue = !foldOn;
          if (!nextValue) {
            clearObject(state.folded);
          }
          clearObject(state.expanded);
          setPref("fold", nextValue);
          bump();
        },
      }),
    ];
    if (mode === "graph" && k !== undefined) {
      const zoom = (factor) => {
        if (hasSurface && !hasCanvas) {
          // Around the middle of the view, as the host camera's cluster does.
          zoomAt(factor, state.shown.w / 2, state.shown.h / 2);
          return;
        }
        state.k = Math.min(Math.max(k * factor, ZOOM_MIN), ZOOM_MAX);
        state.touched = true;
        bump();
      };
      controls.push(
        ui.iconButton({
          icon: "outline-magnifier-minus",
          variant: "ghost",
          label: T("zoom.out"),
          help: T("zoom.out"),
          disabled: k <= ZOOM_MIN + 0.001,
          onPress: () => {
            zoom(1 / 1.2);
          },
        })
      );
      controls.push(ui.box({ w: 40, center: true }, [ui.text("{1}%", { size: 12, color: "text-weak", tabular: true }, Math.floor(k * 100 + 0.5))]));
      controls.push(
        ui.iconButton({
          icon: "outline-magnifier-plus",
          variant: "ghost",
          label: T("zoom.in"),
          help: T("zoom.in"),
          disabled: k >= ZOOM_MAX - 0.001,
          onPress: () => {
            zoom(1.2);
          },
        })
      );
      controls.push(
        ui.iconButton({
          icon: "outline-maximize",
          variant: "ghost",
          label: T("fit"),
          help: T("fit"),
          onPress: () => {
            state.touched = false;
            state.k = undefined;
            state.bx = undefined;
            state.by = undefined;
            bump();
          },
        })
      );
    }
    return ui.col({ w: "full", h: HEADER_H - 1 }, [ui.row(HEADER_ROW, title), ui.row(HEADER_ROW, controls)]);
  }

  api.panel = function (view, props) {
    family.ensure(props.sessionId);
    family.ensurePolling();
    const version = [
      family.changed.Version(),
      deps.uiChanged.Version(),
      deps.prefs.Version(),
      Math.floor(props.width),
      Math.floor(props.height),
      props.sessionId,
    ].join(":");
    return view.Memo("panel", version, () => {
      const tree = family.getTree();
      const mode = prefs().mode === "tree" ? "tree" : "graph";
      let body;
      let k;
      if (family.failed && !tree) {
        body = ui.col({ w: "full", grow: 1, center: true, gap: 8 }, [
          ui.text("{1}", { color: "text-weak" }, T("error.body")),
          ui.button({
            text: T("retry"),
            icon: "outline-rotate-clockwise",
            size: "small",
            onPress: () => {
              family.refresh();
            },
          }),
        ]);
      } else if (!tree) {
        body = ui.col({ w: "full", grow: 1, center: true }, [ui.shimmer(T("loading.title"), { color: "text-weak" })]);
      } else if (mode === "graph") {
        [body, k] = graphBody(tree, props);
      } else {
        body = treeBody(tree, props);
      }
      const children = [header(tree, mode, k), ui.divider()];
      if (family.failed && tree) {
        children.push(
          ui.row({ w: "full", px: 10, py: 6, gap: 8, align: "center", fill: "status-danger-bg" }, [
            ui.box({ grow: 1, shrink: true, minW: 0 }, [ui.text("{1}", { size: 12, color: "text-base" }, T("error.body"))]),
            ui.button({
              text: T("retry"),
              size: "small",
              variant: "neutral",
              onPress: () => {
                family.refresh();
              },
            }),
          ])
        );
      }
      children.push(body);
      return ui.col({ w: "full", h: "full" }, children);
    });
  };

  // ----------------------------------------------------------------------------------------------------------------
  // Node detail popover and prompt dialog.

  const GRID_LABEL = Object.freeze({ size: 12, color: "text-weak", w: 72 });
  const GRID_VALUE = Object.freeze({ size: 12, color: "text-base", truncate: true });
  function gridRow(label, value) {
    return ui.row({ w: "full", gap: 8, align: "center", h: 20 }, [
      ui.text("{1}", GRID_LABEL, label),
      typeof value === "string" ? ui.box({ grow: 1, shrink: true, minW: 0, clip: true }, [ui.text("{1}", GRID_VALUE, value)]) : value,
    ]);
  }

  api.detail = function (view, props) {
    const data = props.data ?? {};
    const id = data.id;
    const node = typeof id === "string" ? Model.find(family.getTree(), id) : undefined;
    if (!node) {
      return ui.col({ pad: 12 }, [ui.text("{1}", { color: "text-weak" }, T("loading.title"))]);
    }
    const cardState = Graph.stateOf(node.status);
    const rows = [
      ui.text("{1}", { size: 11, weight: "medium", color: "text-weaker" }, T("detail.title")),
      ui.row({ w: "full", gap: 6, align: "center" }, [
        ui.icon(node.role === "main" ? "speech-bubble" : "checklist", { size: 14, color: "icon-base" }),
        ui.box({ grow: 1, shrink: true, minW: 0 }, [
          ui.text("{1}", { size: 13, weight: "semibold", color: "text-strong", wrap: true, w: "full" }, node.title),
        ]),
      ]),
    ];
    if (node.activity !== "") {
      rows.push(ui.text("{1}", { size: 12, color: "text-interactive", wrap: true, w: "full" }, node.activity));
    }
    if (node.preview !== "") {
      rows.push(ui.box({ w: "full", maxH: 64, clip: true }, [ui.text("{1}", { size: 12, color: "text-weak", wrap: true, w: "full" }, node.preview)]));
    }
    rows.push(ui.divider());
    rows.push(gridRow(T("detail.state"), ui.row({ gap: 6, align: "center" }, [stateMark(cardState, 7), ui.text("{1}", GRID_VALUE, stateWord(cardState))])));
    rows.push(gridRow(T("detail.mode"), node.role === "subagent" ? T("mode.continuable") : kindLabel(node)));
    if (node.role !== "main") {
      rows.push(gridRow(T("detail.agent"), node.agent));
    }
    if (node.model !== "") {
      rows.push(gridRow(T("detail.model"), node.model));
    }
    const total = tokenTotal(node);
    if (total > 0) {
      rows.push(gridRow(T("detail.tokens"), Text.tokens(total)));
    }
    if (node.startedAt > 0) {
      const elapsed = (node.endedAt ?? system.Now()) - node.startedAt;
      if (elapsed > 0) {
        rows.push(gridRow(T("detail.duration"), Text.duration(elapsed)));
      }
    }
    if (data.unreachable) {
      rows.push(ui.text("{1}", { size: 11, color: "text-weaker", wrap: true }, T("detail.notInTab")));
    }
    const actions = [];
    actions.push(
      ui.button({
        text: T("detail.open"),
        icon: "outline-arrow-up-right",
        size: "small",
        variant: "contrast",
        // A child or side chat opens in the side chat plugin's transcript panel; a session that
        // is neither routed nor open as a tab and has no panel says so above and stays disabled.
        disabled: data.unreachable === true,
        onPress: () => {
          deps.openTranscript(node.id, node.role);
        },
      })
    );
    if (node.prompt !== "") {
      actions.push(
        ui.button({
          text: T("prompt.show"),
          icon: "speech-bubble",
          size: "small",
          variant: "neutral",
          onPress: () => {
            deps.openPrompt(node.id);
          },
        })
      );
    }
    actions.push(
      ui.button({
        text: T("detail.copy"),
        icon: "outline-copy",
        size: "small",
        variant: "ghost",
        onPress: () => {
          system.CopyText(node.id);
          toast.Success(T("detail.copied"), node.id);
        },
      })
    );
    rows.push(ui.row({ w: "full", gap: 6, pt: 4, wrap: true }, actions));
    const content = ui.col({ w: "full", pad: 12, gap: 6, maxH: 520, scrollY: true }, rows);
    // Fork: the host draws the popover card and material; official host: this plugin's own frame, as Pond does.
    if (deps.chrome) {
      return ui.col({ key: "detail", w: 300, maxH: 520, clip: true }, [content]);
    }
    return ui.frame({ key: "detail", w: 300, maxH: 520, fill: "surface-1", radius: 12, border: "border-weak", shadow: "floating", clip: true }, [content]);
  };

  api.prompt = function (view, props) {
    const data = props.data ?? {};
    const id = data.id;
    const node = typeof id === "string" ? Model.find(family.getTree(), id) : undefined;
    const prompt = typeof id === "string" ? family.prompts[id] : undefined;
    const title = node ? node.title : T("prompt.title");
    let body;
    if (prompt === undefined || prompt === null) {
      body = ui.shimmer(T("loading.title"), { color: "text-weak" });
    } else if (prompt === "") {
      body = ui.text("{1}", { color: "text-weak" }, T("prompt.none"));
    } else {
      body = ui.markdown({ source: prompt, selectable: true, size: 13 });
    }
    return ui.col({ w: "full", h: "full" }, [
      ui.dialogHeader(defined({ title: title, description: node ? `${T("prompt.title")} · ${node.agent}` : undefined })),
      ui.col({ w: "full", grow: 1, shrink: true, minH: 0, scrollY: true, px: 20, pb: 20, pt: 4 }, [body]),
    ]);
  };

  return api;
};

module.exports = View;
