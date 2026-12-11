import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";
import vm from "node:vm";

// Exercise the deployed handler while replacing only the external push transport.
const workerSource = readFileSync(
  new URL("./functions/squash-push.ts", import.meta.url),
  "utf8",
);
const environment = {
  SUPABASE_URL: "https://database.example",
  SUPABASE_SERVICE_ROLE_KEY: "private-service-key",
  PUSH_DISPATCH_SECRET: "worker-secret",
  VAPID_PUBLIC_KEY: "public",
  VAPID_PRIVATE_KEY: "private",
};
let messages = [],
  finished = [],
  claims = 0,
  sendCount = 0;
globalThis.Deno = { env: { get: (key) => environment[key] }, serve() {} };
globalThis.__webpush = {
  setVapidDetails() {},
  async sendNotification(subscription) {
    sendCount++;
    if (subscription.endpoint.endsWith("/gone")) throw { statusCode: 410 };
    if (subscription.endpoint.endsWith("/offline"))
      throw new Error("Network unavailable");
    return { statusCode: 201 };
  },
};
globalThis.fetch = async (url, request) => {
  assert.equal(request.headers.apikey, "private-service-key");
  if (url.endsWith("sp_claim_push_batch"))
    return Response.json(claims++ ? [] : messages);
  if (url.endsWith("sp_finish_push")) {
    finished.push(JSON.parse(request.body));
    return new Response(null, { status: 204 });
  }
  throw Error("Unexpected RPC");
};
const executable = stripTypeScriptTypes(
  workerSource.replace(
    /import webpush from [^;]+;/,
    "const webpush = globalThis.__webpush;",
  ),
);
const worker = await import(
  "data:text/javascript;base64," + Buffer.from(executable).toString("base64")
);
assert(worker.allowedEndpoint("https://web.push.apple.com/valid"));
assert(worker.allowedEndpoint("https://fcm.googleapis.com/valid"));
assert(!worker.allowedEndpoint("http://127.0.0.1/internal"));
assert(
  !worker.allowedEndpoint(
    "https://web.push.apple.com.attacker.example/invalid",
  ),
);
assert(!worker.allowedEndpoint("https://web.push.apple.com:8443/invalid"));
assert.equal(
  (
    await worker.handler(
      new Request("https://worker.example", { method: "POST" }),
    )
  ).status,
  401,
);
assert.equal(claims, 0);
messages = ["valid", "gone", "offline", "unsafe"].map((kind, i) => ({
  id: i + 1,
  lease: "lease-" + i,
  subscription: {
    endpoint:
      kind === "unsafe"
        ? "http://127.0.0.1/internal"
        : "https://web.push.apple.com/" + kind,
  },
  payload: { title: "Squash Place", body: "Test", tag: "event-" + i },
}));
const response = await worker.handler(
  new Request("https://worker.example", {
    method: "POST",
    headers: { "x-push-secret": "worker-secret" },
  }),
);
assert.equal(response.status, 200);
assert.equal((await response.json()).processed, 4);
assert.equal(sendCount, 3);
assert.deepEqual(
  finished.sort((a, b) => a.p_id - b.p_id).map((x) => x.p_status),
  [201, 410, 0, 400],
);
console.log(
  "PASS worker: authorization, safe destinations, delivery, expired subscription, network retry",
);

const events = {},
  displayed = [],
  navigations = [];
let focused = false,
  opened = false;
const scope = "https://alexsail59.github.io/squash-place/";
const self = {
  addEventListener: (name, fn) => (events[name] = fn),
  registration: {
    scope,
    async showNotification(title, options) {
      displayed.push({ title, ...options });
    },
  },
  clients: {
    async matchAll() {
      return [
        {
          url: scope,
          async navigate(url) {
            navigations.push(url);
          },
          async focus() {
            focused = true;
          },
        },
      ];
    },
    async openWindow() {
      opened = true;
    },
  },
};
vm.runInNewContext(readFileSync(new URL("../sw.js", import.meta.url), "utf8"), {
  self,
  URL,
});
let pending;
events.push({
  data: {
    json: () => ({
      title: "Матч завершён",
      body: "3:1",
      url: scope + "#notification=123",
    }),
  },
  waitUntil(p) {
    pending = p;
  },
});
await pending;
assert.equal(displayed[0].title, "Матч завершён");
events.push({
  data: {
    json() {
      throw Error("Malformed payload");
    },
  },
  waitUntil(p) {
    pending = p;
  },
});
await pending;
assert.equal(displayed[1].title, "Squash Place");
events.notificationclick({
  notification: { close() {}, data: { url: scope + "#notification=123" } },
  waitUntil(p) {
    pending = p;
  },
});
await pending;
assert(focused);
assert.equal(navigations[0], scope + "#notification=123");
assert(!opened);
events.notificationclick({
  notification: { close() {}, data: { url: "https://attacker.example/" } },
  waitUntil() {
    throw Error("Unsafe URL opened");
  },
});
console.log(
  "PASS service worker: visible push, malformed payload fallback, click opens app, external navigation rejected",
);

// The operating system permission prompt must run before the first await.
const callOrder = [];
const subscription = {
  endpoint: "https://web.push.apple.com/client",
  toJSON: () => ({ endpoint: "client" }),
  async unsubscribe() {
    callOrder.push("unsubscribe");
  },
};
const registration = {
  pushManager: {
    async getSubscription() {
      return null;
    },
    async subscribe(options) {
      assert(options.userVisibleOnly);
      callOrder.push("subscribe");
      return subscription;
    },
  },
};
Object.defineProperty(globalThis, "navigator", {
  configurable: true,
  value: {
    userAgent: "test",
    serviceWorker: {
      register() {
        callOrder.push("register");
        return Promise.resolve(registration);
      },
      ready: Promise.resolve(registration),
    },
  },
});
globalThis.PushManager = class {};
globalThis.Notification = {
  permission: "default",
  requestPermission() {
    callOrder.push("permission");
    return Promise.resolve("granted");
  },
};
const client = await import("../push-client.js");
const offer = { playerId: "alex", deviceEnabled: false, dismissed: false };
assert(client.shouldOfferPush(offer));
assert(!client.shouldOfferPush({ ...offer, playerId: null }));
assert(!client.shouldOfferPush({ ...offer, deviceEnabled: true }));
assert(!client.shouldOfferPush({ ...offer, dismissed: true }));
Notification.permission = "denied";
assert(!client.shouldOfferPush(offer));
Notification.permission = "granted";
assert(!client.shouldOfferPush(offer));
Notification.permission = "default";
await client.enablePush(
  async (name, args) => {
    assert.equal(name, "sp_push_subscribe");
    assert.equal(args.p_token, "session");
    callOrder.push("save");
  },
  "session",
  "B".repeat(87),
);
assert.deepEqual(callOrder.slice(0, 4), [
  "permission",
  "register",
  "subscribe",
  "save",
]);
console.log(
  "PASS push client: permission from tap, userVisibleOnly subscription, server binding",
);
