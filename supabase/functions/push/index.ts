// SmileYobu · Edge Function "push": sends a notification to every phone of one person
// through Firebase Cloud Messaging (HTTP v1). Called only by the database (see the SQL
// 202611260017_pilot_push_notifications.sql), which sends the shared secret.
//
// Secrets (Supabase → Edge Functions → Secrets):
//   FIREBASE_SERVICE_ACCOUNT  the whole JSON file downloaded from Firebase (service account key)
//   PUSH_SECRET               the value shown by the SQL check query
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase automatically.

import { createClient } from "npm:@supabase/supabase-js@2";

const serviceAccount = JSON.parse(Deno.env.get("FIREBASE_SERVICE_ACCOUNT") ?? "{}");
const pushSecret = Deno.env.get("PUSH_SECRET") ?? "";
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

let cachedToken: { value: string; expires: number } | null = null;

function base64url(data: ArrayBuffer | Uint8Array | string): string {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data);
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

// A short-lived Google access token, signed with the service account's private key.
async function googleAccessToken(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedToken && cachedToken.expires > now + 60) return cachedToken.value;
  const header = base64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = base64url(JSON.stringify({
    iss: serviceAccount.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const pem = String(serviceAccount.private_key ?? "")
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${claims}`));
  const jwt = `${header}.${claims}.${base64url(signature)}`;
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: jwt }),
  });
  const json = await response.json();
  if (!response.ok) throw new Error(`Google token error: ${JSON.stringify(json)}`);
  cachedToken = { value: json.access_token, expires: now + (json.expires_in ?? 3600) };
  return cachedToken.value;
}

Deno.serve(async (req) => {
  if (!pushSecret || req.headers.get("x-push-secret") !== pushSecret) {
    return new Response("Not allowed", { status: 401 });
  }
  try {
    const { user_id, title, body, data } = await req.json();
    const { data: rows, error } = await db.from("push_tokens").select("token").eq("user_id", user_id);
    if (error) throw error;
    if (!rows || rows.length === 0) return Response.json({ sent: 0 });

    const accessToken = await googleAccessToken();
    // FCM data values must be text.
    const textData: Record<string, string> = {};
    for (const [k, v] of Object.entries(data ?? {})) textData[k] = String(v);
    // Progress of one delivery or trip (SQL 064): the new notification takes the place of the old one.
    const thread = textData.thread ? textData.thread.slice(0, 60) : "";

    let sent = 0;
    const errors: string[] = []; // short reasons, without the address of the phone
    for (const { token } of rows) {
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`, {
          method: "POST",
          headers: { "Content-Type": "application/json", Authorization: `Bearer ${accessToken}` },
          body: JSON.stringify({
            message: {
              token,
              notification: { title, body },
              data: textData,
              android: { priority: "HIGH", notification: { ...(thread ? { tag: thread } : {}), channel_id: "smileyobu_alerts", sound: "default", default_vibrate_timings: true, notification_priority: "PRIORITY_HIGH", visibility: "PUBLIC" } },
              // iPhone: with sound, and straight away.
              apns: { headers: { "apns-priority": "10", ...(thread ? { "apns-collapse-id": thread } : {}) }, payload: { aps: { sound: "default" } } },
            },
          }),
        });
      if (response.ok) {
        sent++;
      } else {
        const text = await response.text();
        // The app was removed or the phone signed out: forget this phone.
        if (response.status === 404 || text.includes("UNREGISTERED")) {
          await db.from("push_tokens").delete().eq("token", token);
        }
        console.error("FCM error", response.status, text);
        const code = text.match(/"errorCode":\s*"([A-Z_]+)"/)?.[1] ?? text.match(/"status":\s*"([A-Z_]+)"/)?.[1] ?? "";
        errors.push(`${response.status} ${code}`.trim());
      }
    }
    return Response.json(errors.length ? { sent, errors } : { sent });
  } catch (e) {
    console.error(e);
    return new Response(String(e), { status: 500 });
  }
});
