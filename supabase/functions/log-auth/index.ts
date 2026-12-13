import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import {
  adminClient,
  bearer,
  checkRateLimit,
  clientIp,
  corsHeaders,
  failDelay,
  passcodeMatches,
  readBodyWithLimit,
  resolveCaller,
} from "../_shared/auth.ts";
import { json } from "../_shared/respond.ts";
import { refreshFailureStatus } from "./refresh-status.ts";

// Sign-in for the app and web dashboard. Clients never hold a Supabase key: they post here,
// and this function talks to Supabase Auth with the project's anon key server side.
//
// POST { action, ... }
//   signup        { email, password }            -> session, or a confirm-email message
//   signin        { email, password }            -> session
//   refresh       { refresh_token }              -> session
//   google_url    { redirect_to, code_challenge } -> { url } to open in a web auth session
//   google_finish { auth_code, code_verifier }   -> session
//   apple_finish  { id_token, nonce? }           -> session
//   reset         { email }                      -> sends a password reset email
//   signout       (Bearer)                       -> ends the session
//   me            (Bearer)                       -> { user, owner, claimed }
//   claim         (Bearer + x-log-passcode)      -> moves the owner's existing log to this account

const MAX_BODY = 4096;
const EMAIL_RE = /^[^\s@]{1,64}@[^\s@]{1,190}\.[^\s@]{2,24}$/;
const REDIRECT_RE = /^com\.pranaybop\.log:\/\/auth-callback(\?.*)?$/;

type Json = Record<string, unknown>;

function str(v: unknown, max = 4096): string {
  return typeof v === "string" ? v.trim().slice(0, max) : "";
}

