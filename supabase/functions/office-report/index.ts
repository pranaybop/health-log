import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import {
  adminClient,
  checkRateLimit,
  clientIp,
  failDelay,
  resolveCaller,
  userParam,
} from "../_shared/auth.ts";
import { json } from "../_shared/respond.ts";

// GET the owner's office/home/gym visits for the last 8 weeks. Read-only: the only
// database call is public.log_office_visits_for. Unauthenticated callers get 401;
// authenticated non-owner accounts get 403 so clients do not trigger refresh loops.

Deno.serve(async (req: Request) => {
  if (req.method !== "GET") return json(405, { error: "method_not_allowed" });

  const admin = adminClient();
  if (!admin) return json(500, { error: "server_misconfigured" });

  try {
    const hasSecretHeader = !!(req.headers.get("x-log-passcode")?.trim() || req.headers.get("x-log-token")?.trim());
    const caller = await resolveCaller(req, admin);
    if (!caller) {
      if (hasSecretHeader) {
        const rl = await checkRateLimit(admin, "secret-fail:office", clientIp(req), 12, 600);
        if (!rl.allowed) {
          return json(429, { error: "rate_limited" }, { "Retry-After": String(rl.retryAfter || 60) });
        }
      }
      await failDelay();
      return json(401, { error: "unauthorized" });
    }
    const { data, error } = await admin.rpc("log_office_visits_for", { p_user: userParam(caller), p_days: 56 });
    if (error) {
      console.error("log_office_visits_for", error.message);
      return json(500, { error: "query_failed" });
    }
    if (data === null) {
      return json(403, { error: "forbidden" });
    }
    return json(200, data);
  } catch (err) {
    console.error("office-report", err);
    return json(500, { error: "server_error" });
  }
});
