// Recursive family loading with bounded concurrency: a port of hierarchy.ts.
// Every function here is async (it calls the server): await them from a task or a handler only, never in a render.
// `fetch(path)` is async and resolves to `[json, err]`.

const Hierarchy = {};

function isEvolveReviewer(info) {
  const meta = info.metadata;
  return isTable(meta) && isTable(meta.evolve) && meta.evolve.reviewer === true;
}

function isTable(value) {
  return typeof value === "object" && value !== null;
}

/**
 * Runs async `mapper` over `items` on at most `limit` concurrent workers; results keep the items' order (0-based,
 * `undefined` where the mapper threw or was never run). Stops handing out items once `cancelled()` turns true.
 */
Hierarchy.mapLimit = async function mapLimit(items, limit, mapper, cancelled) {
  const results = [];
  const count = items.length;
  if (count === 0) {
    return results;
  }
  let nextIndex = 0;
  const width = Math.max(1, Math.min(limit, count));
  const workers = [];
  for (let w = 0; w < width; w++) {
    workers.push(
      (async () => {
        while (true) {
          if (cancelled && cancelled()) {
            break;
          }
          const index = nextIndex;
          nextIndex += 1;
          if (index >= count) {
            break;
          }
          try {
            results[index] = await mapper(items[index]);
          } catch (e) {
            // pcall: a failed item leaves its slot empty.
          }
        }
      })()
    );
  }
  await Promise.all(workers);
  return results;
};

/** The first page of children and every page after it, as `session.list({ parentID })` and its cursors. */
async function listChildren(fetch, encode, parentID, cancelled) {
  const out = [];
  const used = {};
  let path = `/api/session?parentID=${encode(parentID)}&limit=100`;
  for (let n = 0; n < 50; n++) {
    if (cancelled && cancelled()) {
      break;
    }
    const [page] = await fetch(path);
    if (!isTable(page) || !isTable(page.data)) {
      break;
    }
    for (const info of Object.values(page.data)) {
      out.push(info);
    }
    const cursor = isTable(page.cursor) ? page.cursor.next : undefined;
    if (typeof cursor !== "string" || cursor === "" || used[cursor]) {
      break;
    }
    used[cursor] = true;
    path = `/api/session?cursor=${encode(cursor)}`;
  }
  return out;
}

/** The root of `sessionID`'s family: its topmost ancestor (bounded, cycles ignored). Resolves to `[root, err]`. */
Hierarchy.resolveRoot = async function resolveRoot(fetch, encode, sessionID) {
  let [info, err] = await fetch(`/api/session/${encode(sessionID)}`);
  const seen = {};
  for (let n = 0; n < 32; n++) {
    const data = isTable(info) ? (info.data ?? info) : undefined;
    if (!isTable(data) || typeof data.id !== "string") {
      return [undefined, err ?? "no session"];
    }
    seen[data.id] = true;
    const parent = data.parentID;
    if (typeof parent !== "string" || seen[parent]) {
      return [data, undefined];
    }
    const [up] = await fetch(`/api/session/${encode(parent)}`);
    if (!isTable(up)) {
      return [data, undefined];
    }
    info = up;
  }
  return [undefined, "too deep"];
};

/**
 * The whole family under `root`, grandchildren included, breadth first: each level's parents are listed on at most
 * `limit` concurrent requests. Returns the root first.
 */
Hierarchy.loadSessionFamily = async function loadSessionFamily(fetch, encode, root, limit, cancelled) {
  const sessions = [root];
  const seen = { [root.id]: true };
  let level = [root.id];
  while (level.length > 0) {
    if (cancelled && cancelled()) {
      break;
    }
    const pages = await Hierarchy.mapLimit(
      level,
      limit,
      async (parentID) => {
        return { parent: parentID, children: await listChildren(fetch, encode, parentID, cancelled) };
      },
      cancelled
    );
    const nextLevel = [];
    for (let i = 0; i < level.length; i++) {
      const page = pages[i];
      if (page) {
        for (const info of page.children) {
          // Evolve's reviewer forks are hidden helpers, not subagents.
          if (isTable(info) && typeof info.id === "string" && !seen[info.id] && !isEvolveReviewer(info)) {
            // A page that ignored the filter must not adopt strangers.
            if (info.parentID === undefined || info.parentID === null || info.parentID === page.parent) {
              const copy = Object.assign({}, info);
              copy.parentID = page.parent;
              seen[info.id] = true;
              sessions.push(copy);
              nextLevel.push(info.id);
            }
          }
        }
      }
    }
    level = nextLevel;
  }
  return sessions;
};

module.exports = Hierarchy;
