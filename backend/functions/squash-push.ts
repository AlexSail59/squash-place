import webpush from "npm:web-push@3.6.7";

const project = Deno.env.get("SUPABASE_URL")!;
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const dispatchSecret = Deno.env.get("PUSH_DISPATCH_SECRET")!;
webpush.setVapidDetails(
  "https://alexsail59.github.io/squash-place/",
  Deno.env.get("VAPID_PUBLIC_KEY")!,
  Deno.env.get("VAPID_PRIVATE_KEY")!,
);

export function allowedEndpoint(endpoint: string): boolean {
  try {
    const url = new URL(endpoint);
    return (
      url.protocol === "https:" &&
      !url.username &&
      !url.password &&
      !url.port &&
      (url.hostname === "web.push.apple.com" ||
        url.hostname === "fcm.googleapis.com" ||
        url.hostname === "updates.push.services.mozilla.com" ||
        /^[a-z0-9-]+\.notify\.windows\.com$/.test(url.hostname))
    );
  } catch {
    return false;
  }
}

async function rpc(name: string, args: object) {
  const response = await fetch(`${project}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: serviceKey,
      Authorization: `Bearer ${serviceKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(15000),
  });
  if (!response.ok) throw new Error(`Database RPC ${name}: ${response.status}`);
  const body = await response.text();
  return body ? JSON.parse(body) : null;
}

export async function handler(request: Request): Promise<Response> {
  if (request.method !== "POST")
    return new Response("Method not allowed", { status: 405 });
  if (
    !dispatchSecret ||
    request.headers.get("x-push-secret") !== dispatchSecret
  )
    return new Response("Unauthorized", { status: 401 });
  const command = await request.json().catch(() => ({}));
  if (command.action === "self-test") {
    const peer = webpush.generateVAPIDKeys();
    const auth = btoa(
      String.fromCharCode(...crypto.getRandomValues(new Uint8Array(16))),
    )
      .replace(/\+/g, "-")
      .replace(/\//g, "_")
      .replace(/=+$/, "");
    const encrypted = webpush.generateRequestDetails(
      {
        endpoint: "https://web.push.apple.com/self-test",
        keys: { p256dh: peer.publicKey, auth },
      },
      JSON.stringify({ title: "Squash Place" }),
      { TTL: 60 },
    );
    return Response.json({
      encrypted: encrypted.body.length > 0,
      encoding: encrypted.headers["Content-Encoding"],
    });
  }
  let processed = 0;
  try {
    for (let pass = 0; pass < 3; pass++) {
      const deliveries = await rpc("sp_claim_push_batch", { p_limit: 20 });
      if (!deliveries.length) break;
      await Promise.all(
        deliveries.map(async (delivery: any) => {
          let status = 0;
          if (!allowedEndpoint(delivery.subscription.endpoint)) {
            status = 400;
          } else {
            try {
              const result = await webpush.sendNotification(
                delivery.subscription,
                JSON.stringify(delivery.payload),
                {
                  TTL: 86400,
                  urgency: "normal",
                  timeout: 10000,
                },
              );
              status = result.statusCode;
            } catch (error) {
              status =
                Number((error as { statusCode?: number }).statusCode) || 0;
            }
          }
          await rpc("sp_finish_push", {
            p_id: delivery.id,
            p_lease: delivery.lease,
            p_status: status,
          });
          processed++;
        }),
      );
    }
    return Response.json({ processed });
  } catch {
    // The lease expires and cron retries. Subscription endpoints and keys never enter logs.
    console.error("Push processing deferred");
    return Response.json({ error: "Delivery deferred" }, { status: 503 });
  }
}
Deno.serve(handler);
