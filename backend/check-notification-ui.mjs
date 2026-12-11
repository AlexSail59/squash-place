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
    });
  if (url.endsWith("sp_invite_to_game")) return Response.json(args.p_id);
  if (
    url.endsWith("sp_notification_preferences") ||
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
  { players: ["andrey"], startsAt: "2027-01-01T12:00", place: "Корт" },
  { id: "invite-1" },
);
const invite = calls.find((c) => c.url.endsWith("sp_invite_to_game"));
assert.deepEqual(invite.args.p_recipients, ["andrey"]);
assert.equal(invite.args.p_id, "invite-1");
assert.equal(modal.open, false);
await click("notifications");
assert(root.innerHTML.includes("Андрей приглашает на игру"));
assert(root.innerHTML.includes("Какие push получать"));
await submit("notification-settings", { training: "on" });
const settings = calls.find((c) =>
  c.url.endsWith("sp_notification_preferences"),
);
assert.equal(settings.args.p_invitation, false);
assert.equal(settings.args.p_training, true);
assert.equal(settings.args.p_result, false);
await click("notification-open", { id: "notification-1" });
assert(
  calls.some(
    (c) =>
      c.url.endsWith("sp_read_notification") &&
      c.args.p_id === "notification-1",
  ),
);
console.log(
  "PASS UI: push onboarding after login, no automatic OS prompt, Later persists, game invitations and settings",
);
