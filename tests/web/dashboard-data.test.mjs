import { test } from "node:test";
import assert from "node:assert/strict";
import {
  DEFAULT_TIME_ZONE,
  safeTimeZone,
  localDayKey,
  shiftDay,
  localDayCutoff,
  filterByDays,
  computeEMA,
  buildWeightTrendSeries,
  estimateMaintenance,
  forecastWindow,
  chartDayPositions,
  snapshotTime,
  readAccountSession,
  dayStartHour,
  foodDayKey,
} from "../../web/dashboard-data.js";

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
  assert.equal(localDayKey("2026-01-01T05:59:59Z"), "2025-12-31");
  assert.equal(localDayKey(""), "");
  assert.equal(localDayKey(null), "");
  assert.equal(localDayKey("not-a-date"), "");
  assert.equal(shiftDay("2025-12-31", 1), "2026-01-01");
});

test("dose snapshots end on the selected local day through both DST transitions", () => {
  for (const [day, expected] of [
    ["2025-03-09", "2025-03-10T04:59:59.999Z"],
    ["2025-11-02", "2025-11-03T05:59:59.999Z"],
  ]) assert.equal(new Date(snapshotTime(day, "America/Chicago")).toISOString(), expected);
});

test("invalid time zones fall back safely to America/Chicago without throwing", () => {
  assert.equal(safeTimeZone("Invalid/Zone"), DEFAULT_TIME_ZONE);
  assert.equal(safeTimeZone(""), DEFAULT_TIME_ZONE);
  assert.equal(safeTimeZone(null), DEFAULT_TIME_ZONE);
  assert.equal(safeTimeZone("America/New_York"), "America/New_York");
  assert.equal(localDayKey(new Date("2026-01-01T05:59:59Z"), "Mars/Olympus"), "2025-12-31");
  assert.equal(
    new Date(snapshotTime("2025-03-09", "Not/A_Real_Zone")).toISOString(),
    "2025-03-10T04:59:59.999Z"
  );
});

test("DST-safe local day cutoff and filtering handle late evenings and DST transitions", () => {
  // 2025-03-10T02:00:00Z is 2025-03-09 21:00 CDT in America/Chicago (spring-forward day).
  const springEvening = new Date("2025-03-10T02:00:00Z");
  assert.equal(localDayCutoff(1, "America/Chicago", springEvening), "2025-03-08");
  assert.equal(localDayCutoff(7, "America/Chicago", springEvening), "2025-03-02");

  // 2025-11-03T03:00:00Z is 2025-11-02 21:00 CST in America/Chicago (fall-back day).
  const fallEvening = new Date("2025-11-03T03:00:00Z");
  assert.equal(localDayCutoff(1, "America/Chicago", fallEvening), "2025-11-01");

  const weighIns = [
    { id: "old", measured_at: "2025-03-08T04:30:00Z" }, // 2025-03-07 22:30 CST (excluded for 1D cutoff 2025-03-08)
    { id: "boundary", measured_at: "2025-03-09T04:30:00Z" }, // 2025-03-08 22:30 CST (included)
    { id: "today", measured_at: "2025-03-10T01:30:00Z" }, // 2025-03-09 20:30 CDT (included)
  ];
  const kept = filterByDays(
    weighIns,
    (w) => localDayKey(w.measured_at, "America/Chicago"),
    1,
    "America/Chicago",
    springEvening
  );
  assert.deepEqual(kept.map((w) => w.id), ["boundary", "today"]);
});

