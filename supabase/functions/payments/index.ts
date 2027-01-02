// SmileYobu · Edge Function "payments": Modem Pay mobile money and bank card.
//
//   App (signed-in customer)  {action:"create", delivery_id}  → {link, test}
//        Creates a Modem Pay payment for the delivery's fee and returns the checkout link.
//        With {kind:"second_try"}: the extra charge for a second try (SQL 048).
//   Modem Pay (webhook)       POST with header x-modem-signature
//        Signature checked (HMAC-SHA512 of the raw body with MODEMPAY_WEBHOOK_SECRET);
//        charge.succeeded → the delivery is marked paid automatically.
//   Database (on cancel)      {action:"refund", payment_id} with header x-push-secret
//        Asks Modem Pay to refund the payment (allowed within 48 hours of paying).
//
// Secrets (Supabase → Edge Functions → Secrets):
//   MODEMPAY_SECRET_KEY       test key while testing (no real money), later the live key
//   MODEMPAY_WEBHOOK_SECRET   Modem Pay dashboard → Developers → Webhooks (test mode has its own)
//   PUSH_SECRET               already there (used by the "push" function)
// "Verify JWT with legacy secret" must be OFF: Modem Pay's webhook carries no Supabase token.

import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const MP_KEY = Deno.env.get("MODEMPAY_SECRET_KEY") ?? "";
const MP_HOOK = Deno.env.get("MODEMPAY_WEBHOOK_SECRET") ?? "";
const PUSH_SECRET = Deno.env.get("PUSH_SECRET") ?? "";
const MP_API = "https://api.modempay.com/v1";
const TEST = MP_KEY.includes("_test_"); // sk_test_… or a restricted test key
const db = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function userId(req: Request): Promise<string | null> {
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return null;
  const r = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
    headers: { Authorization: auth, apikey: req.headers.get("apikey") || ANON },
  });
  if (!r.ok) return null;
  const u = await r.json().catch(() => null);
  return u?.id ?? null;
}

