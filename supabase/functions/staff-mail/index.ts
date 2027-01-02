// SmileYobu · Edge Function "staff-mail": sends an email to Dispatch (new rider application, new sign-up).
// Called only by the database (SQL 070), with the same shared secret as the function "push".
//
// Secrets (Supabase → Edge Functions → Secrets):
//   BREVO_API_KEY   an API key made in Brevo (SMTP & API → API keys). Never in a chat or on GitHub.
//   PUSH_SECRET     is there already (function "push")
// Turn "Verify JWT" off for this function.

const secret = Deno.env.get("PUSH_SECRET") ?? "";

Deno.serve(async (req) => {
  if (!secret || req.headers.get("x-push-secret") !== secret) return new Response("Not allowed", { status: 401 });
  const key = (Deno.env.get("BREVO_API_KEY") ?? "").trim();
  if (!key) return Response.json({ sent: 0, error: "The secret BREVO_API_KEY is missing" }, { status: 503 });
  try {
    const { to, subject, text } = await req.json();
    const addresses = (Array.isArray(to) ? to : []).map((a) => String(a).trim())
      .filter((a) => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(a)).slice(0, 20);
    let sent = 0;
    const errors: string[] = [];
    for (const email of addresses) { // one email for each person: nobody sees the other addresses
      const r = await fetch("https://api.brevo.com/v3/smtp/email", {
        method: "POST",
        headers: { "api-key": key, "Content-Type": "application/json", Accept: "application/json" },
        body: JSON.stringify({
          sender: { name: "SmileYobu", email: "no-reply@smileyobu.com" },
          to: [{ email }],
          subject: String(subject ?? "SmileYobu").replace(/\s+/g, " ").slice(0, 150),
          textContent: String(text ?? "").slice(0, 4000),
        }),
      });
      if (r.ok) sent++;
      else errors.push(`${r.status} ${(await r.text()).slice(0, 200)}`);
    }
    if (errors.length) console.error("Brevo", errors);
    return Response.json(errors.length ? { sent, errors } : { sent }, { status: errors.length ? 502 : 200 });
  } catch (e) {
    console.error(e);
    return Response.json({ sent: 0, error: String(e) }, { status: 500 });
  }
});
