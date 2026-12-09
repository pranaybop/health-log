import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { attachProgressPhotos } from "../_shared/progress_photos.ts";
import {
  adminClient,
  checkRateLimit,
  clientIp,
  corsHeaders,
  failDelay,
  resolveCaller,
  userParam,
} from "../_shared/auth.ts";
import { json } from "../_shared/respond.ts";

// GET the caller's dashboard: a signed-in account (Bearer token), or the owner
// (x-log-passcode / x-log-token). Supports ETag / If-None-Match (304 Not Modified) so
// unchanged polls skip Storage URL signing and send no body.

async function computeEtag(data: unknown): Promise<string> {
  let payload: unknown = data;
  if (data && typeof data === "object" && !Array.isArray(data)) {
    const { as_of: _ignored, ...rest } = data as Record<string, unknown>;
    payload = rest;
  }
  // Rotate the ETag every 4 hours so 12-hour signed progress-photo URLs refresh well before expiry.
  const bucket = Math.floor(Date.now() / (4 * 3600 * 1000));
  const raw = `${bucket}:${JSON.stringify(payload)}`;
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw));
  const hex = Array.from(new Uint8Array(digest).slice(0, 16))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  return `W/"${hex}"`;
}

Deno.serve(async (req: Request) => {
  const cors = corsHeaders(req.headers.get("Origin"), "GET, OPTIONS");
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "GET") return json(405, { error: "method_not_allowed" }, cors);

  const admin = adminClient();
  if (!admin) return json(500, { error: "server_misconfigured" }, cors);

  try {
    const hasSecretHeader = !!(req.headers.get("x-log-passcode")?.trim() || req.headers.get("x-log-token")?.trim());
    const caller = await resolveCaller(req, admin);
    if (!caller) {
      if (hasSecretHeader) {
        const rl = await checkRateLimit(admin, "secret-fail:dashboard", clientIp(req), 12, 600);
        if (!rl.allowed) {
          return json(429, { error: "rate_limited" }, { ...cors, "Retry-After": String(rl.retryAfter || 60) });
        }
      }
      await failDelay();
      return json(401, { error: "unauthorized" }, cors);
    }
    const user = userParam(caller);
    const { data, error } = await admin.rpc("log_dashboard_payload_for", { p_user: user });
    if (error) {
      console.error("log_dashboard_payload", error.message);
      return json(500, { error: "query_failed" }, cors);
    }
    if (data && typeof data === "object") {
      (data as Record<string, unknown>).account = caller.kind === "user"
        ? { kind: "user", email: caller.email }
        : { kind: "owner" };
    }
    // computeEtag includes progress_photos_sig from log_dashboard_payload() so photo changes bust 304.
    const etag = await computeEtag(data);
    if (data && typeof data === "object" && !Array.isArray(data)) {
      delete (data as Record<string, unknown>).progress_photos_sig;
    }
    const ifNoneMatch = (req.headers.get("if-none-match") ?? "").trim();
    if (ifNoneMatch && ifNoneMatch === etag) {
      return new Response(null, {
        status: 304,
        headers: {
          ...cors,
          "ETag": etag,
          "Cache-Control": "no-store",
        },
      });
    }
    try {
      await attachProgressPhotos(admin, data, user);
    } catch (err) {
      console.error("progress_photos", err);
    }
    return new Response(JSON.stringify(data), {
      status: 200,
      headers: {
        ...cors,
        "Content-Type": "application/json",
        "Cache-Control": "no-store",
        "ETag": etag,
      },
    });
  } catch (err) {
    console.error("log-dashboard", err);
    return json(500, { error: "server_error" }, cors);
  }
});