test("daily-deduplicated weight EMA stays invariant across ranges and multiple same-day weigh-ins", () => {
  const tz = "America/Chicago";
  const now = new Date("2026-04-10T18:00:00Z");
  const weights = [
    { measured_at: "2026-02-01T14:00:00Z", weight_lb: 200.0 },
    { measured_at: "2026-02-15T14:00:00Z", weight_lb: 196.0 },
    // Three weigh-ins on local day 2026-03-20 (including a late-evening UTC-next-day entry & unsorted order):
    { measured_at: "2026-03-20T14:00:00Z", weight_lb: 190.0 },
    { measured_at: "2026-03-21T02:30:00Z", weight_lb: 192.0 }, // 2026-03-20 21:30 CDT (latest for 2026-03-20)
    { measured_at: "2026-03-20T18:00:00Z", weight_lb: 191.0 },
    { measured_at: "2026-04-05T14:00:00Z", weight_lb: 188.0 },
  ];

  const allSeries = buildWeightTrendSeries(weights, tz, 9999, { now });
  const range30 = buildWeightTrendSeries(weights, tz, 30, { now });
  const range10 = buildWeightTrendSeries(weights, tz, 10, { now });

  // Same-day weigh-ins deduplicate to 1 point per day, keeping the latest timestamp (192.0 on 2026-03-20).
  assert.deepEqual(
    allSeries.points.map((p) => [p.day, p.weight]),
    [
      ["2026-02-01", 200.0],
      ["2026-02-15", 196.0],
      ["2026-03-20", 192.0],
      ["2026-04-05", 188.0],
    ]
  );

  // Expected EMA across deduplicated daily values [200, 196, 192, 188] with alpha=0.25:
  const expectedEma = computeEMA([200.0, 196.0, 192.0, 188.0], 0.25);
  assert.deepEqual(allSeries.points.map((p) => p.ema), expectedEma);

  // Toggling to 30D or 10D must NOT shift the EMA of 2026-03-20 or 2026-04-05.
  assert.equal(range30.points.length, 2);
  assert.equal(range30.points[0].day, "2026-03-20");
  assert.equal(range30.points[0].ema, expectedEma[2]);
  assert.equal(range30.points[1].day, "2026-04-05");
  assert.equal(range30.points[1].ema, expectedEma[3]);

  assert.equal(range10.points.length, 1);
  assert.equal(range10.points[0].day, "2026-04-05");
  assert.equal(range10.points[0].ema, expectedEma[3]);
});

test("maintenance counts distinct weigh-in days and withholds estimates when weigh-ins bunch together", () => {
  const today = "2026-12-08";
  const totals = new Map(Array.from({ length: 18 }, (_, i) => [shiftDay(today, -i - 1), { calories: 1900 }]));
  const weights = Array.from({ length: 10 }, (_, i) => ({
    measured_at: `2026-12-0${6 + Math.floor(i / 5)}T1${i % 5}:00:00Z`,
    weight_lb: i < 5 ? 240 : 237,
  }));

  const result = estimateMaintenance(totals, weights, { today, tz: DEFAULT_TIME_ZONE, calorieTarget: 1800 });
  assert.equal(result.weight28Count, 2);
  assert.equal(result.estTdee, null);
  assert.equal(result.nextTarget, null);
  assert.equal(result.confidence, "Learning");
});

test("maintenance fits overlapping days and withholds implausible estimates even with enough readings", () => {
  const today = "2026-12-08";
  const earliestWeight = shiftDay(today, -25);
  const weightsFor = (rate) => Array.from({ length: 12 }, (_, i) => ({
    measured_at: `${shiftDay(earliestWeight, i * 2)}T14:00:00Z`, weight_lb: 240 - i * rate * 2,
  }));
  // One line before the first weight and two after the final weight must not affect burn.
  const totals = new Map(Array.from({ length: 26 }, (_, i) => [
    shiftDay(earliestWeight, i - 1), { calories: i >= 1 && i <= 22 ? 2000 : 5000 },
  ]));
  const options = { today, tz: DEFAULT_TIME_ZONE, calorieTarget: 1800 };
  const valid = estimateMaintenance(totals, weightsFor(0.2), options);
  assert.equal(valid.food28Count, 22);
  assert.equal(valid.estTdee, 2700);
  assert.equal(valid.confidence, "High confidence");
  assert.equal(valid.nextTarget, 1825);

  const disjoint = estimateMaintenance(new Map([[shiftDay(earliestWeight, -1), { calories: 2000 }]]), weightsFor(0.2), options);
  assert.equal(disjoint.food28Count, 0);
  assert.equal(disjoint.estTdee, null);

  const implausible = estimateMaintenance(totals, weightsFor(2), options);
  assert.equal(implausible.estTdee, null);
  assert.equal(implausible.nextTarget, null);
  assert.equal(implausible.confidence, "Learning");
});

