self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", (event) =>
  event.waitUntil(self.clients.claim()),
);
self.addEventListener("push", (event) => {
  let payload = {};
  try {
    payload = event.data?.json() || {};
  } catch {}
  event.waitUntil(
    self.registration.showNotification(payload.title || "Squash Place", {
      body: payload.body || "В Squash Place появилось новое уведомление.",
      icon: new URL("assets/icon-192.png", self.registration.scope).href,
      badge: new URL("assets/icon-192.png", self.registration.scope).href,
      tag: payload.tag || "squash-place",
      data: { url: payload.url || self.registration.scope },
    }),
  );
});
self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const target = new URL(
    event.notification.data?.url || self.registration.scope,
    self.registration.scope,
  );
  const scope = new URL(self.registration.scope);
  if (
    target.origin !== scope.origin ||
    !target.pathname.startsWith(scope.pathname)
  )
    return;
  event.waitUntil(
    (async () => {
      const windows = await self.clients.matchAll({
        type: "window",
        includeUncontrolled: true,
      });
      const existing = windows.find((client) =>
        new URL(client.url).pathname.startsWith(scope.pathname),
      );
      if (existing) {
        await existing.navigate(target.href);
        return existing.focus();
      }
      return self.clients.openWindow(target.href);
    })(),
  );
});