async function modem(path: string, body: unknown) {
  const r = await fetch(`${MP_API}${path}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${MP_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok || data?.status === false) {
    throw new Error(data?.message ?? data?.error ?? `Modem Pay error ${r.status}`);
  }
  return data;
}

function hex(buf: ArrayBuffer) {
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function validSignature(raw: Uint8Array, signature: string) {
  if (!MP_HOOK || !/^[0-9a-f]{128}$/i.test(signature)) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(MP_HOOK),
    { name: "HMAC", hash: "SHA-512" }, false, ["sign"]);
  const expected = hex(await crypto.subtle.sign("HMAC", key, raw));
  const got = signature.toLowerCase();
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ got.charCodeAt(i);
  return diff === 0;
}

// ---- 1. Customer starts a payment -------------------------------------------------
async function create(req: Request, deliveryId: string, kind: string) {
  const uid = await userId(req);
  if (!uid) return json({ error: "Please sign in" }, 401);
  if (!MP_KEY) return json({ error: "Card and mobile money payments are not switched on yet" }, 503);
  const { data: d } = await db.from("deliveries")
    .select("id, reference, customer_id, status, payment_status, payment_method_preference, estimated_fee_gmd, final_paid_gmd, food_gmd, fare_status, retry_method, retry_fee_gmd, retry_ready_at, retry_started_at, return_handed_at")
    .eq("id", deliveryId).maybeSingle();
  if (!d || d.customer_id !== uid) return json({ error: "Delivery not found" }, 404);
  const second = kind === "second_try";
  if (d.status === "cancelled") return json({ error: "This delivery is cancelled" }, 400);
  if (second) {
    if (d.status !== "not_available" || d.return_handed_at || d.retry_ready_at || d.retry_started_at || d.retry_method !== "online") {
      return json({ error: "The second try is no longer waiting for a payment" }, 400);
    }
    return await checkout(uid, d, Number(d.retry_fee_gmd ?? 0), "second_try");
  }
  if (d.payment_status === "paid") return json({ error: "Already paid" }, 400);
  if (d.payment_method_preference === "Cash") return json({ error: "This delivery is paid in cash" }, 400);
  if (d.fare_status === "awaiting_customer") return json({ error: "Please approve or decline the new price first" }, 400);
  // What is still to pay (after a price increase only the balance).
  let amount = Math.max(Number(d.estimated_fee_gmd) - Number(d.final_paid_gmd ?? 0), 0);
  // Food is paid together with its delivery, once (SQL 079).
  if (Number(d.final_paid_gmd ?? 0) === 0) amount += Number(d.food_gmd ?? 0);
  return await checkout(uid, d, amount, "delivery");
}

type Row = { id: string; reference: string; payment_method_preference: string };
async function checkout(uid: string, d: Row, amount: number, purpose: string) {
  if (!(amount > 0)) return json({ error: "Nothing to pay" }, 400);
  // A second try after a cash delivery: mobile money.
  const method = d.payment_method_preference === "Bank Card" ? "Bank Card" : "Mobile Money";

  // Reuse a recent unpaid checkout for the same amount AND the same method (customer tapped Pay twice).
  // A checkout made for mobile money is never reused for Bank Card, or the other way round.
  const { data: open } = await db.from("payments").select("payment_link, created_at")
    .eq("delivery_id", d.id).eq("status", "pending").eq("amount_gmd", amount).eq("test_mode", TEST)
    .eq("method", method).eq("purpose", purpose)
    .gte("created_at", new Date(Date.now() - 20 * 60_000).toISOString())
    .order("created_at", { ascending: false }).limit(1).maybeSingle();
  if (open?.payment_link) return json({ link: open.payment_link, test: TEST });

  const { data: p, error } = await db.from("payments").insert({
    delivery_id: d.id, customer_id: uid, method, purpose,
    amount_gmd: amount, test_mode: TEST,
  }).select("id").single();
  if (error) throw error;

  const card = method === "Bank Card";
  console.log(`modempay create ${d.reference}: ${purpose}, method ${method}, payment_methods ${card ? "card" : "all"}`);
  const intent = await modem("/payments", {
    data: {
      amount,
      currency: "GMD",
      title: `SmileYobu ${purpose === "second_try" ? "second try" : "delivery"} ${d.reference}`,
      description: `${purpose === "second_try" ? "Second try for delivery" : "Delivery"} ${d.reference}`,
      metadata: { payment_id: p.id, delivery_id: d.id, reference: d.reference },
      ...(card ? { payment_methods: ["card"] } : {}),
      callback_url: `${SUPABASE_URL}/functions/v1/payments`,
      from_sdk: false,
    },
  });
  const i = intent?.data ?? {};
  await db.from("payments").update({
    intent_id: i.id ?? null, intent_secret: i.intent_secret ?? null, payment_link: i.payment_link ?? null,
    // What we asked for (card only or all) and what Modem Pay answered – to check Bank Card problems.
    raw: { asked_payment_methods: card ? ["card"] : "all", function_version: "2027-01-01a", response: intent },
  }).eq("id", p.id);
  if (!i.payment_link) throw new Error("Modem Pay did not return a payment link");
  return json({ link: i.payment_link, test: TEST });
}

// ---- 1b. App asks "is it paid yet?" – we ask Modem Pay directly --------------------
// Backup for the webhook: GET /v1/payments/verify?intent_secret=… (status "successful").
// Asks Modem Pay about one of our payment rows; marks it paid if Modem Pay says so.
async function verifyPayment(p: { id: string; intent_secret: string; amount_gmd: number }): Promise<boolean> {
  const r = await fetch(`${MP_API}/payments/verify?intent_secret=${encodeURIComponent(p.intent_secret)}`, {
    headers: { Authorization: `Bearer ${MP_KEY}` },
  });
  const body = await r.json().catch(() => ({}));
  const i = body?.data ?? body;
  const status = String(i?.status ?? "").toLowerCase();
  console.log(`modempay verify ${p.id}: http ${r.status} status ${status}`);
  if (!["successful", "succeeded", "completed", "paid"].includes(status)) return false;
  const tx = Array.isArray(i?.transactions) ? i.transactions[0] ?? {} : (i?.transaction ?? {});
  const txId = tx.id ?? i?.transaction_id ?? null;
  const txRef = tx.transaction_reference ?? tx.reference ?? i?.transaction_reference ?? i?.reference ?? null;
  const { data, error } = await db.rpc("spectrum_payment_succeeded", {
    p_payment: p.id, p_amount: Number(i?.amount ?? p.amount_gmd),
    p_tx_id: txId === null ? null : String(txId), p_tx_ref: txRef === null ? null : String(txRef),
    p_paid_with: String(tx.payment_method ?? i?.payment_method ?? ""),
    p_test: i?.test_mode !== false, p_raw: body,
  });
  if (error) throw error;
  console.log(`modempay verify ${p.id}: ${JSON.stringify(data)}`);
  return true;
}

async function openPayments(filter: { delivery?: string; customer?: string; payment?: string }) {
  let q = db.from("payments").select("id, intent_secret, amount_gmd")
    .in("status", ["pending", "replaced"]).not("intent_secret", "is", null);
  if (filter.delivery) q = q.eq("delivery_id", filter.delivery);
  if (filter.customer) q = q.eq("customer_id", filter.customer);
  if (filter.payment) q = q.eq("id", filter.payment);
  const { data } = await q.order("created_at", { ascending: true }).limit(5);
  return data ?? [];
}

async function check(req: Request, deliveryId: string) {
  const uid = await userId(req);
  if (!uid) return json({ error: "Please sign in" }, 401);
  let paid = false; // every open checkout is checked: a second payment is refunded automatically
  for (const p of await openPayments({ delivery: deliveryId, customer: uid })) {
    if (await verifyPayment(p)) paid = true;
  }
  return json({ paid });
}

// ---- 2. Modem Pay tells us a payment went through -----------------------------------
async function webhook(raw: Uint8Array, signature: string) {
  if (!(await validSignature(raw, signature))) {
    // Signature did not match: the message itself is not trusted, but we ask Modem Pay
    // directly about the payment it names (safe – Modem Pay's own answer decides).
    console.error(`modempay webhook signature did not match (secret set: ${MP_HOOK.length > 0}, length ${signature.length}) – checking with Modem Pay instead`);
    try {
      const e = JSON.parse(new TextDecoder().decode(raw));
      const m = e?.payload?.metadata ?? {};
      const rows = m.payment_id ? await openPayments({ payment: String(m.payment_id) })
        : m.delivery_id ? await openPayments({ delivery: String(m.delivery_id) }) : [];
      for (const p of rows) await verifyPayment(p);
    } catch (err) {
      console.error(`modempay webhook check failed: ${(err as Error).message}`);
    }
    return json({ ok: true, checked: true });
  }
  const evt = JSON.parse(new TextDecoder().decode(raw));
  const pl = evt?.payload ?? {};
  console.log(`modempay event ${evt?.event} ${pl?.status ?? ""} ${pl?.transaction_reference ?? ""}`);
  if (evt?.event !== "charge.succeeded" || pl.status !== "completed") return json({ ok: true, ignored: evt?.event });

  // Find our payment row: metadata first, then the payment intent.
  const meta = pl.metadata ?? pl.payment_metadata ?? {};
  let paymentId: string | null = meta.payment_id ?? null;
  if (!paymentId && pl.payment_intent_id) {
    const { data } = await db.from("payments").select("id")
      .or(`intent_id.eq.${pl.payment_intent_id},intent_secret.eq.${pl.payment_intent_id}`).limit(1).maybeSingle();
    paymentId = data?.id ?? null;
  }
  if (!paymentId && meta.delivery_id) {
    const { data } = await db.from("payments").select("id").eq("delivery_id", meta.delivery_id)
      .eq("status", "pending").order("created_at", { ascending: false }).limit(1).maybeSingle();
    paymentId = data?.id ?? null;
  }
  if (!paymentId) {
    console.error("modempay: payment not matched", JSON.stringify(pl).slice(0, 500));
    return json({ ok: true, unmatched: true }); // 200 so Modem Pay stops retrying; it is in the logs
  }
  const { data, error } = await db.rpc("spectrum_payment_succeeded", {
    p_payment: paymentId, p_amount: Number(pl.amount), p_tx_id: pl.id ? String(pl.id) : null,
    p_tx_ref: (pl.transaction_reference ?? pl.reference) ? String(pl.transaction_reference ?? pl.reference) : null,
    p_paid_with: String(pl.payment_method ?? ""), p_test: pl.test_mode !== false, p_raw: evt,
  });
  if (error) throw error;
  return json({ ok: true, result: data });
}

// ---- 3. Refund after a cancellation (called by the database) -------------------------
async function refund(paymentId: string) {
  const { data: p } = await db.from("payments").select("*").eq("id", paymentId).maybeSingle();
  if (!p || p.status !== "refund_requested") return json({ ok: true, skipped: true });
  const rawData = p.raw?.data ?? p.raw?.payload ?? {};
  const ref = p.transaction_reference || p.transaction_id || rawData.transaction_reference || rawData.reference || rawData.id;
  let status = "refunded", message = "Refunded";
  try {
    if (!ref) throw new Error("No transaction reference to refund");
    // Modem Pay: POST /v1/transactions/refund {reference} – full refund when no amount is given,
    // part refund (price went down) with an amount.
    const part = p.refund_amount_gmd != null && Number(p.refund_amount_gmd) < Number(p.amount_gmd);
    const body: Record<string, unknown> = { reference: ref };
    if (part) body.amount = Number(p.refund_amount_gmd);
    await modem("/transactions/refund", { ...body, data: body });
  } catch (e) {
    status = "refund_failed";
    message = `${(e as Error).message}. Dispatch: refund it in the Modem Pay dashboard or send a payout.`;
    console.error(`modempay refund failed ${paymentId}: ${message}`);
  }
  const partRefund = p.refund_amount_gmd != null && Number(p.refund_amount_gmd) < Number(p.amount_gmd);
  await db.from("payments").update({
    // A part refund keeps the payment as paid (the rest still pays the delivery).
    status: partRefund && status === "refunded" ? "paid" : status,
    refund_message: partRefund && status === "refunded" ? `Part refund D${p.refund_amount_gmd} paid` : message,
    refunded_at: status === "refunded" ? new Date().toISOString() : null,
  }).eq("id", p.id);
  // The extra charge for a second try does not change the delivery's own payment.
  if (p.purpose === "second_try") return json({ ok: status === "refunded", message });
  await db.from("deliveries").update({
    refund_status: status === "refunded" ? (partRefund ? "part_refunded" : "refunded") : "failed",
    refunded_at: status === "refunded" ? new Date().toISOString() : null,
  }).eq("id", p.delivery_id);
  return json({ ok: status === "refunded", message });
}

// ---- Nightly: delete proof-of-delivery / parcel photos older than 90 days (saves storage) ----
// Called by the database every night (SQL 042). Only the "delivery-photos" folder; rider documents stay.
async function cleanupPhotos() {
  let removed = 0;
  for (let round = 0; round < 10; round++) {
    const { data, error } = await db.rpc("spectrum_old_delivery_photos", { p_days: 90, p_limit: 500 });
    if (error) throw error;
    const names = (data ?? []).map((r: { name: string }) => r.name).filter(Boolean);
    if (names.length === 0) break;
    const { error: e2 } = await db.storage.from("delivery-photos").remove(names);
    if (e2) throw e2;
    removed += names.length;
    if (names.length < 500) break;
  }
  console.log(`photo cleanup: removed ${removed}`);
  return json({ removed });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const signature = req.headers.get("x-modem-signature");
    if (signature !== null) return await webhook(new Uint8Array(await req.arrayBuffer()), signature);

    const b = await req.json().catch(() => ({}));
    if (b.action === "refund") {
      if (!PUSH_SECRET || req.headers.get("x-push-secret") !== PUSH_SECRET) return json({ error: "forbidden" }, 403);
      return await refund(String(b.payment_id ?? ""));
    }
    if (b.action === "cleanup_photos") {
      if (!PUSH_SECRET || req.headers.get("x-push-secret") !== PUSH_SECRET) return json({ error: "forbidden" }, 403);
      return await cleanupPhotos();
    }
    if (b.action === "check") return await check(req, String(b.delivery_id ?? ""));
    if (b.action === "create" || (!b.action && b.delivery_id)) {
      return await create(req, String(b.delivery_id ?? ""), String(b.kind ?? "delivery"));
    }
    return json({ error: "Unknown action" }, 400);
  } catch (e) {
    const message = (e as Error).message ?? String(e);
    console.error(`payments error: ${message}`);
    return json({ error: message }, 502);
  }
});
