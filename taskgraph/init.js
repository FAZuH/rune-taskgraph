// Task graph for OpenCode Rune: the routed session's subagent hierarchy, live, as a tree or a card graph.
// Port of the OpenCode Desktop GUI plugin `opencode-taskgraph` (gui.tsx / graph-view.tsx).

const plugin = require("@opencode/plugin");
const ui = require("@opencode/ui");
const Model = require("./model");
const FamilyModule = require("./family");
const ViewModule = require("./view");

const PANEL_ID = "tasks";
/** A subagent's session lands a moment before its title; wait before deciding, as the original does. */
const AUTO_OPEN_DEBOUNCE = 0.5;

const DEFAULT_PREFS = Object.freeze({ mode: "graph", fold: false, autofit: true, autoOpen: true, narrowNoAutoOpen: true });

function isTable(value) {
  return typeof value === "object" && value !== null;
}

module.exports = plugin.defineWindow((ctx) => {
  const i18n = ctx.GetService("I18n");
  const layout = ctx.GetService("Layout");
  const sessions = ctx.GetService("Sessions");
  const commands = ctx.GetService("Commands");
  const popover = ctx.GetService("Popover");
  const dialog = ctx.GetService("Dialog");
  const theme = ctx.GetService("Theme");
  const store = ctx.GetService("Store");
  const server = ctx.GetService("Server");

  async function isReviewerNow(sessionId) {
    try {
      const response = await server.RequestAsync("GET", "/api/session/" + server.EncodeUri(sessionId));
      const json = response && response.ok ? response.json : undefined;
      return Model.isEvolveReviewer(isTable(json) && isTable(json.data) ? json.data : json);
    } catch (e) {
      return false;
    }
  }

  function T(key, args) {
    return i18n.T(key, args);
  }

  const prefs = store.Value("view", DEFAULT_PREFS);
  function pref(key) {
    const value = prefs.Get();
    if (isTable(value) && value[key] !== undefined && value[key] !== null) {
      return value[key];
    }
    return DEFAULT_PREFS[key];
  }
  function setPref(key, value) {
    const current = prefs.Get();
    const nextValue = Object.assign({}, isTable(current) ? current : DEFAULT_PREFS);
    nextValue[key] = value;
    prefs.Set(nextValue);
  }

  const uiChanged = ctx.CreateSignal();
  let disposed = false;
  ctx.Disposing.Connect(() => {
    disposed = true;
  });

  // Auto-open: only for a NEW direct subagent of the conversation on screen; a Tasks tab already showing stays, a tab
  // the reader is on is not taken over (Tasks is added behind it), and narrow windows are left alone.
  let revealQueued = false;
  function reveal(sessionId) {
    const routed = sessions.Routed();
    if (disposed || !routed || routed.id !== sessionId) {
      return;
    }
    if (layout.Narrow() && pref("narrowNoAutoOpen") !== false) {
      return;
    }
    const state = layout.PanelState(PANEL_ID);
    if (state === "visible") {
      return;
    }
    if (layout.RegionOpen()) {
      if (state === "closed") {
        layout.OpenPanel(PANEL_ID, { background: true });
      }
      return;
    }
    layout.OpenPanel(PANEL_ID);
  }
  function onSubagent(parentId, data) {
    if (disposed || pref("autoOpen") === false || revealQueued) {
      return;
    }
    const routed = sessions.Routed();
    if (!routed || routed.id !== parentId) {
      return;
    }
    // Side chats are forks, not children; a real child is a subagent.
    const title = typeof data.title === "string" ? data.title : "";
    if (title.startsWith("Side chat") || title.startsWith("Chat lateral")) {
      return;
    }
    if (title.startsWith("Evolve review") || title.startsWith("Revisión de Evolve") || Model.isEvolveReviewer(data)) {
      return;
    }
    revealQueued = true;
    task.delay(AUTO_OPEN_DEBOUNCE, () => {
      task.spawn(async () => {
        // Evolve marks its reviewer fork right after creating it (a fork takes no metadata): look again first.
        if (typeof data.id === "string" && (await isReviewerNow(data.id))) {
          revealQueued = false;
          return;
        }
        revealQueued = false;
        reveal(parentId);
      });
    });
  }

  const family = FamilyModule.new(ctx, { panelId: PANEL_ID, t: T, onSubagent: onSubagent });

  // A running clock for the open detail popover (1 Hz, only while it is open).
  const clock = ctx.CreateSignal();
  let clockRunning = false;
  function startClock() {
    if (clockRunning || disposed) {
      return;
    }
    clockRunning = true;
    task.spawn(async () => {
      while (!disposed && popover.IsOpen("detail")) {
        await task.wait(1);
        if (!disposed && popover.IsOpen("detail")) {
          clock.Fire();
        }
      }
      clockRunning = false;
    });
  }

  function openPrompt(id) {
    popover.Close();
    dialog.Open("prompt", { id: id });
  }

  // Layout.OpenSession is fork-only: the official Rune reports contract 1.15 but has no
  // such function, so detect the method itself rather than trusting the contract number.
  let canOpenSession = false;
  try {
    canOpenSession = typeof layout.OpenSession === "function";
  } catch (e) {
    canOpenSession = false;
  }
  function openSession(id) {
    try {
      layout.OpenSession(id);
      return true;
    } catch (e) {
      return false;
    }
  }
  // The host-drawn popover card (PopoverSpec.surface) is fork-only too: the official Rune
  // rejects the unknown key, so there the plugin draws its own frame.
  const chrome = canOpenSession;

  // A child or side chat is not a session tab, so Layout.OpenSession (fork-only) was the only
  // way to reach its transcript. Cross-plugin panels arrived with 1.15: open the side chat
  // plugin's transcript panel for the node instead. It shows any session, read from the same
  // messages API, and is the fallback the original plugin used for non-main nodes.
  const contractMatch = /^(\d+)\.(\d+)/.exec(String(ctx.contract ?? ""));
  const contractMajor = contractMatch ? Number(contractMatch[1]) : 0;
  const contractMinor = contractMatch ? Number(contractMatch[2]) : 0;
  const canOpenOtherPanels = contractMajor > 1 || (contractMajor === 1 && contractMinor >= 15);
  /** Whether the side chat plugin is loaded, probed through its published command (no side effect). */
  function sideChatAvailable() {
    if (!canOpenOtherPanels) {
      return false;
    }
    try {
      const keybind = commands.Keybind("sidechat.new");
      return typeof keybind === "string" && keybind !== "";
    } catch (e) {
      return false;
    }
  }
  function openSide(id) {
    const routed = sessions.Routed();
    const sessionId = (routed && routed.id) || family.sessionId;
    if (!sessionId) {
      return false;
    }
    try {
      layout.OpenPanel("sidechat:chat", { sessionId: sessionId, instance: id });
      return true;
    } catch (e) {
      return false;
    }
  }

  function openSessions() {
    const open = sessions.Open();
    return isTable(open) ? Object.values(open) : [];
  }

  /**
   * Whether `openMain` can actually reach `id` on this host: the routed session, the fork's
   * Layout.OpenSession, or (official) one of the first nine open tabs.
   */
  function reachable(id) {
    const routed = sessions.Routed();
    if (routed && routed.id === id) {
      return true;
    }
    if (canOpenSession) {
      return true;
    }
    const open = openSessions();
    for (let i = 0; i < open.length; i++) {
      if (open[i].id === id) {
        return i + 1 <= 9;
      }
    }
    return false;
  }

  /**
   * A press on a card or a row shows its detail popover, as the original does. The popover's "Open transcript"
   * button opens the session (`openTranscript`); the card itself never does.
   */
  function openDetail(id, anchorKey) {
    const node = Model.find(family.getTree(), id);
    const side = node && node.role !== "main" && sideChatAvailable();
    popover.Open({
      id: "detail",
      anchorKey: anchorKey,
      side: "bottom",
      align: "start",
      gap: 6,
      data: { id: id, unreachable: !(side || reachable(id)) },
    });
    startClock();
  }

  /**
   * Opens the transcript: a non-main node opens the side chat plugin's transcript panel, which can show any session.
   * Otherwise the session's own tab (fork's Layout.OpenSession), or its tab among the first nine open ones.
   */
  function openTranscript(id, role) {
    popover.Close();
    if (role !== "main" && sideChatAvailable() && openSide(id)) {
      return;
    }
    openMain(id);
  }

  function openMain(id) {
    popover.Close();
    const routed = sessions.Routed();
    if (routed && routed.id === id) {
      return;
    }
    if (canOpenSession && openSession(id)) {
      return;
    }
    const open = openSessions();
    for (let i = 0; i < open.length; i++) {
      if (open[i].id === id) {
        const index = i + 1;
        if (index <= 9) {
          commands.Run("tab." + index);
        }
        break;
      }
    }
  }

  const view = ViewModule.new({
    ctx: ctx,
    family: family,
    t: T,
    prefs: prefs,
    uiChanged: uiChanged,
    openDetail: openDetail,
    openTranscript: openTranscript,
    openPrompt: openPrompt,
    panelId: PANEL_ID,
    chrome: chrome,
  });

  // Theme and language changes redraw the memoized panel (the edge SVG bakes theme colours in).
  theme.Changed.Connect(() => {
    uiChanged.Fire();
  });
  i18n.Changed.Connect(() => {
    family.treeVersion = -1;
    uiChanged.Fire();
  });

  function openTasks() {
    layout.OpenPanel(PANEL_ID);
  }

  ctx.AddPanel({
    id: PANEL_ID,
    // Right after the app's own entries (Review 10, Terminal 20, Open file 30).
    order: 35,
    title: T("panel.title"),
    description: T("panel.description"),
    icon: "task",
    // The New tab card is the menu item below: title and the open command's shortcut, as the app's own cards.
    launcher: false,
    wide: true,
    width: 620,
    fallback: true,
    mobile: { title: T("panel.title"), order: 45, kind: "drawer", icon: "task" },
    tabTitle: () => T("panel.title"),
    render: (v, props) => view.panel(v, props),
  });

  const detailSpec = {
    id: "detail",
    width: 300,
    render: (v, props) => {
      clock.Version();
      return view.detail(v, props);
    },
  };
  if (chrome) {
    detailSpec.surface = true;
  }
  ctx.AddPopover(detailSpec);

  ctx.AddDialog({
    id: "prompt",
    size: "large",
    render: (v, props) => view.prompt(v, props),
  });

  ctx.AddCommand({
    id: "open",
    title: T("command.open"),
    description: T("command.description"),
    keywords: "tasks subagents graph tree workflow tareas subagentes grafo arbol",
    bind: "mod+alt+shift+t",
    group: T("group.view"),
    section: "session",
    requiresSession: true,
    run: openTasks,
  });

  ctx.AddCommand({
    id: "settings",
    title: T("command.settings"),
    group: T("group.view"),
    section: "general",
    run: () => {
      layout.OpenSettings("taskgraph");
    },
  });

  // The New tab card: the title and the open command's shortcut, as Review and Terminal draw theirs.
  ctx.AddMenuItem({
    menu: "session.panel",
    id: "open",
    order: 35,
    title: T("panel.title"),
    icon: "task",
    keybind: `${ctx.id}.open`,
    opened: (sessionId) => layout.PanelState(PANEL_ID, sessionId) !== "closed",
    run: openTasks,
  });

  // No titlebar/sidebar-footer button, by the user's choice: the panel opens from the + menu and the palette.

  const SEGMENTS = [
    { id: "graph", icon: "branch" },
    { id: "tree", icon: "bullet-list" },
  ];
  function renderSettings(v) {
    return v.Memo("settings", `${prefs.Version()}:${i18n.Locale().id}`, () => {
      const items = SEGMENTS.map((item) => ({ id: item.id, icon: item.icon, label: T("mode." + item.id) }));
      function toggle(key, dflt) {
        return ui.switch({
          checked: dflt ? pref(key) !== false : pref(key) === true,
          label: T("settings." + key),
          onChange: (event) => {
            setPref(key, event.checked === true);
          },
        });
      }
      return ui.col({ w: "full", gap: 16 }, [
        ui.settingsList({ title: T("settings.section") }, [
          ui.settingsRow(
            { id: "view", title: T("settings.view"), description: T("settings.view.description") },
            ui.segmented({
              items: items,
              value: pref("mode") === "tree" ? "tree" : "graph",
              label: T("settings.view"),
              onChange: (event) => {
                if (event.value === "graph" || event.value === "tree") {
                  setPref("mode", event.value);
                }
              },
            })
          ),
          ui.settingsRow({ id: "fold", title: T("settings.fold"), description: T("settings.fold.description") }, toggle("fold", false)),
          ui.settingsRow({ id: "autofit", title: T("settings.autofit"), description: T("settings.autofit.description") }, toggle("autofit", true)),
        ]),
        ui.settingsList({ title: T("settings.section.open") }, [
          ui.settingsRow({ id: "autoOpen", title: T("settings.autoOpen"), description: T("settings.autoOpen.description") }, toggle("autoOpen", true)),
          ui.settingsRow(
            { id: "narrowNoAutoOpen", title: T("settings.narrowNoAutoOpen"), description: T("settings.narrowNoAutoOpen.description") },
            toggle("narrowNoAutoOpen", true)
          ),
        ]),
      ]);
    });
  }

  ctx.AddSettingsPage({
    id: "taskgraph",
    title: T("settings.title"),
    description: T("settings.description"),
    icon: "task",
    entries: [
      { id: "view", title: T("settings.view") },
      { id: "fold", title: T("settings.fold") },
      { id: "autofit", title: T("settings.autofit") },
      { id: "autoOpen", title: T("settings.autoOpen") },
      { id: "narrowNoAutoOpen", title: T("settings.narrowNoAutoOpen") },
    ],
    render: (v) => renderSettings(v),
  });
});
