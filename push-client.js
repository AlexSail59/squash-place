let workerRegistration;
export function registerPushWorker() {
  if (!globalThis.navigator?.serviceWorker) return Promise.resolve(null);
  if (!workerRegistration) {
    workerRegistration = navigator.serviceWorker
      .register(new URL("./sw.js", import.meta.url), { scope: "./" })
      .then(() => navigator.serviceWorker.ready)
      .catch((error) => {
        workerRegistration = null;
        throw error;
      });
  }
  return workerRegistration;
}
export function pushCapability() {
  const ios =
    /iPad|iPhone|iPod/.test(globalThis.navigator?.userAgent || "") ||
    (globalThis.navigator?.platform === "MacIntel" &&
      navigator.maxTouchPoints > 1);
  const standalone =
    globalThis.navigator?.standalone ||
    globalThis.matchMedia?.("(display-mode: standalone)").matches;
  if (ios && !standalone)
    return "Открой Squash Place с главного экрана iPhone, чтобы включить уведомления.";
  if (
    !globalThis.Notification ||
    !globalThis.PushManager ||
    !globalThis.navigator?.serviceWorker
  )
    return "Этот браузер не поддерживает push. На iPhone требуется iOS 16.4 или новее и запуск с главного экрана.";
  if (Notification.permission === "denied")
    return "Уведомления запрещены. Разреши их для Squash Place в настройках устройства.";
  return "";
}
export function shouldOfferPush({ playerId, deviceEnabled, dismissed }) {
  return (
    Boolean(playerId) &&
    !deviceEnabled &&
    !dismissed &&
    globalThis.Notification?.permission === "default" &&
    !pushCapability()
  );
}
export async function currentPushSubscription() {
  const registration = await registerPushWorker();
  return registration ? registration.pushManager.getSubscription() : null;
}
function applicationServerKey(value) {
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/");
  const bytes = atob(base64 + "=".repeat((4 - (base64.length % 4)) % 4));
  return Uint8Array.from(bytes, (c) => c.charCodeAt(0));
}
export async function enablePush(rpc, token, publicKey) {
  const reason = pushCapability();
  if (reason) throw Error(reason);
  // This request runs directly from the button tap, before any async registration.
  const permission = await Notification.requestPermission();
  if (permission !== "granted")
    throw Error("Разреши уведомления в системном запросе.");
  const registration = await registerPushWorker();
  let subscription = await registration.pushManager.getSubscription();
  if (!subscription)
    subscription = await registration.pushManager.subscribe({
      userVisibleOnly: true,
      applicationServerKey: applicationServerKey(publicKey),
    });
  try {
    await rpc("sp_push_subscribe", {
      p_token: token,
      p_subscription: subscription.toJSON(),
    });
  } catch (error) {
    await subscription.unsubscribe();
    throw error;
  }
}
export async function disablePush(rpc, token) {
  const subscription = await currentPushSubscription();
  if (!subscription) return;
  try {
    await rpc("sp_push_unsubscribe", {
      p_token: token,
      p_endpoint: subscription.endpoint,
    });
  } finally {
    await subscription.unsubscribe();
  }
}
