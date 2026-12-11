// Task tree, statuses and stats: a port of model.ts.
// Session infos are the server's JSON (`/api/session`): { id, parentID?, title?, agent?, outcome?, tokens?, time, metadata? }.

const Text = require("./text");

/**
 * TaskNode: { id, role: "main"|"subagent"|"side", preview, activity, tokens?, startedAt, endedAt?, parentID?, title,
 *   summary, prompt, agent, model, status: "running"|"succeeded"|"failed"|"interrupted"|"idle", createdAt, children }
 * TaskStats: { sessions, completed, running, failed, interrupted }
 */

const Model = {};

function isTable(value) {
  return typeof value === "object" && value !== null;
}

// Lua's `string.lower`: ASCII letters only.
function asciiLower(s) {
  return s.replace(/[A-Z]/g, (c) => c.toLowerCase());
}

// The app shows an agent id capitalized: "build" reads "Build".
function capitalize(s) {
  return s === "" ? s : s.charAt(0).toUpperCase() + s.slice(1);
}

Model.cleanPrompt = function cleanPrompt(value, limit) {
  if (typeof value !== "string" || value === "") {
    return "";
  }
  let text = Text.stripTag(value, "background-result");
  text = Text.stripTag(text, "system-reminder");
  return Text.clip(Text.squash(text), limit ?? 220);
};

Model.statusFor = function statusFor(info, running) {
  if (running) {
    return "running";
  }
  const outcome = info.outcome;
  if (outcome === "succeeded" || outcome === "failed" || outcome === "interrupted") {
    return outcome;
  }
  return "idle";
};

/** The server's own view of "busy": a busy mark newer than the last idle one. */
Model.busyFromTimes = function busyFromTimes(info) {
  const time = info.time;
  if (!isTable(time) || typeof time.busy !== "number") {
    return false;
  }
  return typeof time.idle !== "number" || time.busy > time.idle;
};

const GENERIC = ["child session", "new session", "untitled"];
// Lua `"^" .. prefix .. "%s+%-%s+"`; the prefixes hold no pattern characters.
const GENERIC_DASHED = GENERIC.map((prefix) => new RegExp("^" + prefix + "[ \\t\\n\\v\\f\\r]+-[ \\t\\n\\v\\f\\r]+"));

function genericTitle(title) {
  if (typeof title !== "string" || Text.trim(title) === "") {
    return true;
  }
  const t = asciiLower(Text.trim(title));
  for (let i = 0; i < GENERIC.length; i++) {
    if (t === GENERIC[i] || GENERIC_DASHED[i].test(t)) {
      return true;
    }
  }
  return false;
}

function shortTitle(value, limit) {
  const max = limit ?? 76;
  const text = Model.cleanPrompt(value, max + 1);
  if (Text.len(text) > max) {
    return Text.trimEnd(Text.head(text, max)) + "…";
  }
  return text;
}

/** A reviewer fork of the Evolve plugin (`metadata.evolve.reviewer`): a hidden fork, not a subagent. */
Model.isEvolveReviewer = function isEvolveReviewer(info) {
  const meta = isTable(info) ? info.metadata : undefined;
  return isTable(meta) && isTable(meta.evolve) && meta.evolve.reviewer === true;
};

/** A side chat from the Side chat plugin: a private fork naming its parent in `metadata.sidechat.parent`. */
Model.sideChatOf = function sideChatOf(info) {
  const meta = info.metadata;
  const raw = isTable(meta) ? meta.sidechat : undefined;
  if (!isTable(raw) || typeof raw.parent !== "string") {
    return undefined;
  }
  return { parent: raw.parent, asked: typeof raw.asked === "string" ? raw.asked : "" };
};

function created(info) {
  return isTable(info.time) && typeof info.time.created === "number" ? info.time.created : 0;
}

/**
 * input: { root, sessions, summaries, running, agents?, models?, sideChats?, details?,
 *   words?: { main, subagent, side, untitled, noPrompt, mainSession } }
 */
