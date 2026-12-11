// Card graph layout: a port of graph.ts. 190-pt cards in a top-down tidy tree, wide fan-outs wrapped into bands of
// 2-4 columns to fit the panel, settled branches folded into one aggregate card.

const Text = require("./text");

const Graph = {};

Graph.CARD_W = 190;
Graph.GAP_X = 28;
Graph.GAP_Y = 53;
Graph.PAD = 16;
Graph.FIT_MIN = 0.78;
/** border 2 + top padding 6 + two title lines 36 + model row 16 + stats line 13 + badge row 16 + bottom padding 5 + bar 26 */
Graph.CARD_BASE = 120;
Graph.FOLD_H = 73;
const TEXT_LINE = 13;
Graph.TEXT_LINE = TEXT_LINE;

const CARD_W = Graph.CARD_W;
const GAP_X = Graph.GAP_X;
const GAP_Y = Graph.GAP_Y;
const PAD = Graph.PAD;
const FIT_MIN = Graph.FIT_MIN;

/** CardState: "running" | "done" | "error" | "stopped" | "idle" */
Graph.stateOf = function stateOf(status) {
  if (status === "running") {
    return "running";
  } else if (status === "failed") {
    return "error";
  } else if (status === "interrupted") {
    return "stopped";
  } else if (status === "succeeded") {
    return "done";
  }
  return "idle";
};

/**
 * FoldInfo: { count, errorCount, previews: string[], memberIds: string[] }
 * Card: { id, kind: "agent"|"fold", node?, fold?, parentID?, depth, lines, height, children: Card[], x, y, span }
 */

/** Preview lines a card reserves: CJK counts 10 units, everything else 5.5, against the inner width; 0-3. */
Graph.textLines = function textLines(text, width) {
  if (typeof text !== "string" || text === "") {
    return 0;
  }
  const w = width ?? CARD_W;
  let units = 0;
  for (const ch of text) {
    units += Text.isWide(ch.codePointAt(0)) ? 10 : 5.5;
  }
  return Math.min(3, Math.max(1, Math.ceil((units * 0.9) / (w - 18))));
};

Graph.cardHeight = function cardHeight(lines) {
  return Graph.CARD_BASE + (lines > 0 ? 2 + lines * TEXT_LINE : 0);
};

/** FoldOptions: { auto: boolean, folded: {[id]: true}, expanded: {[id]: true}, keep: {[id]: true} } */

function settledTree(node) {
  if (node.status === "running") {
    return false;
  }
  for (const child of node.children) {
    if (!settledTree(child)) {
      return false;
    }
  }
  return true;
}

function agentsIn(node, out) {
  out.push(node);
  for (const child of node.children) {
    agentsIn(child, out);
  }
}

Graph.foldID = function foldID(parentID) {
  return "fold:" + parentID;
};

/**
 * The visible card tree: agents, and per parent at most one fold card holding its settled branches.
 * `textOf(node)` is the text the card shows under its title (sizes the card).
 */
Graph.buildCards = function buildCards(root, options, textOf) {
  function convert(node, depth, parentID) {
    const group = Graph.foldID(node.id);
    const foldable = (child) => settledTree(child) && !options.keep[child.id];
    const manual = [];
    const auto = [];
    for (const child of node.children) {
      if (options.folded[child.id] && foldable(child)) {
        manual.push(child);
      }
    }
    if (options.auto && !options.expanded[group]) {
      for (const child of node.children) {
        if (foldable(child) && !options.folded[child.id]) {
          auto.push(child);
        }
      }
    }
    // Folding a lone settled card into "1 completed" hides it for nothing; auto-fold needs two.
    const members = [...manual];
    if (auto.length + manual.length >= 2) {
      for (const child of auto) {
        members.push(child);
      }
    }
    const memberSet = {};
    for (const member of members) {
      memberSet[member.id] = true;
    }
    const children = [];
    for (const child of node.children) {
      if (!memberSet[child.id]) {
        children.push(convert(child, depth + 1, node.id));
      }
    }
    if (members.length > 0) {
      const swallowed = [];
      for (const member of members) {
        agentsIn(member, swallowed);
      }
      let errors = 0;
      for (const member of swallowed) {
        if (member.status === "failed") {
          errors += 1;
        }
      }
      const previews = [];
      const ids = [];
      members.forEach((member, i) => {
        if (i < 2) {
          previews.push(member.title);
        }
        ids.push(member.id);
      });
      children.push({
        id: group,
        kind: "fold",
        fold: { count: swallowed.length, errorCount: errors, previews: previews, memberIds: ids },
        parentID: node.id,
        depth: depth + 1,
        lines: 0,
        height: Graph.FOLD_H,
        children: [],
        x: 0,
        y: 0,
        span: CARD_W,
      });
    }
    const lines = Graph.textLines(textOf ? textOf(node) : node.preview);
    return {
      id: node.id,
      kind: "agent",
      node: node,
      parentID: parentID,
      depth: depth,
      lines: lines,
      height: Graph.cardHeight(lines),
      children: children,
      x: 0,
      y: 0,
      span: CARD_W,
    };
  }
  return convert(root, 0, undefined);
};

