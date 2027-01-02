// SmileYobu · Edge Function "maps": Google place search, addresses and road distance.
// The Google key stays on the server (secret GOOGLE_MAPS_KEY). Only signed-in app users
// may use it: the function checks the person's token itself (works with the new and the
// legacy Supabase keys), so "Verify JWT with legacy secret" is switched OFF.
//
// Actions (POST JSON):
//   {action:"autocomplete", input, session}      → {suggestions:[{placeId, name, label}]}
//   {action:"details", placeId, session}         → {lat, lng, address}
//   {action:"reverse", lat, lng}                 → {address}
//   {action:"route", points:[{lat,lng},...], traffic?} → {km, minutes, polyline:[[lat,lng],...]}
//   {action:"trip", pickup:{lat,lng}, stops:[{lat,lng} x 2–3]}   (several drop-offs, SQL 046)
//        → {order:[1,0,2], stops:[{index, leg_km, direct_km, minutes}], km, minutes, polyline}
//        order = the best order to ride (positions in the list that was sent); stops are in that order.
//        leg_km = from the place before; direct_km = straight from the pickup.
// Only "Essentials" fields are requested, so each call stays in the cheapest price band.

const KEY = Deno.env.get("GOOGLE_MAPS_KEY") ?? "";
const BIAS = { latitude: 13.40, longitude: -16.68 }; // Banjul–Kombo
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

function num(v: unknown): number | null {
  const n = typeof v === "number" ? v : Number(v);
  return Number.isFinite(n) ? n : null;
}

// Decodes Google's encoded polyline into [lat, lng] pairs.
function decodePolyline(encoded: string): number[][] {
  const out: number[][] = [];
  let i = 0, lat = 0, lng = 0;
  while (i < encoded.length) {
    for (const which of [0, 1]) {
      let shift = 0, result = 0, b: number;
      do { b = encoded.charCodeAt(i++) - 63; result |= (b & 0x1f) << shift; shift += 5; } while (b >= 0x20);
      const d = (result & 1) ? ~(result >> 1) : (result >> 1);
      if (which === 0) lat += d; else lng += d;
    }
    out.push([lat / 1e5, lng / 1e5]);
  }
  return out;
}

async function autocomplete(input: string, session: string) {
  const r = await fetch("https://places.googleapis.com/v1/places:autocomplete", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Goog-Api-Key": KEY },
    body: JSON.stringify({
      input, sessionToken: session || undefined, includedRegionCodes: ["gm"], languageCode: "en",
      locationBias: { circle: { center: BIAS, radius: 40000 } },
    }),
  });
  const data = await r.json();
  if (!r.ok) throw new Error(data?.error?.message ?? "Search failed");
  const suggestions = (data.suggestions ?? [])
    .map((s: any) => s.placePrediction)
    .filter((p: any) => p?.placeId)
    .slice(0, 8)
    .map((p: any) => ({
      placeId: p.placeId,
      name: p.structuredFormat?.mainText?.text ?? p.text?.text ?? "",
      label: p.text?.text ?? p.structuredFormat?.mainText?.text ?? "",
    }));
  return { suggestions };
}

async function details(placeId: string, session: string) {
  const url = `https://places.googleapis.com/v1/places/${encodeURIComponent(placeId)}`
    + (session ? `?sessionToken=${encodeURIComponent(session)}` : "");
  const r = await fetch(url, {
    headers: { "X-Goog-Api-Key": KEY, "X-Goog-FieldMask": "location,formattedAddress,shortFormattedAddress" },
  });
  const data = await r.json();
  if (!r.ok || !data.location) throw new Error(data?.error?.message ?? "Place not found");
  return {
    lat: data.location.latitude, lng: data.location.longitude,
    address: data.shortFormattedAddress ?? data.formattedAddress ?? "",
  };
}

async function reverse(lat: number, lng: number) {
  const url = `https://maps.googleapis.com/maps/api/geocode/json?latlng=${lat},${lng}&language=en&key=${KEY}`;
  const data = await (await fetch(url)).json();
  if (data.status !== "OK" || !data.results?.length) return { address: null };
  // Prefer a street/area description over a plus code.
  const best = data.results.find((x: any) => !(x.types ?? []).includes("plus_code")) ?? data.results[0];
  return { address: String(best.formatted_address ?? "").replace(/, The Gambia$|, Gambia$/, "") };
}

