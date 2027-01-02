// SmileYobu · Edge Function "apple": ends "Sign in with Apple" when an account is deleted (Apple's rule).
//
//   App (just signed in with Apple)  {action:"save", code}
//        Exchanges Apple's one-time code for a token and keeps it (table apple_tokens, server only).
//   Database (account deleted)       {action:"revoke"} with header x-push-secret
//        Tells Apple to end the sign-in of every deleted account, then removes the token.
//
// Secrets (Supabase → Edge Functions → Secrets):
//   APPLE_SIGNIN_KEY      the whole text of the .p8 file of the key with "Sign in with Apple"
//   APPLE_SIGNIN_KEY_ID   the 10 letters and numbers of that key
//   PUSH_SECRET           already there
// "Verify JWT with legacy secret" must be OFF: the function checks the person or the secret itself.

import { createClient } from "npm:@supabase/supabase-js@2";

const TEAM_ID = "7MSY2YWYP2";            // public
const CLIENT_ID = "gm.smileyobu.app";    // the Bundle ID
const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const KEY = Deno.env.get("APPLE_SIGNIN_KEY") ?? "";
const KEY_ID = (Deno.env.get("APPLE_SIGNIN_KEY_ID") ?? "").trim();
const PUSH_SECRET = Deno.env.get("PUSH_SECRET") ?? "";
const db = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const b64url = (data: ArrayBuffer | string) => {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data);
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

// Apple's "client secret": a short-lived ticket signed with our key.
async function clientSecret(): Promise<string> {
  if (!KEY || !KEY_ID) throw new Error("APPLE_SIGNIN_KEY or APPLE_SIGNIN_KEY_ID is missing");
  const pem = KEY.replace(/-----[^-]+-----/g, "").replace(/\\n/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: "ES256", kid: KEY_ID }));
  const body = b64url(JSON.stringify({ iss: TEAM_ID, iat: now, exp: now + 600, aud: "https://appleid.apple.com", sub: CLIENT_ID }));
  const signed = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(`${head}.${body}`));
  return `${head}.${body}.${b64url(signed)}`;
}

async function askApple(path: string, fields: Record<string, string>) {
  return await fetch(`https://appleid.apple.com/auth/${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: CLIENT_ID, client_secret: await clientSecret(), ...fields }),
  });
}

async function save(req: Request, code: string) {
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ") || !code) return json({ error: "Please sign in" }, 401);
  const r = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
    headers: { Authorization: auth, apikey: req.headers.get("apikey") || ANON } });
  const user = r.ok ? await r.json().catch(() => null) : null;
  if (!user?.id) return json({ error: "Please sign in" }, 401);

  const a = await askApple("token", { grant_type: "authorization_code", code });
  const t = await a.json().catch(() => ({}));
  if (!a.ok || !t.refresh_token || !t.id_token) throw new Error(`Apple token: ${a.status} ${t.error ?? ""}`);
  // The code must belong to the same Apple account as the person who is signed in.
  const part = String(t.id_token).split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
  const sub = JSON.parse(atob(part)).sub;
  const own = (user.identities ?? []).some((i: Record<string, any>) =>
    i.provider === "apple" && (i.identity_data?.sub ?? i.id) === sub);
  if (!own) return json({ error: "Another Apple account" }, 403);

  const { error } = await db.from("apple_tokens").upsert(
    { user_id: user.id, refresh_token: t.refresh_token, saved_at: new Date().toISOString(), revoke_at: null, tries: 0, last_error: null });
  if (error) throw error;
  return json({ ok: true });
}

async function revoke() {
  const { data, error } = await db.from("apple_tokens").select("user_id, refresh_token, tries")
    .not("revoke_at", "is", null).lt("tries", 48).limit(50);
  if (error) throw error;
  let ended = 0, failed = 0;
  for (const row of data ?? []) {
    let problem = "";
    try {
      const a = await askApple("revoke", { token: row.refresh_token, token_type_hint: "refresh_token" });
      if (!a.ok) problem = `${a.status} ${(await a.text()).slice(0, 200)}`;
    } catch (e) {
      problem = (e as Error).message;
    }
    if (problem) {
      failed++;
      console.error(`Apple revoke: ${problem}`);
      await db.from("apple_tokens").update({ tries: row.tries + 1, last_error: problem }).eq("user_id", row.user_id);
    } else {
      ended++;
      await db.from("apple_tokens").delete().eq("user_id", row.user_id);
    }
  }
  return json({ ended, failed });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const b = await req.json().catch(() => ({}));
    if (b.action === "save") return await save(req, String(b.code ?? ""));
    if (b.action === "revoke") {
      if (!PUSH_SECRET || req.headers.get("x-push-secret") !== PUSH_SECRET) return json({ error: "forbidden" }, 403);
      return await revoke();
    }
    return json({ error: "Unknown action" }, 400);
  } catch (e) {
    console.error(`apple error: ${(e as Error).message}`);
    return json({ error: "Not possible right now" }, 502);
  }
});
