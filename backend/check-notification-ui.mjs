import assert from "node:assert/strict";
const handlers = {},
  root = { innerHTML: "" },
  toast = { style: {}, textContent: "" };
const modal = {
  innerHTML: "",
  open: false,
  showModal() {
    this.open = true;
  },
  close() {
    this.open = false;
  },
};
globalThis.document = {
  visibilityState: "visible",
  querySelector: (s) =>
    s === "#app"
      ? root
      : s === "#modal"
        ? modal
        : s === "#toast"
          ? toast
          : null,
  addEventListener: (event, handler) => (handlers[event] = handler),
};
const memory = () => {
  const map = new Map();
  return {
    getItem: (k) => map.get(k) || null,
    setItem: (k, v) => map.set(k, v),
    removeItem: (k) => map.delete(k),
  };
};
globalThis.localStorage = memory();
globalThis.sessionStorage = memory();
globalThis.window = {
  SQUASH_CONFIG: {
    url: "https://example.test",
    anonKey: "public",
    vapidPublicKey: "public",
  },
};
globalThis.location = new URL("https://example.test/squash-place/");
globalThis.setInterval = () => 0;
globalThis.setTimeout = () => 0;
const player = { id: "alex", name: "Алекс", avatar: "😎", admin: true };
const state = {
  version: 0,
  players: [
    player,
    { id: "andrey", name: "Андрей", avatar: "🥷", admin: false },
  ],
  sessions: [],
  matches: [],
};
const notification = {
  id: "notification-1",
  kind: "invitation",
  title: "Приглашение на игру",
  body: "Андрей приглашает на игру",
  created_at: new Date().toISOString(),
  read_at: null,
  data: {},
};
const calls = [];
const games = [];
globalThis.fetch = async (url, options) => {
  const args = JSON.parse(options.body);
  calls.push({ url, args });
  if (url.endsWith("sp_login")) return Response.json("token");
  if (url.endsWith("sp_read"))
    return Response.json({ state: structuredClone(state), player });
  if (url.endsWith("sp_notification_feed"))
    return Response.json({
      items: [notification],
      preferences: { invitation: true, training: true, result: true },
      deviceEnabled: false,
      games: structuredClone(games),
    });
  if (url.endsWith("sp_plan_game")) {
    games.push({
      id: args.p_id,
      organizer: "alex",
      recipients: args.p_recipients,
      starts_at: args.p_starts_at,
      place: args.p_place,
      version: 1,
      status: "planned",
      remind_day: args.p_remind_day,
      remind_hour: args.p_remind_hour,
    });
    return Response.json(args.p_id);
  }
  if (url.endsWith("sp_update_planned_game")) {
    const game = games.find((g) => g.id === args.p_id);
    assert.equal(game.version, args.p_version);
    Object.assign(game, {
      recipients: args.p_recipients,
      starts_at: args.p_starts_at,
      place: args.p_place,
      remind_day: args.p_remind_day,
      remind_hour: args.p_remind_hour,
      version: game.version + 1,
    });
    return new Response(null, { status: 204 });
  }
  if (url.endsWith("sp_cancel_planned_game")) {
    const game = games.find((g) => g.id === args.p_id);
    assert.equal(game.version, args.p_version);
    game.status = "cancelled";
    game.version++;
    return new Response(null, { status: 204 });
  }
  if (url.endsWith("sp_write")) {
    Object.assign(state, structuredClone(args.p_state));
    state.version++;
    const session = state.sessions.at(-1);
    if (session.plannedGame)
      games.find((g) => g.id === session.plannedGame).status = "started";
    return new Response(null, { status: 204 });
  }
  if (
    url.endsWith("sp_notification_preferences_v2") ||
    url.endsWith("sp_read_notification")
  )
    return new Response(null, { status: 204 });
  throw Error("Unexpected RPC " + url);
};
globalThis.FormData = class {
  constructor(form) {
    this.data = form.data;
  }
  get(k) {
    return this.data[k] ?? null;
  }
  getAll(k) {
    return this.data[k] ?? [];
  }
  has(k) {
    return k in this.data;
  }
};
let permissionRequests = 0;
const registration = {
  pushManager: {
    async getSubscription() {
      return null;
    },
  },
};
Object.defineProperty(globalThis, "navigator", {
  configurable: true,
  value: {
    userAgent: "iPhone",
    standalone: true,
    onLine: true,
    serviceWorker: {
      register: () => Promise.resolve(registration),
      ready: Promise.resolve(registration),
    },
  },
});
globalThis.PushManager = class {};
globalThis.Notification = {
  permission: "default",
  requestPermission() {
    permissionRequests++;
    throw Error("Permission requested without a tap");
  },
};
await import("../app.js");
const submit = (id, data, dataset = {}) =>
  handlers.submit({
    preventDefault() {},
    target: { id, data, dataset, querySelector: () => ({ disabled: false }) },
  });
