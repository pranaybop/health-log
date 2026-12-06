import { test } from "node:test";
import assert from "node:assert/strict";
import { localDayKey, shiftDay, snapshotTime, readAccountSession } from "../../web/dashboard-data.js";

test("sign-in and rotation consume the nested account session", () => {
  const state = readAccountSession({ ok: true, session: {
    access_token: "first", refresh_token: "rotate", expires_at: 123, user: { email: "example@test.invalid" },
  } }, true);
  assert.equal(state.access_token, "first");
  assert.equal(state.refresh_token, "rotate");
  const next = readAccountSession({ session: { access_token: "second", expires_at: 456 } }, true, state);
  assert.equal(next.access_token, "second");
  assert.equal(next.refresh_token, "rotate");
  assert.equal(next.email, state.email);
  assert.equal(next.remember, true);
  assert.throws(() => readAccountSession({ok: true}, false));
});

test("Chicago day keys survive midnight and a year rollover", () => {
  assert.equal(localDayKey(new Date("2026-01-01T05:59:59Z")), "2025-12-31");
  assert.equal(shiftDay("2025-12-31", 1), "2026-01-01");
});

test("dose snapshots end on the selected local day through both DST transitions", () => {
  for (const [day, expected] of [
    ["2025-03-09", "2025-03-10T04:59:59.999Z"],
    ["2025-11-02", "2025-11-03T05:59:59.999Z"],
  ]) assert.equal(new Date(snapshotTime(day, "America/Chicago")).toISOString(), expected);
});