Deno.serve(async (req: Request) => {
  const cors = corsHeaders(req.headers.get("Origin"), "POST, OPTIONS");
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return json(405, { ok: false, error: "method_not_allowed" }, cors);

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const admin = adminClient();
  if (!url || !anon || !admin) return json(500, { ok: false, error: "server_misconfigured" }, cors);

  const rawBody = await readBodyWithLimit(req, MAX_BODY);
  if (!rawBody.ok) return json(rawBody.status, { ok: false, error: rawBody.error }, cors);

  let body: Json;
  try {
    const parsed = rawBody.text ? JSON.parse(rawBody.text) : {};
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("shape");
    body = parsed as Json;
  } catch {
    return json(400, { ok: false, error: "invalid_json" }, cors);
  }

  const ip = clientIp(req);

  const enforceLimit = async (scope: string, key: string, limit: number, windowSec: number) => {
    const rl = await checkRateLimit(admin, scope, key, limit, windowSec);
    if (!rl.allowed) {
      return json(
        429,
        { ok: false, error: "rate_limited", message: "Too many attempts. Wait a moment and try again." },
        { ...cors, "Retry-After": String(rl.retryAfter || 60) },
      );
    }
    return null;
  };

  const auth = async (path: string, payload: Json, token?: string) => {
    const res = await fetch(`${url}/auth/v1/${path}`, {
      method: "POST",
      headers: {
        apikey: anon,
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        "Content-Type": "application/json",
      },
      body: JSON.stringify(payload),
    });
    let data: Json = {};
    try {
      data = await res.json();
    } catch {
      data = {};
    }
    return { status: res.status, data };
  };

  const authError = (status: number, data: Json) => {
    const code = str(data.error_code) || str(data.error) || "auth_failed";
    const msg = str(data.msg) || str(data.error_description) || str(data.message) ||
      "That didn’t work. Try again.";
    return json(status >= 500 ? 502 : 400, { ok: false, error: code, message: msg }, cors);
  };

  // Whether this account already holds the log. Fail closed on RPC error instead of reporting owner=false.
  const readOwner = async (id: string): Promise<boolean> => {
    const { data, error } = await admin.rpc("log_claim_owner", {
      p_user: id,
      p_email: null,
      p_by_passcode: false,
    });
    if (error) {
      throw new Error(`log_claim_owner: ${error.message}`);
    }
    return !!(data as Json | null)?.owner;
  };

  const session = async (data: Json) => {
    const user = (data.user ?? {}) as Json;
    const id = str(user.id);
    const email = str(user.email) || null;
    if (!str(data.access_token) || !id) return json(502, { ok: false, error: "no_session" }, cors);
    const owner = await readOwner(id);
    return json(200, {
      ok: true,
      session: {
        access_token: data.access_token,
        refresh_token: data.refresh_token,
        expires_at: data.expires_at ??
          Math.floor(Date.now() / 1000) + Number(data.expires_in ?? 3600),
        user: { id, email },
      },
      owner,
    }, cors);
  };

  const action = str(body.action, 40);
  try {
    if (action === "signup" || action === "signin") {
      const email = str(body.email, 254).toLowerCase();
      const password = typeof body.password === "string" ? body.password : "";
      if (!EMAIL_RE.test(email)) {
        return json(400, { ok: false, error: "invalid_email", message: "Enter a valid email." }, cors);
      }
      if (password.length < 8 || password.length > 128) {
        return json(400, { ok: false, error: "weak_password", message: "Use at least 8 characters." }, cors);
      }

      const ipBlocked = await enforceLimit(`auth:${action}:ip`, ip, action === "signup" ? 10 : 20, 300);
      if (ipBlocked) return ipBlocked;
      const emailBlocked = await enforceLimit(`auth:${action}:email`, email, action === "signup" ? 5 : 10, 300);
      if (emailBlocked) return emailBlocked;

      if (action === "signup") {
        // Public signup follows the project's confirm-email setting. Return a uniform confirmation
        // message whether or not the email is already registered to prevent account enumeration.
        const r = await auth("signup", { email, password });
        if (str(r.data.access_token)) return await session(r.data);
        if (r.status !== 200) {
          await failDelay();
          const blob = `${str(r.data.error_code)} ${str(r.data.error)} ${str(r.data.msg)} ${str(r.data.message)}`;
          if (/already|registered|exists/i.test(blob)) {
            return json(400, {
              ok: false,
              error: "email_not_confirmed",
              message: "Check your email to confirm the account, or sign in if you already have one.",
            }, cors);
          }
          return authError(r.status, r.data);
        }
        return json(400, {
          ok: false,
          error: "email_not_confirmed",
          message: "Check your email to confirm the account, or sign in if you already have one.",
        }, cors);
      }
      const r = await auth("token?grant_type=password", { email, password });
      if (r.status !== 200) {
        await failDelay();
        return authError(r.status, r.data);
      }
      return await session(r.data);
    }

    if (action === "refresh") {
      const blocked = await enforceLimit("auth:refresh:ip", ip, 60, 300);
      if (blocked) return blocked;
      const token = str(body.refresh_token, 512);
      if (!token) return json(400, { ok: false, error: "missing_refresh_token" }, cors);
      const r = await auth("token?grant_type=refresh_token", { refresh_token: token });
      if (r.status !== 200) {
        const status = refreshFailureStatus(r.status, r.data);
        if (status === 401) {
          return json(401, { ok: false, error: "session_expired", message: "Sign in again." }, cors);
        }
        return json(status, {
          ok: false,
          error: status === 429 ? "rate_limited" : "auth_unavailable",
          message: "Couldn’t renew sign-in. Try again shortly.",
        }, cors);
      }
      return await session(r.data);
    }

    if (action === "google_url") {
      const redirect = str(body.redirect_to, 300);
      const challenge = str(body.code_challenge, 200);
      if (!REDIRECT_RE.test(redirect) || !/^[A-Za-z0-9_-]{43,128}$/.test(challenge)) {
        return json(400, { ok: false, error: "invalid_request" }, cors);
      }
      try {
        const res = await fetch(`${url}/auth/v1/settings`, { headers: { apikey: anon } });
        const settings = await res.json() as { external?: Record<string, boolean> };
        if (res.ok && settings.external && settings.external.google !== true) {
          return json(400, { ok: false, error: "google_not_enabled", message: "Google sign-in isn’t set up yet. Use email for now." }, cors);
        }
      } catch {
        // Can't tell: let the sign-in page try.
      }
      const q = new URLSearchParams({
        provider: "google",
        redirect_to: redirect,
        code_challenge: challenge,
        code_challenge_method: "s256",
      });
      return json(200, { ok: true, url: `${url}/auth/v1/authorize?${q}` }, cors);
    }

    if (action === "google_finish") {
      const blocked = await enforceLimit("auth:oauth:ip", ip, 20, 300);
      if (blocked) return blocked;
      const code = str(body.auth_code, 512);
      const verifier = str(body.code_verifier, 200);
      if (!code || !verifier) return json(400, { ok: false, error: "invalid_request" }, cors);
      const r = await auth("token?grant_type=pkce", { auth_code: code, code_verifier: verifier });
      if (r.status !== 200) return authError(r.status, r.data);
      return await session(r.data);
    }

    if (action === "apple_finish") {
      const blocked = await enforceLimit("auth:oauth:ip", ip, 20, 300);
      if (blocked) return blocked;
      const idToken = str(body.id_token, 4096);
      if (!idToken) return json(400, { ok: false, error: "invalid_request" }, cors);
      const payload: Json = { provider: "apple", id_token: idToken };
      const nonce = str(body.nonce, 200);
      if (nonce) payload.nonce = nonce;
      const r = await auth("token?grant_type=id_token", payload);
      if (r.status !== 200) return authError(r.status, r.data);
      return await session(r.data);
    }

    if (action === "reset") {
      const email = str(body.email, 254).toLowerCase();
      if (!EMAIL_RE.test(email)) {
        return json(400, { ok: false, error: "invalid_email", message: "Enter a valid email." }, cors);
      }
      const blocked = await enforceLimit("auth:reset:ip", ip, 8, 300);
      if (blocked) return blocked;
      await auth("recover", { email });
      return json(200, { ok: true, message: "If that email has an account, a reset link is on its way." }, cors);
    }

    if (action === "signout") {
      const token = bearer(req);
      let revoked = true;
      if (token) {
        const r = await auth("logout", {}, token);
        if (r.status >= 400 && r.status !== 401) {
          console.error("log-auth signout upstream", r.status, r.data);
          revoked = false;
        }
      }
      return json(200, { ok: true, revoked }, cors);
    }

    if (action === "me" || action === "claim") {
      const caller = await resolveCaller(req, admin);
      if (!caller || caller.kind !== "user") {
        await failDelay();
        return json(401, { ok: false, error: "unauthorized" }, cors);
      }
      if (action === "claim") {
        const blocked = await enforceLimit("auth:claim:ip", ip, 6, 900);
        if (blocked) return blocked;
        const userBlocked = await enforceLimit("auth:claim:user", caller.id, 6, 900);
        if (userBlocked) return userBlocked;
        const passcode = (req.headers.get("x-log-passcode") ?? "").trim();
        if (!await passcodeMatches(passcode)) {
          await failDelay();
          return json(401, { ok: false, error: "wrong_passcode", message: "That passcode didn’t match." }, cors);
        }
        const { data, error } = await admin.rpc("log_claim_owner", {
          p_user: caller.id,
          p_email: caller.email,
          p_by_passcode: true,
        });
        if (error) {
          console.error("log_claim_owner", error.message);
          return json(500, { ok: false, error: "query_failed" }, cors);
        }
        const r = (data ?? {}) as Json;
        if (r.ok === false) {
          return json(400, {
            ok: false,
            error: r.error,
            message: r.error === "account_has_data"
              ? "This account already has its own log. Link the passcode from a fresh account."
              : "Couldn’t link the log.",
          }, cors);
        }
        if (!r.owner) {
          return json(400, { ok: false, error: "already_linked", message: "The log is already linked to another account." }, cors);
        }
        return json(200, { ok: true, owner: true, claimed: !!r.claimed }, cors);
      }
      return json(200, {
        ok: true,
        user: { id: caller.id, email: caller.email },
        owner: await readOwner(caller.id),
      }, cors);
    }

    return json(400, { ok: false, error: "invalid_action" }, cors);
  } catch (err) {
    console.error("log-auth", action, err);
    return json(500, { ok: false, error: "server_error" }, cors);
  }
});
