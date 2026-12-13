import assert from "node:assert/strict";
import { test } from "node:test";
import { refreshFailureStatus } from "../../supabase/functions/log-auth/refresh-status.ts";

test("only a confirmed session rejection signs out the caller", () => {
  assert.equal(refreshFailureStatus(400, { error: "invalid_grant" }), 401);
  assert.equal(refreshFailureStatus(400, { error_code: "refresh_token_already_used" }), 401);
  assert.equal(refreshFailureStatus(403, { code: "user_banned" }), 401);
  assert.equal(refreshFailureStatus(401, { error: "session_expired" }), 401);
});

test("upstream limits and outages are retryable even if the error body is misleading", () => {
  assert.equal(refreshFailureStatus(429, { error: "invalid_grant" }), 429);
  assert.equal(refreshFailureStatus(401, {}), 503);
  assert.equal(refreshFailureStatus(400, { error: "unexpected" }), 503);
  for (const status of [408, 500, 502, 503, 504]) {
    assert.equal(refreshFailureStatus(status, { error_code: "session_expired" }), 503);
  }
});
