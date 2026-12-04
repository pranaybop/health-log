import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { adminClient, failDelay, resolveCaller, userParam } from "../_shared/auth.ts";
import { json } from "../_shared/respond.ts";

// GET the owner's office visits (log.office_visits) for the last 8 weeks. Read-only: the only
// database call is public.log_office_visits_for, a select. The owner only, by session, passcode
// or bot token; anyone else gets 401. The app works out days, weeks and the 6-hour target.

Deno.serve(async (req: Request) => {
  if (req.method !== "GET") return json(405, { error: "method_not_allowed" });

  const admin = adminClient();
  if (!admin) return json(500, { error: "server_misconfigured" });

  try {
    const caller = await resolveCaller(req, admin);
    if (!caller) {
      await failDelay();
      return json(401, { error: "unauthorized" });
    }
    const { data, error } = await admin.rpc("log_office_visits_for", { p_user: userParam(caller), p_days: 56 });
    if (error) {
      console.error("log_office_visits_for", error.message);
      return json(500, { error: "query_failed" });
    }
    if (data === null) {
      await failDelay();
      return json(401, { error: "unauthorized" });
    }
    return json(200, data);
  } catch (err) {
    console.error("office-report", err);
    return json(500, { error: "server_error" });
  }
});