// traffic = true: Google uses today's traffic and picks the fastest road, including
// shortcuts (a dearer price band; used only for the live route, a few times per delivery).
//
// Motorbikes: Google's motorbike mode (TWO_WHEELER) is not available in The Gambia, so we ask for
// the car route PLUS Google's other options and its shortest-distance route, and keep the SHORTEST.
// A motorbike takes the direct way (e.g. Tallinding Market → Bundung Six Junction), and the price
// is based on the shortest road distance. Live routes (traffic = true) stay "fastest".
async function route(points: { lat: number; lng: number }[], traffic = false) {
  const wp = (p: { lat: number; lng: number }) => ({ location: { latLng: { latitude: p.lat, longitude: p.lng } } });
  const base = {
    origin: wp(points[0]), destination: wp(points[points.length - 1]),
    intermediates: points.slice(1, -1).map(wp),
    travelMode: "DRIVE", routingPreference: traffic ? "TRAFFIC_AWARE" : "TRAFFIC_UNAWARE", languageCode: "en",
  };
  // Alternatives and the shortest-distance route only work without extra stops and without traffic.
  const shortest = !traffic && points.length === 2;
  const ask = async (extra: Record<string, unknown>) => {
    const r = await fetch("https://routes.googleapis.com/directions/v2:computeRoutes", {
      method: "POST",
      headers: {
        "Content-Type": "application/json", "X-Goog-Api-Key": KEY,
        "X-Goog-FieldMask": "routes.distanceMeters,routes.duration,routes.polyline.encodedPolyline,routes.routeLabels",
      },
      body: JSON.stringify({ ...base, ...extra }),
    });
    return { r, data: await r.json() };
  };
  let { r, data } = shortest
    ? await ask({ computeAlternativeRoutes: true, requestedReferenceRoutes: ["SHORTER_DISTANCE"] })
    : await ask({});
  // If Google refuses the extra options, ask again the simple way.
  if (shortest && (!r.ok || !data.routes?.length)) ({ r, data } = await ask({}));
  const routes: any[] = data.routes ?? [];
  if (!r.ok || routes.length === 0) throw new Error(data?.error?.message ?? "No road route found");
  const best = shortest
    ? routes.reduce((a, b) => ((b.distanceMeters ?? Infinity) < (a.distanceMeters ?? Infinity) ? b : a))
    : routes[0];
  const seconds = parseInt(String(best.duration ?? "0").replace("s", ""), 10) || 0;
  return {
    km: (best.distanceMeters ?? 0) / 1000,
    minutes: Math.round(seconds / 60),
    polyline: best.polyline?.encodedPolyline ? decodePolyline(best.polyline.encodedPolyline) : [],
    options: routes.length,
  };
}

// Several drop-offs: the best order = the shortest ride pickup → all drop-offs.
// Every road is measured with route() above, so a trip uses the same (shortest) distances as a normal
// booking. Google's own "optimize the order" is not used: it goes for the fastest order, costs more,
// and cannot be combined with the shortest-distance option.
type Point = { lat: number; lng: number };
function lineKm(a: Point, b: Point) {
  const rad = Math.PI / 180;
  const h = Math.sin((b.lat - a.lat) * rad / 2) ** 2
    + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin((b.lng - a.lng) * rad / 2) ** 2;
  return 2 * 6371 * Math.asin(Math.min(1, Math.sqrt(h)));
}