const click = async (action, extra = {}) => {
  handlers.click({
    target: { closest: () => ({ dataset: { action, ...extra } }) },
  });
  await new Promise(setImmediate);
};
await submit("login", { name: "Алекс", pin: "123456" });
assert(root.innerHTML.includes("Пригласить на игру"));
assert(root.innerHTML.includes('data-action="push-later"'));
assert.equal(permissionRequests, 0);
await click("push-later");
assert(!root.innerHTML.includes('data-action="push-later"'));
await click("nav", { page: "home" });
assert(!root.innerHTML.includes('data-action="push-later"'));
assert.equal(localStorage.getItem("sp-push-prompt-dismissed:alex"), "yes");
await click("invite-game");
assert(modal.innerHTML.includes("datetime-local"));
await submit(
  "game-invite",
  {
    players: ["andrey"],
    startsAt: "2027-01-01T12:00",
    place: "Корт",
    remindDay: "on",
    remindHour: "on",
  },
  { id: "invite-1" },
);
const invite = calls.find((c) => c.url.endsWith("sp_plan_game"));
assert.deepEqual(invite.args.p_recipients, ["andrey"]);
assert.equal(invite.args.p_id, "invite-1");
assert.equal(modal.open, false);
assert(root.innerHTML.includes("Расписание"));
assert(root.innerHTML.includes("Корт"));
assert.equal(invite.args.p_remind_day, true);
await click("planned-edit", { id: "invite-1" });
assert(modal.innerHTML.includes("Изменить игру"));
await submit(
  "game-invite",
  {
    players: ["andrey"],
    startsAt: "2027-01-02T12:00",
    place: "Корт 2",
    remindHour: "on",
  },
  { id: "invite-1", version: "1" },
);
assert(root.innerHTML.includes("Корт 2"));
assert.equal(games[0].remind_day, false);
await click("planned-cancel", { id: "invite-1" });
await click("planned-cancel-confirm", { id: "invite-1" });
assert.equal(games[0].status, "cancelled");
const soon = new Date(Date.now() + 60000);
const localTime = new Date(soon.getTime() - soon.getTimezoneOffset() * 60000)
  .toISOString()
  .slice(0, 16);
await submit(
  "game-invite",
  { players: ["andrey"], startsAt: localTime, place: "Сегодня" },
  { id: "invite-2" },
);
await click("planned-start", { id: "invite-2" });
assert(modal.innerHTML.includes('data-planned-game="invite-2"'));
await submit(
  "start",
  {
    players: ["alex", "andrey"],
    date: new Date().toLocaleDateString("en-CA"),
    rotation: "round",
  },
  { plannedGame: "invite-2", historical: "false" },
);
assert.equal(state.sessions.at(-1).plannedGame, "invite-2");
assert(root.innerHTML.includes("Сохранить гейм"));
await click("notifications");
assert(root.innerHTML.includes("Андрей приглашает на игру"));
assert(root.innerHTML.includes("Какие push получать"));
await submit("notification-settings", { training: "on" });
const settings = calls.find((c) =>
  c.url.endsWith("sp_notification_preferences_v2"),
);
assert.equal(settings.args.p_invitation, false);
assert.equal(settings.args.p_training, true);
assert.equal(settings.args.p_result, false);
assert.equal(settings.args.p_celebration, false);
assert.equal(settings.args.p_reminder, false);
await click("notification-open", { id: "notification-1" });
assert(
  calls.some(
    (c) =>
      c.url.endsWith("sp_read_notification") &&
      c.args.p_id === "notification-1",
  ),
);
console.log(
  "PASS UI: onboarding, plan/edit/cancel games, reminder controls, start planned training, notification settings",
);
