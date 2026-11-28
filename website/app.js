const initialChats = [
  {
    id: "demo-palette",
    provider: "codex",
    title: "Polish the command palette",
    project: "sample-app",
    lane: "progress",
    location: "local",
    age: "Just now",
    space: "18 MB",
    updated: 8,
  },
  {
    id: "demo-keys",
    provider: "claude",
    title: "Add keyboard navigation",
    project: "orbit",
    lane: "progress",
    location: "remote",
    age: "1m ago",
    space: "Remote",
    updated: 7,
  },
  {
    id: "demo-docs",
    provider: "codex",
    title: "Review the API docs",
    project: "docs-kit",
    lane: "review",
    location: "local",
    age: "3m ago",
    space: "7 MB",
    updated: 6,
  },
  {
    id: "demo-settings",
    provider: "claude",
    title: "Refine the settings layout",
    project: "sample-app",
    lane: "review",
    location: "local",
    age: "5m ago",
    space: "12 MB",
    updated: 5,
  },
  {
    id: "demo-onboarding",
    provider: "claude",
    title: "Simplify the onboarding flow",
    project: "orbit",
    lane: "todo",
    location: "local",
    age: "12m ago",
    space: "9 MB",
    updated: 4,
  },
  {
    id: "demo-install",
    provider: "codex",
    title: "Document the install steps",
    project: "docs-kit",
    lane: "todo",
    location: "remote",
    age: "18m ago",
    space: "Remote",
    updated: 3,
  },
  {
    id: "demo-release",
    provider: "claude",
    title: "Tidy up release notes",
    project: "sample-app",
    lane: "done",
    location: "local",
    age: "24m ago",
    space: "4 MB",
    updated: 2,
  },
  {
    id: "demo-empty",
    provider: "codex",
    title: "Explore a calmer empty state",
    project: "orbit",
    lane: "done",
    location: "local",
    age: "31m ago",
    space: "6 MB",
    updated: 1,
  },
];
const lanes = [
  { id: "todo", name: "To Do" },
  { id: "progress", name: "In Progress" },
  { id: "review", name: "In Review" },
  { id: "done", name: "Done" },
  { id: "canceled", name: "Canceled" },
];
const board = document.querySelector("#demo-columns");
const searchInput = document.querySelector("#demo-search");
const announcement = document.querySelector("#demo-announcement");
const undoButton = document.querySelector("#undo-demo");
const countLabel = document.querySelector("#demo-count");
let chats = structuredClone(initialChats);
let history = [];
let providerFilter = "all";
let locationFilter = "all";
let query = "";
let activeCard = null;
let revision = 8;
let simulatedTurns = 0;
let searchTimeout;
const turnTimers = new Set();

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function remember() {
  history.push(structuredClone(chats));
  history = history.slice(-5);
}

function announce(message) {
  announcement.textContent = message;
}

function cancelTurns() {
  for (const timer of turnTimers) clearTimeout(timer);
  turnTimers.clear();
}

function updateFilterButtons() {
  for (const button of document.querySelectorAll("[data-provider]")) {
    button.setAttribute(
      "aria-pressed",
      String(button.dataset.provider === providerFilter),
    );
  }
  for (const button of document.querySelectorAll("[data-location]")) {
    button.setAttribute(
      "aria-pressed",
      String(button.dataset.location === locationFilter),
    );
  }
}

function matchingChats() {
  const terms = query.toLowerCase().trim().split(/\s+/).filter(Boolean);
  return chats
    .filter(
      (chat) =>
        (providerFilter === "all" || chat.provider === providerFilter) &&
        (locationFilter === "all" || chat.location === locationFilter) &&
        terms.every((term) =>
          `${chat.title} ${chat.project} ${chat.provider}`
            .toLowerCase()
            .includes(term),
        ),
    )
    .sort((left, right) => right.updated - left.updated);
}

