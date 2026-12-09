import { createClient } from "npm:@supabase/supabase-js@2.49.4";

// Who is calling.
// - A signed-in account sends `Authorization: Bearer <access token>` (from log-auth). The token is
//   checked with Supabase Auth on every request.
// - The owner's passcode (x-log-passcode) and the bot token (x-log-token) keep working, and always
//   mean the owner's data. They match LOG_APP_PASSCODE and LOG_DASHBOARD_TOKEN. If a secret is
//   unset, that check fails.
// A caller of kind "owner" is passed to the SQL entry points as p_user = null, which the database
// resolves to the owner.

export type Caller =
  | { kind: "owner"; via: "passcode" | "token" }
  | { kind: "user"; id: string; email: string | null };

// The log schema has no generated types here, so RPC arguments are untyped.
// deno-lint-ignore no-explicit-any
export type Admin = ReturnType<typeof createClient<any>>;

export const FAIL_DELAY_MS = 600;

const DEFAULT_ORIGINS = ["https://pranaybop.github.io"];

function allowedOrigins(): string[] {
  const extra = (Deno.env.get("LOG_ALLOWED_ORIGINS") ?? "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  // Keep local dev preview origins opt-in via LOG_ALLOW_LOCALHOST=true (or LOG_ALLOWED_ORIGINS).
  const local = Deno.env.get("LOG_ALLOW_LOCALHOST") === "true"
    ? ["http://127.0.0.1:4173", "http://localhost:4173"]
    : [];
  return Array.from(new Set([...DEFAULT_ORIGINS, ...extra, ...local]));
}

export function corsHeaders(origin: string | null, methods: string): Record<string, string> {
  const origins = allowedOrigins();
  const allow = origin && origins.includes(origin) ? origin : origins[0];
  return {
    "Access-Control-Allow-Origin": allow,
    "Access-Control-Allow-Headers": "authorization, x-log-token, x-log-passcode, content-type, if-none-match",
    "Access-Control-Expose-Headers": "ETag",
    "Access-Control-Allow-Methods": methods,
    "Access-Control-Max-Age": "86400",
    Vary: "Origin",
  };
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let out = 0;
  for (let i = 0; i < a.length; i++) out |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return out === 0;
}

export async function sha256Hex(value: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

// Hash both values unconditionally so secret length does not alter timing.
async function matchesSecret(provided: string, envValue: string | undefined): Promise<boolean> {
  if (!envValue) return false;
  const [a, b] = await Promise.all([sha256Hex(provided), sha256Hex(envValue)]);
  return timingSafeEqual(a, b);
}

export async function passcodeMatches(passcode: string): Promise<boolean> {
  const p = passcode.trim();
  if (!p) return false;
  return await matchesSecret(p, Deno.env.get("LOG_APP_PASSCODE"));
}

export function bearer(req: Request): string {
  const raw = req.headers.get("authorization") ?? "";
  const m = /^Bearer\s+(.+)$/i.exec(raw.trim());
  return m ? m[1].trim() : "";
}

export function clientIp(req: Request): string {
  const cf = req.headers.get("cf-connecting-ip")?.trim();
  if (cf) return cf;
  const fwd = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  if (fwd) return fwd;
  const real = req.headers.get("x-real-ip")?.trim();
  return real || "unknown";
}

// Reads the request body while enforcing a hard byte limit even on chunked transfers.
export async function readBodyWithLimit(req: Request, maxBytes: number): Promise<
  | { ok: true; text: string }
  | { ok: false; status: 413 | 400; error: string }
> {
  const rawLen = Number(req.headers.get("content-length") ?? "0");
  if (Number.isFinite(rawLen) && rawLen > maxBytes) {
    return { ok: false, status: 413, error: "payload_too_large" };
  }
  if (!req.body) return { ok: true, text: "" };
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value) {
        total += value.byteLength;
        if (total > maxBytes) {
          await reader.cancel().catch(() => {});
          return { ok: false, status: 413, error: "payload_too_large" };
        }
        chunks.push(value);
      }
    }
  } catch {
    return { ok: false, status: 400, error: "invalid_body" };
  }
  const merged = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    merged.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { ok: true, text: new TextDecoder().decode(merged) };
}

// Server-side rate limit backed by public.log_rate_limit_check.
// If the RPC is not yet migrated, fails open with a warning so rollout stays zero-downtime.
export async function checkRateLimit(
  admin: Admin,
  scope: string,
  identifier: string,
  limit: number,
  windowSec: number,
): Promise<{ allowed: boolean; retryAfter: number }> {
  try {
    const hash = await sha256Hex(`${scope}:${identifier}`);
    const key = `${scope}:${hash.slice(0, 32)}`;
    const { data, error } = await admin.rpc("log_rate_limit_check", {
      p_key: key,
      p_limit: limit,
      p_window_sec: windowSec,
    });
    if (error) {
      console.error("rate_limit_rpc", scope, error.message);
      return { allowed: true, retryAfter: 0 };
    }
    const row = (data ?? {}) as { allowed?: boolean; retry_after?: number };
    return {
      allowed: row.allowed !== false,
      retryAfter: Number(row.retry_after ?? 0) || 0,
    };
  } catch (err) {
    console.error("rate_limit_check", scope, err);
    return { allowed: true, retryAfter: 0 };
  }
}

// Signed-in account first, then the bot token, then the passcode. Null means unauthorized.
// Transient Supabase Auth 5xx/network errors throw so callers return 500 instead of spurious 401s.
export async function resolveCaller(req: Request, admin: Admin): Promise<Caller | null> {
  const jwt = bearer(req);
  // The project's own keys are JWTs too; they are never a user session.
  if (jwt && jwt !== Deno.env.get("SUPABASE_ANON_KEY") && jwt.split(".").length === 3) {
    const { data, error } = await admin.auth.getUser(jwt);
    if (!error && data?.user?.id) {
      return { kind: "user", id: data.user.id, email: data.user.email ?? null };
    }
    if (error && typeof error.status === "number" && error.status >= 500) {
      throw new Error(`auth_upstream_${error.status}`);
    }
    return null;
  }
  const token = (req.headers.get("x-log-token") ?? "").trim();
  if (token) {
    return await matchesSecret(token, Deno.env.get("LOG_DASHBOARD_TOKEN"))
      ? { kind: "owner", via: "token" }
      : null;
  }
  const passcode = (req.headers.get("x-log-passcode") ?? "").trim();
  if (passcode) {
    return await passcodeMatches(passcode) ? { kind: "owner", via: "passcode" } : null;
  }
  return null;
}

// The value for p_user in the SQL entry points.
export function userParam(caller: Caller): string | null {
  return caller.kind === "user" ? caller.id : null;
}

export function adminClient(): Admin | null {
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return null;
  // deno-lint-ignore no-explicit-any
  return createClient<any>(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
}

export async function failDelay() {
  await new Promise((resolve) => setTimeout(resolve, FAIL_DELAY_MS));
}