/**
 * Edge: { from, to, fold: boolean, d: string }
 * CardLayout: { cards: Card[], edges: Edge[], width, height, cols }
 */

/** Columns a band may hold at this width: 2 at 360 pt, 4 at 720 pt. */
Graph.bandColsFor = function bandColsFor(width) {
  return Math.min(4, Math.max(1, Math.floor((width / FIT_MIN - 32 + GAP_X) / (CARD_W + GAP_X))));
};

function chunk(items, size) {
  const out = [];
  for (let i = 0; i < items.length; i += size) {
    out.push(items.slice(i, i + size));
  }
  return out;
}

// `string.format("%.2f")` without trailing zeros or a trailing dot.
function num(n) {
  return n.toFixed(2).replace(/0+$/, "").replace(/\.$/, "");
}

/** Parent -> child edge: a short stub out of the parent's bottom centre, a cubic curve, a stub into the child's top. */
Graph.edgePath = function edgePath(x1, y1, x2, y2) {
  const span = Math.max(1, y2 - y1);
  const stub = Math.min(8, span / 3);
  const dy = Math.max(16, (span - 2 * stub) / 2);
  return `M ${num(x1)} ${num(y1)} L ${num(x1)} ${num(y1 + stub)} C ${num(x1)} ${num(y1 + stub + dy)}, ${num(x2)} ${num(
    y2 - stub - dy
  )}, ${num(x2)} ${num(y2 - stub)} L ${num(x2)} ${num(y2)}`;
};

function cloneTree(card) {
  const copy = Object.assign({}, card);
  copy.children = card.children.map(cloneTree);
  return copy;
}

function bandWidth(band) {
  let total = 0;
  for (const child of band) {
    total += child.span;
  }
  return total + GAP_X * (band.length - 1);
}

function run(source, cols) {
  const root = cloneTree(source);
  function measure(card) {
    for (const child of card.children) {
      measure(child);
    }
    let span = CARD_W;
    for (const band of chunk(card.children, cols)) {
      span = Math.max(span, bandWidth(band));
    }
    card.span = span;
  }
  measure(root);

  const cards = [];
  const rows = new Map();
  function place(card, left, row) {
    card.x = left + (card.span - CARD_W) / 2;
    rows.set(card, row);
    cards.push(card);
    let nextRow = row + 1;
    let deepest = row;
    for (const band of chunk(card.children, cols)) {
      const width = bandWidth(band);
      let cursor = left + (card.span - width) / 2;
      let bandDeepest = nextRow;
      for (const child of band) {
        bandDeepest = Math.max(bandDeepest, place(child, cursor, nextRow));
        cursor += child.span + GAP_X;
      }
      deepest = Math.max(deepest, bandDeepest);
      nextRow = bandDeepest + 1;
    }
    return deepest;
  }
  place(root, PAD, 0);

  // Every row on one grid, sized by the tallest card.
  let tallest = 0;
  for (const card of cards) {
    tallest = Math.max(tallest, card.height);
  }
  const stride = tallest + GAP_Y;
  for (const card of cards) {
    card.y = PAD + rows.get(card) * stride;
  }

  const byID = {};
  for (const card of cards) {
    byID[card.id] = card;
  }
  const edges = [];
  let width = 0;
  let height = 0;
  for (const card of cards) {
    width = Math.max(width, card.x + CARD_W);
    height = Math.max(height, card.y + card.height);
    const parent = card.parentID !== undefined ? byID[card.parentID] : undefined;
    if (parent) {
      edges.push({
        from: parent.id,
        to: card.id,
        fold: card.kind === "fold",
        d: Graph.edgePath(parent.x + CARD_W / 2, parent.y + parent.height, card.x + CARD_W / 2, card.y),
      });
    }
  }
  return { cards: cards, edges: edges, cols: cols, width: width + PAD, height: height + PAD };
}

/** The widest band count that still fits the panel at a readable scale (>= 0.78), then with 20% slack, then one column. */
Graph.layoutCards = function layoutCards(root, viewWidth) {
  const room = (viewWidth - 24) / FIT_MIN;
  const widest = Graph.bandColsFor(viewWidth);
  for (const slack of [1, 1.2]) {
    for (let cols = widest; cols >= 2; cols--) {
      const layout = run(root, cols);
      if (layout.width <= room * slack) {
        return layout;
      }
    }
  }
  return run(root, 1);
};

/** Auto-fit: fill the panel up to 1.3x, never under the readable 0.78 (0.4 in a short pane). */
Graph.fitView = function fitView(content, view) {
  const innerW = Math.max(1, content.width - 2 * PAD);
  const innerH = Math.max(1, content.height - 2 * PAD);
  const floor = view.height < 260 ? 0.4 : FIT_MIN;
  return Math.max(floor, Math.min((view.width - 48) / innerW, (view.height - 48) / innerH, 1.3));
};

module.exports = Graph;