async function trip(pickup: Point, stops: Point[]) {
  type Road = { km: number; minutes: number; polyline: number[][] };
  const place = (i: number) => (i < 0 ? pickup : stops[i]); // -1 = pickup
  const asked = new Map<string, Promise<Road>>();
  const road = (from: number, to: number): Promise<Road> => {
    const key = `${from}>${to}`;
    let r = asked.get(key);
    if (!r) {
      // The same place twice (two recipients in one compound): nothing to ride, no need to ask Google.
      r = lineKm(place(from), place(to)) < 0.02
        ? Promise.resolve({ km: 0, minutes: 0, polyline: [] })
        : route([place(from), place(to)]);
      asked.set(key, r);
    }
    return r;
  };

  // Measure pickup → each drop-off, and between the drop-offs (nearest to the pickup first – the likely direction).
  const all = stops.map((_, i) => i);
  const direct = Promise.all(all.map((i) => road(-1, i)));
  const pairs: Promise<{ a: number; b: number; km: number }>[] = [];
  for (const i of all) {
    for (const j of all.slice(i + 1)) {
      const [a, b] = lineKm(pickup, stops[i]) <= lineKm(pickup, stops[j]) ? [i, j] : [j, i];
      pairs.push(road(a, b).then((r) => ({ a, b, km: r.km })));
    }
  }
  const [fromPickup, between] = await Promise.all([direct, Promise.all(pairs)]);
  const kmBetween = (i: number, j: number) =>
    between.find((p) => (p.a === i && p.b === j) || (p.a === j && p.b === i))!.km;

  // Try every order (2 or 6) and keep the shortest.
  let best: number[] = [], bestKm = Infinity;
  const tryOrders = (done: number[], km: number) => {
    if (done.length === stops.length) {
      if (km < bestKm - 0.001) { best = done; bestKm = km; }
      return;
    }
    for (const i of all) {
      if (done.includes(i)) continue;
      tryOrders([...done, i], km + (done.length ? kmBetween(done[done.length - 1], i) : fromPickup[i].km));
    }
  };
  tryOrders([], 0);

  // The price uses each road in the direction it is really ridden (one-way roads).
  const legs = await Promise.all(best.map((stop, n) => road(n === 0 ? -1 : best[n - 1], stop)));
  const round = (km: number) => Math.round(km * 100) / 100;
  return {
    order: best,
    stops: best.map((index, n) => ({
      index, leg_km: round(legs[n].km), direct_km: round(fromPickup[index].km), minutes: legs[n].minutes,
    })),
    km: round(legs.reduce((sum, l) => sum + round(l.km), 0)),
    minutes: legs.reduce((sum, l) => sum + l.minutes, 0),
    polyline: legs.flatMap((l) => l.polyline),
  };
}

// Signed-in check: asks Supabase Auth who the token belongs to (cached for 2 minutes).
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const verified = new Map<string, number>();
async function signedIn(req: Request): Promise<boolean> {
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return false;
  const until = verified.get(auth);
  if (until && until > Date.now()) return true;
  const r = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
    headers: { Authorization: auth, apikey: req.headers.get("apikey") || ANON },
  });
  if (!r.ok) return false;
  const user = await r.json().catch(() => null);
  if (!user?.id) return false;
  if (verified.size > 5000) verified.clear();
  verified.set(auth, Date.now() + 120_000);
  return true;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (!KEY) return json({ error: "GOOGLE_MAPS_KEY is not set" }, 500);
  if (!(await signedIn(req))) return json({ error: "Please sign in" }, 401);
  let action = "?";
  try {
    const b = await req.json();
    action = String(b.action ?? "?");
    switch (b.action) {
      case "autocomplete": {
        const input = String(b.input ?? "").trim().slice(0, 100);
        if (input.length < 2) return json({ suggestions: [] });
        return json(await autocomplete(input, String(b.session ?? "")));
      }
      case "details":
        return json(await details(String(b.placeId ?? ""), String(b.session ?? "")));
      case "reverse": {
        const lat = num(b.lat), lng = num(b.lng);
        if (lat === null || lng === null) return json({ error: "Bad position" }, 400);
        return json(await reverse(lat, lng));
      }
      case "route": {
        const pts = Array.isArray(b.points) ? b.points.map((p: any) => ({ lat: num(p?.lat), lng: num(p?.lng) })) : [];
        if (pts.length < 2 || pts.length > 10 || pts.some((p: any) => p.lat === null || p.lng === null)) {
          return json({ error: "Bad points" }, 400);
        }
        return json(await route(pts, b.traffic === true));
      }
      case "trip": {
        const point = (p: any) => ({ lat: num(p?.lat ?? undefined), lng: num(p?.lng ?? undefined) });
        const pickup = point(b.pickup);
        const stops = Array.isArray(b.stops) ? b.stops.map(point) : [];
        if (stops.length < 2 || stops.length > 3 || [pickup, ...stops].some((p: any) => p.lat === null || p.lng === null)) {
          return json({ error: "Bad points" }, 400);
        }
        return json(await trip(pickup as Point, stops as Point[]));
      }
      default:
        return json({ error: "Unknown action" }, 400);
    }
  } catch (e) {
    // Shows Google's own message in Logs, e.g. "maps error (autocomplete): API key not valid…".
    const message = String((e as Error).message ?? e);
    console.error(`maps error (${action}): ${message}`);
    return json({ error: message }, 502);
  }
});