function cardView(chat) {
  const card = element("article", "demo-card");
  card.dataset.id = chat.id;
  card.draggable = true;
  const provider = element("div", `card-provider ${chat.provider}`);
  provider.append(
    element(
      "span",
      "card-provider-symbol",
      chat.provider === "claude" ? "✳" : "⌘",
    ),
  );
  provider.append(
    element("span", "", chat.provider === "claude" ? "Claude Code" : "Codex"),
  );
  const menuSymbol = element("span", "card-menu", "···");
  menuSymbol.setAttribute("aria-hidden", "true");
  provider.append(menuSymbol);
  const title = element("h3", "", chat.title);
  const meta = element("div", "card-meta");
  meta.append(
    element("span", "card-project", `▱ ${chat.project}`),
    element("span", "card-age", chat.age),
  );
  const bottom = element("div", "card-bottom");
  bottom.append(element("span", "", `◴ ${chat.space}`));
  if (chat.location === "remote")
    bottom.append(element("span", "card-location", "Remote"));
  const controls = element("div", "card-controls");
  const move = element("select", "");
  move.setAttribute("aria-label", `Move ${chat.title}`);
  for (const lane of lanes) {
    const option = element("option", "", lane.name);
    option.value = lane.id;
    option.selected = chat.lane === lane.id;
    move.append(option);
  }
  controls.append(move);
  if (chat.lane !== "done") {
    const done = element("button", "card-done", "✓");
    done.dataset.action = "done";
    done.setAttribute("aria-label", `Mark ${chat.title} Done`);
    done.title = "Mark Done (hover and press C)";
    controls.append(done);
  }
  card.append(provider, title, meta, bottom, controls);
  return card;
}

function render(focusId) {
  const visible = matchingChats();
  const fragment = document.createDocumentFragment();
  for (const lane of lanes) {
    const column = element("section", "demo-column");
    column.dataset.lane = lane.id;
    column.setAttribute("aria-label", lane.name);
    const heading = element("div", "column-heading");
    const dot = element("span", "column-dot");
    dot.setAttribute("aria-hidden", "true");
    heading.append(dot, element("span", "", lane.name));
    const members = visible.filter((chat) => chat.lane === lane.id);
    if ((lane.id === "done" || lane.id === "canceled") && members.length) {
      const clear = element("button", "clear-demo", "Clear");
      clear.dataset.clearLane = lane.id;
      clear.setAttribute("aria-label", `Clear visible ${lane.name} demo cards`);
      heading.append(clear);
    }
    heading.append(element("span", "column-count", String(members.length)));
    const cards = element("div", "column-cards");
    for (const chat of members) cards.append(cardView(chat));
    if (!members.length)
      cards.append(
        element(
          "div",
          "empty-column",
          lane.id === "review" ? "All caught up" : "Room for what’s next",
        ),
      );
    column.append(heading, cards);
    fragment.append(column);
  }
  board.replaceChildren(fragment);
  countLabel.textContent = `${visible.length} fictional chat${visible.length === 1 ? "" : "s"}`;
  undoButton.disabled = history.length === 0;
  updateFilterButtons();
  if (focusId)
    board
      .querySelector(`[data-id="${focusId}"] select`)
      ?.focus({ preventScroll: true });
}

function moveChat(identity, laneId, restoreFocus = false) {
  const chat = chats.find((item) => item.id === identity);
  const lane = lanes.find((item) => item.id === laneId);
  if (!chat || !lane || chat.lane === laneId) return;
  remember();
  chat.lane = laneId;
  chat.updated = ++revision;
  chat.age = "Just now";
  render(restoreFocus ? identity : undefined);
  announce(`Moved ${chat.title} to ${lane.name}. This is demo data only.`);
}

