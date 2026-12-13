// Only a definitive session refusal should erase local credentials. In particular,
// the auth service or its gateway can be temporarily unavailable or rate-limited.
export function refreshFailureStatus(status: number, data: Record<string, unknown>): 401 | 429 | 503 {
  if (status === 429) return 429;
  if (![400, 401, 403, 422].includes(status)) return 503;
  const refusal = new Set([
    "invalid_grant", "refresh_token_not_found", "refresh_token_already_used",
    "session_not_found", "session_expired", "user_not_found", "user_banned",
  ]);
  return [data.error_code, data.error, data.code].some(
    code => typeof code === "string" && refusal.has(code),
  ) ? 401 : 503;
}