Model.buildTaskTree = function buildTaskTree(input) {
  const root = input.root;
  const words = input.words ?? {
    main: "Main agent",
    subagent: "Subagent",
    side: "Side chat",
    untitled: "Subagent {{n}}",
    noPrompt: "No prompt preview available",
    mainSession: "Main session",
  };
  const agents = input.agents ?? {};
  const models = input.models ?? {};
  const sideChats = input.sideChats ?? {};
  const details = input.details ?? {};

  const known = { [root.id]: true };
  for (const session of input.sessions) {
    known[session.id] = true;
  }
  const byParent = {};
  for (const session of input.sessions) {
    const parent = session.parentID;
    if (session.id !== root.id && typeof parent === "string" && known[parent]) {
      let siblings = byParent[parent];
      if (!siblings) {
        siblings = [];
        byParent[parent] = siblings;
      }
      siblings.push(session);
    }
  }
  for (const siblings of Object.values(byParent)) {
    siblings.sort((a, b) => {
      const ca = created(a);
      const cb = created(b);
      if (ca !== cb) {
        return ca < cb ? -1 : 1;
      }
      return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
    });
  }

  const visited = {};
  function make(info, isRoot, index, parentID) {
    if (visited[info.id]) {
      return undefined;
    }
    visited[info.id] = true;

    const prompt = Model.cleanPrompt(input.summaries[info.id], 20000);
    let title;
    if (isRoot) {
      if (typeof info.title === "string" && info.title !== "") {
        title = info.title;
      } else {
        title = Model.cleanPrompt(prompt, 76) !== "" ? Model.cleanPrompt(prompt, 76) : words.mainSession;
      }
    } else if (genericTitle(info.title)) {
      const fromPrompt = Model.cleanPrompt(prompt, 76);
      title = fromPrompt !== "" ? fromPrompt : words.untitled.split("{{n}}").join(String(index));
    } else {
      title = info.title;
    }

    const children = [];
    const kids = byParent[info.id] ?? [];
    for (let i = 0; i < kids.length; i++) {
      const node = make(kids[i], false, i + 1, info.id);
      if (node) {
        children.push(node);
      }
    }

    const live = input.running[info.id] === true;
    const detail = details[info.id];
    const side = sideChats[info.id] === true;
    const time = isTable(info.time) ? info.time : {};
    // The agent's name: the catalog's label, else its id as the app writes it.
    const agentID = typeof info.agent === "string" ? info.agent : "";
    let agent;
    if (agentID !== "") {
      agent = agents[agentID] ?? capitalize(agentID);
    } else if (isRoot) {
      agent = words.main;
    } else if (side) {
      agent = words.side;
    } else {
      agent = words.subagent;
    }
    let summary;
    if (prompt !== "") {
      summary = Model.cleanPrompt(prompt);
    } else if (isRoot) {
      summary = words.mainSession;
    } else {
      summary = words.noPrompt;
    }
    return {
      id: info.id,
      role: isRoot ? "main" : side ? "side" : "subagent",
      preview: detail ? detail.preview : "",
      activity: detail ? detail.activity : "",
      tokens: isTable(info.tokens) ? info.tokens : undefined,
      startedAt: created(info),
      endedAt: live ? undefined : (time.idle ?? time.updated),
      parentID: parentID,
      title: shortTitle(title),
      summary: summary,
      prompt: prompt,
      agent: agent,
      model: models[info.id] ?? "",
      status: Model.statusFor(info, live),
      createdAt: created(info),
      children: children,
    };
  }

  return make(root, true, 1, undefined);
};

function addStats(a, b) {
  return {
    sessions: a.sessions + b.sessions,
    completed: a.completed + b.completed,
    running: a.running + b.running,
    failed: a.failed + b.failed,
    interrupted: a.interrupted + b.interrupted,
  };
}

Model.collectStats = function collectStats(node, includeRoot) {
  const self = includeRoot !== false;
  let own = {
    sessions: self ? 1 : 0,
    completed: self && node.status === "succeeded" ? 1 : 0,
    running: self && node.status === "running" ? 1 : 0,
    failed: self && node.status === "failed" ? 1 : 0,
    interrupted: self && node.status === "interrupted" ? 1 : 0,
  };
  for (const child of node.children) {
    own = addStats(own, Model.collectStats(child));
  }
  return own;
};

/** A node by id anywhere in the tree. */
Model.find = function find(node, id) {
  if (!node) {
    return undefined;
  }
  if (node.id === id) {
    return node;
  }
  for (const child of node.children) {
    const hit = Model.find(child, id);
    if (hit) {
      return hit;
    }
  }
  return undefined;
};

module.exports = Model;
