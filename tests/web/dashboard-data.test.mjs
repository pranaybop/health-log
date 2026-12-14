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
  glp1Switch,
  protocolSwitch,
  levelMg,
  doseCountdown,
  fastStatus,
  todayNutrition,
  timedWeightTrend,
  stallReport,
  loggingGaps,
  sleepRecovery,
  localInstant,
  FAST_CAP_HOURS,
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

test("the retatrutide switch is the first logged dose, not the later 2.6 mg shot", () => {
  const protocol = [{ compound: "retatrutide", status: "paused", started_on: "2026-12-06", half_life_hours: 144 }];
  const doses = [
    { taken_at: "2026-11-30T16:00:00Z", compound: "tirzepatide", dose_mg: 3 },
    { taken_at: "2026-12-06T19:52:00Z", compound: "retatrutide", dose_mg: 1.4 },
    { taken_at: "2026-12-13T22:22:00Z", compound: "retatrutide", dose_mg: 2.6 },
  ];
  const switched = glp1Switch(doses, protocol, { switch_on: "2026-12-20", switch_compound: "retatrutide" });
  assert.equal(switched.source, "dose");
  assert.equal(switched.day, "2026-12-06");
  assert.equal(switched.mg, 1.4);
  assert.equal(protocolSwitch(protocol).day, "2026-12-06");
  assert.equal(glp1Switch([], protocol, { switch_on: "2026-12-06" }).source, "settings");
  assert.equal(glp1Switch([], protocol, null), null);
});

test("drug levels stay on their own half-life and ignore an unlogged plan date", () => {
  const protocol = [
    { compound: "tirzepatide", half_life_hours: 120, started_on: "2026-11-02" },
    { compound: "retatrutide", half_life_hours: 144, started_on: "2026-12-06", status: "paused" },
  ];
  const first = Date.parse("2026-12-06T19:52:00Z");
  const second = Date.parse("2026-12-13T22:22:00Z");
  const doses = [
    { taken_at: "2026-11-30T16:00:00Z", compound: "tirzepatide", dose_mg: 3 },
    { taken_at: "2026-12-06T19:52:00Z", compound: "retatrutide", dose_mg: 1.4 },
    { taken_at: "2026-12-13T22:22:00Z", compound: "retatrutide", dose_mg: 2.6 },
  ];
  const dec7 = Date.parse("2026-12-07T16:00:00Z");
  const dec14 = Date.parse("2026-12-14T16:00:00Z");
  assert.equal(levelMg(doses, protocol, "retatrutide", first - 3600000), null);
  assert.equal(levelMg(doses, protocol, "retatrutide", dec7), 1.4 * 0.5 ** ((dec7 - first) / 3600000 / 144));
  assert.ok(levelMg(doses, protocol, "tirzepatide", dec7) > 1);
  const both = 1.4 * 0.5 ** ((dec14 - first) / 3600000 / 144) + 2.6 * 0.5 ** ((dec14 - second) / 3600000 / 144);
  assert.equal(levelMg(doses, protocol, "retatrutide", dec14), both);
  const blank = [{ taken_at: "2026-12-01T16:00:00Z", compound: "", dose_mg: 2 }];
  assert.equal(levelMg(blank, protocol, "tirzepatide", Date.parse("2026-12-01T16:00:00Z")), 2);
});

test("the countdown reads the next open plan row instead of repeating the first dose", () => {
  const now = new Date("2026-12-14T22:00:00Z");
  const doses = [
    { taken_at: "2026-12-06T19:52:00Z", compound: "retatrutide", dose_mg: 1.4 },
    { taken_at: "2026-12-13T22:22:00Z", compound: "retatrutide", dose_mg: 2.6 },
  ];
  const plan = [
    { planned_on: "2026-12-06", scheduled_at: "2026-12-06T16:00:00Z", compound: "retatrutide", dose_mg: 2.5 },
    { planned_on: "2026-12-13", scheduled_at: "2026-12-13T16:00:00Z", compound: "retatrutide", dose_mg: 2.5 },
    { planned_on: "2026-12-21", scheduled_at: "2026-12-21T16:00:00Z", compound: "retatrutide", dose_mg: 2.5 },
  ];
  const countdown = doseCountdown(doses, plan, DEFAULT_TIME_ZONE, now);
  assert.equal(countdown.next.day, "2026-12-21");
  assert.equal(countdown.next.dose_mg, 2.5);
  assert.deepEqual(countdown.stale, []);
  assert.ok(Math.abs(countdown.hours - (Date.parse("2026-12-21T16:00:00Z") - now.getTime()) / 3600000) < 1e-9);
  assert.equal(localInstant("2026-12-14", 10, 0), Date.parse("2026-12-14T16:00:00Z"));
});

