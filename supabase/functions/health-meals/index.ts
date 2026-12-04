import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { adminClient, failDelay, resolveCaller, userParam } from "../_shared/auth.ts";
import { json } from "../_shared/respond.ts";

// POST {from, to, meals: [{eaten_at, meal, source_app, calories, protein_g, carbs_g, fat_g, fiber_g}]}
// from the phone's Apple Health sync: every meal a food app (MyFitnessPal) wrote to Health for those
// days. public.log_health_meals_sync_for replaces the Apple Health meals for exactly those days, so
// edits and deletions in the food app carry over and nothing is counted twice. Meals logged in Log
// or by the bot are never touched. Same callers as log-write; anyone else gets 401.

const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });

  const admin = adminClient();
  if (!admin) return json(500, { error: "server_misconfigured" });

  try {
    const caller = await resolveCaller(req, admin);
    if (!caller) {
      await failDelay();
      return json(401, { error: "unauthorized" });
    }
    let body: Record<string, unknown>;
    try {
      body = await req.json();
    } catch {
      return json(400, { ok: false, error: "invalid_json" });
    }
    const from = typeof body.from === "string" ? body.from : "";
    const to = typeof body.to === "string" ? body.to : "";
    if (!DAY_RE.test(from) || !DAY_RE.test(to) || !Array.isArray(body.meals) || body.meals.length > 400) {
      return json(400, { ok: false, error: "invalid_payload" });
    }
    const { data, error } = await admin.rpc("log_health_meals_sync_for", {
      p_user: userParam(caller),
      p_payload: { from, to, meals: body.meals },
    });
    if (error) {
      console.error("log_health_meals_sync_for", error.message);
      return json(500, { ok: false, error: "query_failed" });
    }
    // Same as log-write: {ok:false} is a failed sync. A 200 makes the phone treat it as stored.
    const result = data ?? { ok: false, error: "empty_result" };
    const ok = !!(result as { ok?: boolean }).ok;
    return json(ok ? 200 : 400, result);
  } catch (err) {
    console.error("health-meals", err);
    return json(500, { ok: false, error: "server_error" });
  }
});