document.querySelectorAll("[data-provider]").forEach((button) => {
  button.addEventListener("click", () => {
    providerFilter = button.dataset.provider;
    render();
    announce(
      `${matchingChats().length} fictional chats match the provider filter.`,
    );
  });
});
document.querySelectorAll("[data-location]").forEach((button) => {
  button.addEventListener("click", () => {
    locationFilter = button.dataset.location;
    render();
    announce(
      `${matchingChats().length} fictional chats match the location filter.`,
    );
  });
});
searchInput.addEventListener("input", () => {
  clearTimeout(searchTimeout);
  const apply = () => {
    query = searchInput.value;
    render();
    announce(`${matchingChats().length} fictional chats match your search.`);
  };
  if (!searchInput.value) apply();
  else searchTimeout = setTimeout(apply, 180);
});
board.addEventListener("change", (event) => {
  if (event.target.matches("select"))
    moveChat(
      event.target.closest("[data-id]").dataset.id,
      event.target.value,
      true,
    );
});
board.addEventListener("click", (event) => {
  const done = event.target.closest("[data-action='done']");
  if (done) moveChat(done.closest("[data-id]").dataset.id, "done", true);
  const clear = event.target.closest("[data-clear-lane]");
  if (clear) {
    const identities = new Set(
      matchingChats()
        .filter((chat) => chat.lane === clear.dataset.clearLane)
        .map((chat) => chat.id),
    );
    if (!identities.size) return;
    remember();
    chats = chats.filter((chat) => !identities.has(chat.id));
    render();
    undoButton.focus({ preventScroll: true });
    announce(`Cleared ${identities.size} fictional cards. Undo restores them.`);
  }
});
board.addEventListener("pointerover", (event) => {
  activeCard = event.target.closest("[data-id]")?.dataset.id ?? null;
});
board.addEventListener("pointerleave", () => {
  activeCard = null;
});
board.addEventListener("focusin", (event) => {
  activeCard = event.target.closest("[data-id]")?.dataset.id ?? null;
});
board.addEventListener("dragstart", (event) => {
  if (event.target.closest("select, button")) {
    event.preventDefault();
    return;
  }
  const card = event.target.closest("[data-id]");
  if (!card) return;
  event.dataTransfer.setData("text/plain", card.dataset.id);
  event.dataTransfer.effectAllowed = "move";
  card.classList.add("is-dragging");
});
board.addEventListener("dragover", (event) => {
  const column = event.target.closest("[data-lane]");
  if (!column) return;
  event.preventDefault();
  event.dataTransfer.dropEffect = "move";
  column.classList.add("drag-over");
});
board.addEventListener("dragleave", (event) => {
  const column = event.target.closest("[data-lane]");
  if (column && !column.contains(event.relatedTarget))
    column.classList.remove("drag-over");
});
board.addEventListener("drop", (event) => {
  const column = event.target.closest("[data-lane]");
  if (!column) return;
  event.preventDefault();
  moveChat(event.dataTransfer.getData("text/plain"), column.dataset.lane);
});
board.addEventListener("dragend", () => {
  board
    .querySelectorAll(".is-dragging, .drag-over")
    .forEach((node) => node.classList.remove("is-dragging", "drag-over"));
});
undoButton.addEventListener("click", () => {
  if (!history.length) return;
  cancelTurns();
  chats = history.pop();
  render();
  announce("Restored the previous demo board action.");
});
document.addEventListener("keydown", (event) => {
  if (
    !activeCard ||
    event.target.closest("input, select, textarea, [contenteditable='true']") ||
    event.metaKey ||
    event.ctrlKey ||
    event.altKey
  )
    return;
  if (event.key.toLowerCase() === "c") {
    event.preventDefault();
    moveChat(activeCard, "done", true);
  }
});
document.querySelector("#reset-demo").addEventListener("click", () => {
  cancelTurns();
  clearTimeout(searchTimeout);
  chats = structuredClone(initialChats);
  history = [];
  revision = 8;
  activeCard = null;
  providerFilter = "all";
  locationFilter = "all";
  query = "";
  searchInput.value = "";
  render();
  announce("Reset the fictional demo board. No real chats were involved.");
});
document.querySelector("#simulate-turn").addEventListener("click", () => {
  remember();
  const identity = `demo-simulated-${++simulatedTurns}`;
  const chat = {
    id: identity,
    provider: simulatedTurns % 2 ? "codex" : "claude",
    title: "A fresh idea, ready for review",
    project: "sample-app",
    lane: "progress",
    location: "local",
    age: "Just now",
    space: "3 MB",
    updated: ++revision,
  };
  chats.push(chat);
  providerFilter = "all";
  locationFilter = "all";
  query = "";
  searchInput.value = "";
  clearTimeout(searchTimeout);
  render();
  announce(
    "A fictional turn is In Progress. It will move to In Review in a moment; no AI request is made.",
  );
  const timer = setTimeout(() => {
    turnTimers.delete(timer);
    const current = chats.find((item) => item.id === identity);
    if (!current || current.lane !== "progress") return;
    current.lane = "review";
    current.updated = ++revision;
    render();
    announce("The fictional turn finished and moved to In Review.");
  }, 2200);
  turnTimers.add(timer);
});
document
  .querySelector("#copy-install")
  .addEventListener("click", async (event) => {
    const button = event.currentTarget;
    const commands =
      "git clone https://github.com/akzarma/threadboard.git\ncd threadboard\n./scripts/install-macos.sh";
    try {
      await navigator.clipboard.writeText(commands);
      button.textContent = "Copied ✓";
      announce("Copied the source installation commands.");
    } catch {
      button.textContent = "Select commands below";
      const selection = window.getSelection();
      const range = document.createRange();
      range.selectNodeContents(
        document.querySelector(".install-terminal code"),
      );
      selection.removeAllRanges();
      selection.addRange(range);
    }
  });
render();