test("a fast past 14 hours is over the cap and protein left uses today's total", () => {
  const now = new Date("2026-12-14T22:00:00Z");
  const meals = [
    { eaten_at: "2026-12-14T02:00:00Z", item: "Late snack", calories: 400, protein_g: 20 },
    { eaten_at: "2026-12-14T14:15:00Z", item: "Breakfast", calories: 520, protein_g: 35 },
  ];
  const fast = fastStatus(meals, DEFAULT_TIME_ZONE, now);
  assert.equal(fast.capHours, FAST_CAP_HOURS);
  assert.equal(fast.over, false);
  assert.ok(Math.abs(fast.hours - 7.75) < 1e-9);
  const over = fastStatus([{ eaten_at: "2026-12-14T02:00:00Z" }], DEFAULT_TIME_ZONE, now);
  assert.equal(over.over, true);
  const board = todayNutrition(
    [{ date: "2026-12-14", calories: 520, protein_g: 35 }],
    meals,
    { calories: 2000, protein: 140 },
    "2026-12-14"
  );
  assert.equal(board.proteinLeft, 105);
  assert.equal(board.calorieLeft, 1480);
  const fromMeals = todayNutrition([], meals, { calories: 2000, protein: 140 }, "2026-12-14");
  // 02:00Z is still Dec 13 in Chicago, so only breakfast counts for the 14th.
  assert.equal(fromMeals.protein, 35);
  assert.equal(fromMeals.calories, 520);
});

test("a flat stretch after a low is a stall, and the trend does not depend on the window", () => {
  const weights = [
    ["2026-11-16T15:00:00Z", 264],
    ["2026-11-20T15:00:00Z", 261],
    ["2026-11-24T15:00:00Z", 257.3],
    ["2026-11-27T15:00:00Z", 257.8],
    ["2026-12-01T15:00:00Z", 258.0],
    ["2026-12-05T15:00:00Z", 258.2],
    ["2026-12-10T15:00:00Z", 258.1],
    ["2026-12-14T15:00:00Z", 258.0],
  ].map(([measured_at, weight_lb]) => ({ measured_at, weight_lb }));
  const now = new Date("2026-12-14T22:00:00Z");
  const full = timedWeightTrend(weights);
  const recent = stallReport(weights, DEFAULT_TIME_ZONE, 14, now);
  const month = stallReport(weights, DEFAULT_TIME_ZONE, 28, now);
  assert.equal(recent.ready, true);
  assert.equal(recent.verdict, "flat");
  assert.ok(Math.abs(recent.pctPerWeek) < 0.25);
  assert.equal(recent.lowLb, 257.8);
  assert.equal(month.verdict, "losing");
  assert.equal(month.lowDay, "2026-11-24");
  assert.equal(full.find((point) => point.day === "2026-12-05").trend, recent.points.find((point) => point.day === "2026-12-05").trend);
  const thin = stallReport(weights.slice(0, 2), DEFAULT_TIME_ZONE, 14, now);
  assert.equal(thin.ready, false);
});

test("meal and weigh-in gaps ignore today and count earlier empty days", () => {
  const now = new Date("2026-12-14T22:00:00Z");
  const meals = [
    { eaten_at: "2026-12-01T15:00:00Z" },
    { eaten_at: "2026-12-14T14:00:00Z" },
  ];
  const weights = [
    { measured_at: "2026-12-10T15:00:00Z", weight_lb: 258 },
    { measured_at: "2026-12-14T15:00:00Z", weight_lb: 258 },
  ];
  const gaps = loggingGaps(meals, weights, DEFAULT_TIME_ZONE, now, 7);
  assert.equal(gaps.todayLogged, true);
  assert.equal(gaps.weighedToday, true);
  assert.equal(gaps.weighGapDays, 0);
  assert.ok(gaps.missingMealDays.includes("2026-12-12"));
  assert.equal(gaps.missingMealDays.includes("2026-12-14"), false);
  assert.ok(gaps.missingWeighDays.includes("2026-12-11"));
  assert.equal(gaps.missingWeighDays.includes("2026-12-10"), false);
});

test("sleep recovery flags a short, late, irregular fortnight when the metrics are there", () => {
  const days = ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05", "2026-12-06", "2026-12-07"];
  const hours = [5.8, 6.1, 5.4, 6.4, 5.9, 6.2, 6.0];
  const bedtimes = [22.1, 1.8, 23.0, 3.2, 0.4, 2.6, 23.5];
  const daily = days.map((day, i) => ({ day, sleep_hours: hours[i], resting_hr: 64 + i, hrv_ms: 48 - i }));
  const health = { sleep_bedtime_hour: days.map((day, i) => [day, bedtimes[i]]) };
  const sleep = sleepRecovery(daily, health, DEFAULT_TIME_ZONE, new Date("2026-12-08T18:00:00Z"));
  assert.equal(sleep.nights, 7);
  assert.equal(sleep.short, true);
  assert.equal(sleep.late, true);
  assert.equal(sleep.irregular, true);
  assert.equal(sleep.lastNight.day, "2026-12-07");
  assert.equal(sleep.rhr.value, 70);
  assert.ok(sleep.hrv.median > 0);
  const quiet = sleepRecovery([], {}, DEFAULT_TIME_ZONE, new Date("2026-12-08T18:00:00Z"));
  assert.equal(quiet.avgSleep, null);
  assert.equal(quiet.late, false);
});

test("sparse chart points are spaced by elapsed calendar days", () => {
  assert.deepEqual(chartDayPositions(["2026-11-18", "2026-11-19", "2026-12-07"]), [0, 1 / 19, 1]);
  assert.deepEqual(chartDayPositions(["2025-03-08", "2025-03-09", "2025-03-10"]), [0, 0.5, 1]);
  assert.deepEqual(chartDayPositions(["2026-12-07"]), [0.5]);
});