test("forecast is dated from the input date and expires on the following local day", () => {
  assert.deepEqual(forecastWindow("2026-12-31", "2026-12-31"), { day: "2027-01-01", state: "tomorrow" });
  assert.deepEqual(forecastWindow("2026-12-31", "2027-01-01"), { day: "2027-01-01", state: "today" });
  assert.deepEqual(forecastWindow("2026-12-31", "2027-01-02"), { day: "2027-01-01", state: "expired" });
  assert.deepEqual(forecastWindow("2026-12-31", "2026-12-29"), { day: "2027-01-01", state: "unavailable" });
  assert.deepEqual(forecastWindow("2026-02-31", "2027-01-02"), { day: null, state: "unavailable" });
});

test("sparse chart points are spaced by elapsed calendar days", () => {
  assert.deepEqual(chartDayPositions(["2026-11-18", "2026-11-19", "2026-12-07"]), [0, 1 / 19, 1]);
  assert.deepEqual(chartDayPositions(["2025-03-08", "2025-03-09", "2025-03-10"]), [0, 0.5, 1]);
  assert.deepEqual(chartDayPositions(["2026-12-07"]), [0.5]);
});

test("a late snack counts for the night before when the food day ends later", () => {
  const tz = "America/Chicago";
  assert.equal(foodDayKey("2026-11-24T01:15:00-06:00", tz, 0), "2026-11-24");
  assert.equal(foodDayKey("2026-11-24T01:15:00-06:00", tz, 2), "2026-11-23");
  assert.equal(foodDayKey("2026-11-24T01:59:00-06:00", tz, 2), "2026-11-23");
  assert.equal(foodDayKey("2026-11-24T02:00:00-06:00", tz, 2), "2026-11-24");
  assert.equal(foodDayKey("2026-11-24T05:00:00-06:00", tz, 99), "2026-11-23", "capped at 6 AM");
  assert.equal(foodDayKey("not a date", tz, 2), "");
  assert.equal(foodDayKey(null, tz, 2), "");
});

test("meal boundaries stay at the local hour when clocks change", () => {
  const tz = "America/Chicago";
  assert.equal(foodDayKey("2026-03-08T01:59:00-06:00", tz, 3), "2026-03-07");
  assert.equal(foodDayKey("2026-03-08T03:00:00-05:00", tz, 3), "2026-03-08");
  assert.equal(foodDayKey("2026-03-08T03:30:00-05:00", tz, 3), "2026-03-08");
  assert.equal(foodDayKey("2026-11-01T01:30:00-05:00", tz, 3), "2026-10-31");
  assert.equal(foodDayKey("2026-11-01T01:30:00-06:00", tz, 3), "2026-10-31");
  assert.equal(foodDayKey("2026-11-01T02:30:00-06:00", tz, 3), "2026-10-31");
  assert.equal(foodDayKey("2026-11-01T03:00:00-06:00", tz, 3), "2026-11-01");
});

test("day start hour is read like the server: whole hours from 0 to 6, numbers only", () => {
  assert.equal(dayStartHour(undefined), 0);
  assert.equal(dayStartHour({}), 0);
  assert.equal(dayStartHour({ day_start_hour: 3 }), 3);
  assert.equal(dayStartHour({ day_start_hour: 2.7 }), 2);
  assert.equal(dayStartHour({ day_start_hour: 9 }), 6);
  assert.equal(dayStartHour({ day_start_hour: -1 }), 0);
  assert.equal(dayStartHour({ day_start_hour: "2" }), 0);
});
