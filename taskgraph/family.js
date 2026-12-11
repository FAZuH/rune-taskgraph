// The routed session's family as the panel shows it: loading, live states, prompts and activity, kept up to date from
// server events and a visible-only poll. Every server call runs in a task; renders only read the fields here.

const Model = require("./model");
const Activity = require("./activity");
const Hierarchy = require("./hierarchy");

const POLL_SECONDS = 3;
const SYNC_DEBOUNCE = 0.4;
const LIST_CONCURRENCY = 4;
const READ_CONCURRENCY = 6;
const CACHE_LIMIT = 1000;

/**
 * Family: { changed, sessionId?, root?, infos, sideChats, running, prompts, details: {[id]: { detail, settled }},
 *   loading, failed, tree?, treeVersion, stats?, ensure(sessionId), refresh(), ensurePolling(), getTree() }
 */

const FamilyModule = {};

function isTable(value) {
  return typeof value === "object" && value !== null;
}

function clearObject(map) {
  for (const key of Object.keys(map)) {
    delete map[key];
  }
}

function hasAny(map) {
  return Object.keys(map).length > 0;
}

/** options: { panelId, t(key, args?), onSubagent?(parentId, data) } */
FamilyModule.new = function (ctx, options) {
  const server = ctx.GetService("Server");
  const sessions = ctx.GetService("Sessions");
  const layout = ctx.GetService("Layout");
  const models = ctx.GetService("Models");
  const T = options.t;

  const self = {
    changed: ctx.CreateSignal(),
    sessionId: undefined,
    root: undefined,
    infos: {},
    sideChats: {},
    running: {},
    // Prompts and details survive a family switch (bounded), as the original's module caches do.
    prompts: {},
    details: {},
    loading: false,
    failed: false,
    tree: undefined,
    treeVersion: -1,
    stats: undefined,
  };

  let generation = 0;
  let disposed = false;
  let scheduledFor = undefined;
  let polling = false;
  let pollQueued = false;
  let promptCount = 0;
  let detailCount = 0;

  function fire() {
    self.changed.Fire();
  }

  /** Resolves to `[json, err]`. */
  async function fetch(path) {
    let response;
    try {
      response = await server.RequestAsync("GET", path);
    } catch (e) {
      return [undefined, String(e)];
    }
    if (response.ok) {
      return [response.json, undefined];
    }
    return [undefined, response.error ?? String(response.status)];
  }

  function encode(text) {
    return server.EncodeUri(text);
  }

  function remember(map, key, value, counter) {
    if (map[key] === undefined) {
      if (counter === "prompt") {
        promptCount += 1;
        if (promptCount > CACHE_LIMIT) {
          clearObject(map);
          promptCount = 1;
        }
      } else {
        detailCount += 1;
        if (detailCount > CACHE_LIMIT) {
          clearObject(map);
          detailCount = 1;
        }
      }
    }
    map[key] = value;
  }

  function memberIds() {
    const ids = Object.keys(self.infos);
    ids.sort();
    return ids;
  }

  function words() {
    const active = {};
    const done = {};
    for (const category of Activity.CATEGORIES) {
      active[category] = T("activity.active." + category);
      done[category] = T("activity.done." + category);
    }
    return { active: active, done: done, thinking: T("activity.thinking") };
  }

  /** Live state: the server's active list, plus `busy` of the sessions this window holds. */
  async function refreshActive(cancelled) {
    const [json] = await fetch("/api/session/active");
    if (cancelled() || !isTable(json)) {
      return;
    }
    const data = isTable(json.data) ? json.data : json;
    const running = {};
    for (const [id, value] of Object.entries(data)) {
      if (typeof id === "string" && self.infos[id]) {
        running[id] = !isTable(value) || value.type === undefined || value.type === null || value.type === "running" || value.type === "busy";
      }
    }
    for (const id of Object.keys(self.infos)) {
      const held = sessions.Get(id);
      if (held && held.busy) {
        running[id] = true;
      }
    }
    self.running = running;
  }

  async function readPrompts(cancelled) {
    const missing = [];
    for (const id of memberIds()) {
      if (self.prompts[id] === undefined && !self.sideChats[id]) {
        missing.push(id);
      }
    }
    if (missing.length === 0) {
      return;
    }
    const values = await Hierarchy.mapLimit(
      missing,
      READ_CONCURRENCY,
      async (id) => {
        const [json] = await fetch(`/api/session/${encode(id)}/message?type=user&order=asc&limit=1`);
        const list = isTable(json) ? (json.data ?? json) : undefined;
        if (isTable(list)) {
          for (const message of Object.values(list)) {
            if (isTable(message) && message.type === "user") {
              return Model.cleanPrompt(message.text, 20000);
            }
          }
        }
        return "";
      },
      cancelled
    );
    if (cancelled()) {
      return;
    }
    missing.forEach((id, i) => {
      remember(self.prompts, id, values[i] ?? "", "prompt");
    });
    fire();
  }

  /** Re-reads running sessions, ones never read, and ones read while they still ran (once, after they settle). */
  async function readDetails(cancelled) {
    const due = [];
    for (const id of memberIds()) {
      const cached = self.details[id];
      if (!cached || self.running[id] || !cached.settled) {
        due.push(id);
      }
    }
    if (due.length === 0) {
      return;
    }
    const vocabulary = words();
    const live = Object.assign({}, self.running);
    const values = await Hierarchy.mapLimit(
      due,
      READ_CONCURRENCY,
      async (id) => {
        const [json] = await fetch(`/api/session/${encode(id)}/message?type=assistant&order=desc&limit=4`);
        const list = isTable(json) ? (json.data ?? json) : undefined;
        if (!isTable(list)) {
          return undefined;
        }
        return Activity.detailFrom(list, live[id] === true, vocabulary);
      },
      cancelled
    );
    if (cancelled()) {
      return;
    }
    due.forEach((id, i) => {
      const detail = values[i];
      if (detail) {
        remember(self.details, id, { detail: detail, settled: !live[id] }, "detail");
      }
    });
    fire();
  }

  /** Side chats of the family: private forks that name their parent in metadata, hung under that parent. */
  async function readSideChats(cancelled) {
    const out = [];
    const seen = {};
    for (const archived of ["true", "false"]) {
      if (cancelled()) {
        break;
      }
      const [json] = await fetch("/api/session?archived=" + archived + "&limit=200&order=desc");
      if (cancelled() || !isTable(json) || !isTable(json.data)) {
        continue;
      }
      for (const info of Object.values(json.data)) {
        const side = isTable(info) ? Model.sideChatOf(info) : undefined;
        if (side && self.infos[side.parent] && typeof info.id === "string" && !self.infos[info.id] && !seen[info.id]) {
          const copy = Object.assign({}, info);
          copy.parentID = side.parent;
          remember(self.prompts, info.id, Model.cleanPrompt(side.asked, 20000), "prompt");
          out.push(copy);
          seen[info.id] = true;
        }
      }
    }
    return out;
  }

  async function load(sessionId, quiet) {
    generation += 1;
    const mine = generation;
    const cancelled = () => disposed || generation !== mine;
    self.loading = true;
    self.failed = false;
    if (!quiet) {
      fire();
    }

    const [root] = await Hierarchy.resolveRoot(fetch, encode, sessionId);
    if (cancelled()) {
      return;
    }
    if (!root) {
      self.loading = false;
      self.failed = true;
      fire();
      return;
    }
    const switched = !self.root || self.root.id !== root.id;
    const family = await Hierarchy.loadSessionFamily(fetch, encode, root, LIST_CONCURRENCY, cancelled);
    if (cancelled()) {
      return;
    }
    const infos = {};
    for (const info of family) {
      infos[info.id] = info;
    }
    self.root = root;
    self.infos = infos;
    if (switched) {
      self.sideChats = {};
    }
    const sides = await readSideChats(cancelled);
    if (cancelled()) {
      return;
    }
    const sideSet = {};
    for (const info of sides) {
      infos[info.id] = info;
      sideSet[info.id] = true;
    }
    self.sideChats = sideSet;
    await refreshActive(cancelled);
    if (cancelled()) {
      return;
    }
    self.loading = false;
    fire();
    await readPrompts(cancelled);
    if (cancelled()) {
      return;
    }
    await readDetails(cancelled);
  }

  /** Starts loading `sessionId`'s family once, after the current render (renders must not yield). */
  self.ensure = function (sessionId) {
    if (sessionId === self.sessionId || sessionId === scheduledFor) {
      return;
    }
    scheduledFor = sessionId;
    task.defer(async () => {
      scheduledFor = undefined;
      if (disposed || sessionId === self.sessionId) {
        return;
      }
      self.sessionId = sessionId;
      // Same family (a child of the one on screen): keep it drawn while it reloads.
      await load(sessionId, self.infos[sessionId] !== undefined);
    });
  };

  self.refresh = function () {
    self.details = {};
    detailCount = 0;
    const id = self.sessionId;
    if (id) {
      task.spawn(load, id);
    }
  };

  // Debounced syncs from server events: refetch changed sessions, or the whole family when it grew or shrank.
  const dirty = {};
  let familyDirty = false;
  let syncQueued = false;
  async function flush() {
    syncQueued = false;
    if (disposed || !self.sessionId) {
      return;
    }
    if (familyDirty) {
      familyDirty = false;
      clearObject(dirty);
      await load(self.sessionId, true);
      return;
    }
    const ids = Object.keys(dirty);
    clearObject(dirty);
    if (ids.length === 0) {
      return;
    }
    const mine = generation;
    const cancelled = () => disposed || generation !== mine;
    const values = await Hierarchy.mapLimit(
      ids,
      LIST_CONCURRENCY,
      async (id) => {
        const [json] = await fetch(`/api/session/${encode(id)}`);
        return isTable(json) ? (json.data ?? json) : undefined;
      },
      cancelled
    );
    if (cancelled()) {
      return;
    }
    ids.forEach((id, i) => {
      const value = values[i];
      if (isTable(value) && value.id === id && self.infos[id]) {
        // A side chat keeps the parent the graph hangs it under.
        const info = Object.assign({}, value);
        info.parentID = self.infos[id].parentID;
        self.infos[id] = info;
        if (self.root && self.root.id === id) {
          self.root = info;
        }
      }
    });
    await refreshActive(cancelled);
    if (cancelled()) {
      return;
    }
    fire();
    await readDetails(cancelled);
  }
  function schedule() {
    if (!syncQueued) {
      syncQueued = true;
      task.delay(SYNC_DEBOUNCE, flush);
    }
  }

  function sessionOf(event) {
    const data = event.data;
    if (!isTable(data)) {
      return undefined;
    }
    const id = data.sessionID ?? data.id;
    return typeof id === "string" ? id : undefined;
  }

  function onStart(event) {
    const id = sessionOf(event);
    if (id && self.infos[id] && !self.running[id]) {
      self.running[id] = true;
      dirty[id] = true;
      fire();
      schedule();
    }
  }
  function onSettle(event) {
    const id = sessionOf(event);
    if (id && self.infos[id]) {
      delete self.running[id];
      dirty[id] = true;
      fire();
      schedule();
    }
  }
  function onChange(event) {
    const id = sessionOf(event);
    if (id && self.infos[id]) {
      dirty[id] = true;
      schedule();
    }
  }
  function onStatus(event) {
    const id = sessionOf(event);
    const data = event.data;
    if (!id || !self.infos[id] || !isTable(data) || !isTable(data.status)) {
      return;
    }
    const live = data.status.type !== "idle";
    if ((self.running[id] === true) !== live) {
      if (live) {
        self.running[id] = true;
      } else {
        delete self.running[id];
      }
      dirty[id] = true;
      fire();
      schedule();
    }
  }
  function onCreated(event) {
    const data = event.data;
    if (!isTable(data)) {
      return;
    }
    const parent = data.parentID;
    if (typeof parent === "string" && self.infos[parent]) {
      familyDirty = true;
      schedule();
    }
    if (typeof parent === "string" && options.onSubagent) {
      options.onSubagent(parent, data);
    }
  }
  function onRemoved(event) {
    const id = sessionOf(event);
    if (id && self.infos[id]) {
      familyDirty = true;
      schedule();
    }
  }

  // Narrow prefixes keep the text/reasoning delta firehose out of the script.
  server.OnEvent("session.execution.started").Connect(onStart);
  server.OnEvent("session.execution.succeeded").Connect(onSettle);
  server.OnEvent("session.execution.failed").Connect(onSettle);
  server.OnEvent("session.execution.interrupted").Connect(onSettle);
  server.OnEvent("session.idle").Connect(onSettle);
  server.OnEvent("session.status").Connect(onStatus);
  server.OnEvent("session.created").Connect(onCreated);
  server.OnEvent("session.deleted").Connect(onRemoved);
  server.OnEvent("session.archived").Connect(onRemoved);
  server.OnEvent("session.renamed").Connect(onChange);
  server.OnEvent("session.metadata.updated").Connect((event) => {
    const side = isTable(event.data) ? Model.sideChatOf(event.data) : undefined;
    const id = sessionOf(event);
    if ((side && self.infos[side.parent]) || (id && self.infos[id] && Model.isEvolveReviewer(event.data))) {
      // A new side chat joins the family; a member marked as an Evolve reviewer leaves it.
      familyDirty = true;
      schedule();
    } else {
      onChange(event);
    }
  });
  server.OnEvent("session.usage.updated").Connect(onChange);
  server.Connected.Connect((up) => {
    if (up && self.sessionId) {
      familyDirty = true;
      schedule();
    }
  });

  // Sessions this window holds report `busy` at once, before any event round trip.
  sessions.Changed.Connect((session) => {
    if (self.infos[session.id] && (self.running[session.id] === true) !== session.busy) {
      if (session.busy) {
        self.running[session.id] = true;
      } else {
        delete self.running[session.id];
      }
      dirty[session.id] = true;
      fire();
      schedule();
    }
  });

  /** Polls the activity of running sessions every 3 s while the panel shows; stops as soon as it doesn't. */
  self.ensurePolling = function () {
    if (polling || pollQueued || disposed) {
      return;
    }
    pollQueued = true;
    task.defer(async () => {
      pollQueued = false;
      if (polling || disposed) {
        return;
      }
      polling = true;
      let tick = 0;
      while (!disposed) {
        await task.wait(POLL_SECONDS);
        let state;
        let ok = true;
        try {
          state = layout.PanelState(options.panelId);
        } catch (e) {
          ok = false;
        }
        if (disposed || !ok || state !== "visible") {
          break;
        }
        tick += 1;
        const mine = generation;
        const cancelled = () => disposed || generation !== mine;
        const anyRunning = hasAny(self.running);
        if (anyRunning || tick % 5 === 0) {
          await refreshActive(cancelled);
        }
        if (!cancelled() && (anyRunning || hasAny(self.running))) {
          await readDetails(cancelled);
        }
      }
      polling = false;
    });
  };

  /** The catalog's display name for a session's model, falling back to its id before the catalog settles. */
  function modelName(info) {
    const ref = isTable(info) ? info.model : undefined;
    if (!isTable(ref) || typeof ref.id !== "string" || ref.id === "") {
      return "";
    }
    let name = "";
    try {
      const found = typeof ref.providerID === "string" ? models.Get(ref.providerID, ref.id) : undefined;
      if (isTable(found) && typeof found.modelName === "string" && found.modelName !== "") {
        name = found.modelName;
      }
    } catch (e) {
      // The catalog can be empty while providers load; the id still names the model.
    }
    return name !== "" ? name : ref.id;
  }
  if (models && models.Changed && typeof models.Changed.Connect === "function") {
    models.Changed.Connect(() => fire());
  }

  /** The task tree, rebuilt only when the family data changed. Pure: safe in a render. */
  self.getTree = function () {
    const version = self.changed.Version();
    if (version === self.treeVersion) {
      return self.tree;
    }
    self.treeVersion = version;
    const root = self.root;
    if (!root) {
      self.tree = undefined;
      self.stats = undefined;
      return undefined;
    }
    const list = [];
    const summaries = {};
    const details = {};
    const modelNames = {};
    for (const [id, info] of Object.entries(self.infos)) {
      list.push(info);
      summaries[id] = self.prompts[id];
      modelNames[id] = modelName(info);
      const cached = self.details[id];
      if (cached) {
        details[id] = cached.detail;
      }
    }
    self.tree = Model.buildTaskTree({
      root: self.infos[root.id] ?? root,
      sessions: list,
      summaries: summaries,
      running: self.running,
      models: modelNames,
      sideChats: self.sideChats,
      details: details,
      words: {
        main: T("kind.main"),
        subagent: T("kind.subagent"),
        side: T("kind.side"),
        untitled: T("untitled"),
        noPrompt: T("prompt.none"),
        mainSession: T("main.session"),
      },
    });
    self.stats = Model.collectStats(self.tree, false);
    return self.tree;
  };

  ctx.Disposing.Connect(() => {
    disposed = true;
    generation += 1;
  });

  return self;
};

module.exports = FamilyModule;
