export const DEFAULT_TIME_ZONE = "America/Chicago";

const dayFormatters = new Map();

export function safeTimeZone(tz) {
  const candidate = typeof tz === "string" ? tz.trim() : "";
  if (!candidate) return DEFAULT_TIME_ZONE;
  if (dayFormatters.has(candidate)) return candidate;
  try {
    dayFormatters.set(candidate, new Intl.DateTimeFormat("en-US", {
      timeZone: candidate, year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", hourCycle: "h23",
    }));
    return candidate;
  } catch {
    return DEFAULT_TIME_ZONE;
  }
}

function getFormatter(tz) {
  const validTz = safeTimeZone(tz);
  if (!dayFormatters.has(validTz)) {
    dayFormatters.set(validTz, new Intl.DateTimeFormat("en-US", {
      timeZone: validTz, year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", hourCycle: "h23",
    }));
  }
  return dayFormatters.get(validTz);
}

function dateParts(date, tz) {
  return Object.fromEntries(getFormatter(tz).formatToParts(date).map(({type, value}) => [type, value]));
}

export function localDayKey(input = new Date(), tz = DEFAULT_TIME_ZONE) {
  if (input == null || input === "") return "";
  const date = input instanceof Date ? input : new Date(input);
  if (!Number.isFinite(date.getTime())) return "";
  const {year, month, day} = dateParts(date, tz);
  return `${year}-${month}-${day}`;
}

export function shiftDay(dayStr, deltaDays) {
  const [y, m, d] = String(dayStr).slice(0, 10).split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + deltaDays));
  return dt.toISOString().slice(0, 10);
}

function calendarDayTime(day) {
  if (typeof day !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return NaN;
  const time = Date.parse(`${day}T00:00:00Z`);
  return Number.isFinite(time) && new Date(time).toISOString().slice(0, 10) === day ? time : NaN;
}

// The saved day is the last input date. The model predicts the following health day.
export function forecastWindow(sourceDay, today) {
  if (!Number.isFinite(calendarDayTime(sourceDay))) return { day: null, state: "unavailable" };
  const day = shiftDay(sourceDay, 1);
  const state = day < today ? "expired"
    : day === today ? "today"
    : day === shiftDay(today, 1) ? "tomorrow" : "unavailable";
  return { day, state };
}

// Calendar days stay evenly spaced even across local daylight-saving transitions.
export function chartDayPositions(labels) {
  const times = labels.map(calendarDayTime);
  const span = times.at(-1) - times[0];
  if (span > 0 && times.every((time, i) => Number.isFinite(time) && (i === 0 || time > times[i - 1]))) {
    return times.map((time) => (time - times[0]) / span);
  }
  return labels.map((_, i) => labels.length === 1 ? 0.5 : i / (labels.length - 1));
}

export function localDayCutoff(days, tz = DEFAULT_TIME_ZONE, now = new Date()) {
  const today = localDayKey(now, tz);
  return today ? shiftDay(today, -days) : "";
}

export function filterByDays(items, getDay, days, tz = DEFAULT_TIME_ZONE, now = new Date()) {
  if (!Array.isArray(items)) return [];
  if (!days || days >= 9999) return items;
  const cutoff = localDayCutoff(days, tz, now);
  return items.filter((item) => {
    const day = String(getDay(item) || "").slice(0, 10);
    return day >= cutoff;
  });
}

export function computeEMA(values, alpha = 0.25) {
  const out = [];
  let ema = null;
  for (const v of values) {
    if (v === null || !Number.isFinite(v)) {
      out.push(ema);
      continue;
    }
    ema = ema === null ? v : alpha * v + (1 - alpha) * ema;
    out.push(ema);
  }
  return out;
}

function dailyWeights(weights, tz) {
  const byDay = new Map();
  for (const w of weights || []) {
    const day = localDayKey(w?.measured_at, tz);
    const raw = w?.weight_lb;
    const val = raw == null || (typeof raw === "string" && !raw.trim()) ? null : Number(raw);
    if (!day || val === null || !Number.isFinite(val)) continue;
    const ts = new Date(w.measured_at).getTime();
    const prev = byDay.get(day);
    if (!prev || ts >= prev.ts) {
      byDay.set(day, { ts, val });
    }
  }
  return byDay;
}

// Compute EMA across full history before applying any range window so range toggles never shift it.
export function buildWeightTrendSeries(weights, tz = DEFAULT_TIME_ZONE, days = 9999, options = {}) {
  const { alpha = 0.25, now = new Date() } = options;
  const byDay = dailyWeights(weights, tz);
  const allDays = [...byDay.keys()].sort();
  const weightByDay = new Map(allDays.map((day) => [day, byDay.get(day).val]));
  const allVals = allDays.map((day) => weightByDay.get(day));
  const allEma = computeEMA(allVals, alpha);
  const emaByDay = new Map(allDays.map((day, i) => [day, allEma[i]]));
  const fullPoints = allDays.map((day, i) => ({ day, weight: allVals[i], ema: allEma[i] }));
  const points = filterByDays(fullPoints, (p) => p.day, days, tz, now);
  return { points, weightByDay, emaByDay };
}

/** Estimate maintenance from food and weight measured over the same period. */
export function estimateMaintenance(totalsByDay, weights, { today, tz, calorieTarget }) {
  const cutoff = shiftDay(today, -28);
  const weighIns = [...dailyWeights(weights, tz).entries()]
    .filter(([day, { val }]) => day >= cutoff && day < today && val > 0)
    .sort(([a], [b]) => a.localeCompare(b));
  const firstDay = weighIns[0]?.[0];
  const lastDay = weighIns.at(-1)?.[0];
  const food = [];
  for (const [day, row] of totalsByDay) {
    // Food from the day of the final weigh-in can come after the reading.
    if (!firstDay || day < firstDay || day >= lastDay) continue;
    const calories = Number(row.calories);
    if (Number.isFinite(calories) && calories >= 800) food.push(calories);
  }

  const result = {
    estTdee: null, weeklyRateLb: null, confidence: "Learning", nextTarget: null,
    food28Count: food.length, weight28Count: weighIns.length,
  };
  const firstTime = calendarDayTime(firstDay);
  const span = (calendarDayTime(lastDay) - firstTime) / 86400000;
  if (!(span >= 14) || weighIns.length < 6 || food.length < Math.max(10, Math.ceil(span * 0.5))) return result;

  const xs = weighIns.map(([day]) => (calendarDayTime(day) - firstTime) / 86400000);
  const ys = weighIns.map(([, { val }]) => val);
  const mean = (values) => values.reduce((sum, value) => sum + value, 0) / values.length;
  const mx = mean(xs);
  const my = mean(ys);
  let covariance = 0;
  let variance = 0;
  for (let i = 0; i < xs.length; i++) {
    covariance += (xs[i] - mx) * (ys[i] - my);
    variance += (xs[i] - mx) ** 2;
  }
  const slope = covariance / variance;
  const estimate = mean(food) - slope * 3500;
  // Same plausibility bounds used by the iPhone app.
  if (!(estimate >= 1000 && estimate <= 6000)) return result;

  result.estTdee = Math.round(estimate);
  result.weeklyRateLb = slope * 7;
  result.confidence = span >= 21 && weighIns.length >= 10 && food.length >= Math.max(18, Math.ceil(span * 0.7))
    ? "High confidence" : "Estimated";
  if (calorieTarget > 0) {
    const desiredLoss = Math.min(2, ys.at(-1) * 0.0075);
    const target = result.estTdee - desiredLoss * 3500 / 7;
    const delta = Math.max(-150, Math.min(150, target - calorieTarget));
    result.nextTarget = Math.max(1500, Math.min(2600, Math.round((calorieTarget + delta) / 25) * 25));
  }
  return result;
}

// Take a historical snapshot at the end of the selected local day, and today's at the current time.
export function snapshotTime(day, tz = DEFAULT_TIME_ZONE) {
  const validTz = safeTimeZone(tz);
  const now = Date.now();
  const today = localDayKey(new Date(now), validTz);
  if (day === today) return now;
  const midnight = Date.parse(shiftDay(day, 1));
  const offsetAt = (ms) => {
    const {year, month, day, hour, minute} = dateParts(new Date(ms), validTz);
    return Date.UTC(+year, +month - 1, +day, +hour % 24, +minute) - ms;
  };
  return midnight - offsetAt(midnight - offsetAt(midnight)) - 1;
}

export const FAST_CAP_HOURS = 14;
/** Slower than this share of body weight per week counts as flat, not a loss or a gain. */
export const STALL_BAND_PCT = 0.25;

export function compoundKey(compound) {
  return String(compound ?? "").trim().toLowerCase();
}

export function isGlp1Compound(compound) {
  const key = compoundKey(compound);
  return key === "" || key === "tirzepatide" || key === "retatrutide" || key === "semaglutide";
}

export function halfLifeHours(compound, protocol) {
  const key = compoundKey(compound) || "tirzepatide";
  for (const row of protocol || []) {
    if (compoundKey(row?.compound) !== key) continue;
    const hours = Number(row.half_life_hours);
    if (hours > 0) return hours;
  }
  if (key === "retatrutide") return 144;
  if (key === "semaglutide") return 168;
  return 120;
}

function doseTime(dose) {
  const at = new Date(dose?.taken_at).getTime();
  return Number.isFinite(at) ? at : NaN;
}

function takenGlp1(doses) {
  return (doses || []).filter((dose) => isGlp1Compound(dose?.compound) && dose?.skipped !== true && Number.isFinite(doseTime(dose)) && Number(dose.dose_mg) > 0);
}

/** UTC instant whose clock in `tz` reads `day` at `hour`:`minute`. */
export function localInstant(day, hour, minute, tz = DEFAULT_TIME_ZONE) {
  if (!Number.isFinite(calendarDayTime(day))) return NaN;
  const validTz = safeTimeZone(tz);
  const [y, m, d] = day.split("-").map(Number);
  const want = Date.UTC(y, m - 1, d, hour, minute);
  let ms = want;
  for (let i = 0; i < 3; i++) {
    const parts = dateParts(new Date(ms), validTz);
    const seen = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour % 24, +parts.minute);
    ms += want - seen;
  }
  return ms;
}

/**
 * When retatrutide actually started. A logged dose wins over profile settings,
 * and both win over a paused protocol row or any built-in date.
 */
export function glp1Switch(doses, protocol, settings, tz = DEFAULT_TIME_ZONE) {
  const shots = takenGlp1(doses)
    .filter((dose) => compoundKey(dose.compound) === "retatrutide")
    .sort((a, b) => doseTime(a) - doseTime(b));
  if (shots.length) {
    const first = shots[0];
    return {
      day: localDayKey(first.taken_at, tz),
      at: doseTime(first),
      mg: Number(first.dose_mg),
      source: "dose",
      compound: "retatrutide",
    };
  }
  const configured = settings?.switchOn || settings?.switch_on;
  const day = String(configured || "").slice(0, 10);
  if (/^\d{4}-\d{2}-\d{2}$/.test(day) && Number.isFinite(calendarDayTime(day))) {
    return {
      day,
      at: localInstant(day, 12, 0, tz),
      mg: null,
      source: "settings",
      compound: compoundKey(settings?.switchCompound || settings?.switch_compound) || "retatrutide",
    };
  }
  return null;
}

/** The sheet date on the retatrutide protocol row, which may still say the old plan. */
export function protocolSwitch(protocol) {
  const row = (protocol || []).find((item) => compoundKey(item?.compound) === "retatrutide" && item?.started_on);
  if (!row) return null;
  const day = String(row.started_on).slice(0, 10);
  return /^\d{4}-\d{2}-\d{2}$/.test(day) ? { day, status: String(row.status || "") } : null;
}

export function levelMg(doses, protocol, compound, atMs, extraShots = []) {
  const key = compoundKey(compound) || "tirzepatide";
  let total = 0;
  let any = false;
  const shots = [
    ...takenGlp1(doses).filter((dose) => (compoundKey(dose.compound) || "tirzepatide") === key),
    ...(extraShots || []).filter((shot) => (compoundKey(shot.compound) || "tirzepatide") === key && Number(shot.dose_mg) > 0),
  ];
  for (const shot of shots) {
    const at = doseTime(shot);
    if (!Number.isFinite(at) || at > atMs) continue;
    const hours = (atMs - at) / 3600000;
    total += Number(shot.dose_mg) * Math.pow(0.5, hours / halfLifeHours(shot.compound || key, protocol));
    any = true;
  }
  return any ? total : null;
}

function planRows(dosePlan) {
  return (dosePlan || [])
    .filter((row) => isGlp1Compound(row?.compound) && Number(row?.dose_mg) > 0 && /^\d{4}-\d{2}-\d{2}/.test(String(row?.planned_on || "")))
    .map((row) => ({ ...row, day: String(row.planned_on).slice(0, 10), compound: compoundKey(row.compound) || "tirzepatide" }))
    .sort((a, b) => a.day.localeCompare(b.day) || a.compound.localeCompare(b.compound));
}

/**
 * Plan rows a logged shot has not covered. A shot closes the same local day,
 * a slot within 12 hours of its scheduled time, or a slot up to 3 days later.
 * Past rows left open after a later shot of that drug are stale sheet lines.
 */
export function doseCountdown(doses, dosePlan, tz = DEFAULT_TIME_ZONE, now = new Date()) {
  const rows = planRows(dosePlan);
  const closed = new Set();
  const shots = takenGlp1(doses).slice().sort((a, b) => doseTime(a) - doseTime(b));
  for (const dose of shots) {
    const compound = compoundKey(dose.compound) || "tirzepatide";
    const day = localDayKey(dose.taken_at, tz);
    const at = doseTime(dose);
    const open = rows.filter((row) => row.compound === compound && !closed.has(row));
    let match = open.find((row) => row.day === day);
    if (!match) {
      match = open.find((row) => {
        const slot = new Date(row.scheduled_at).getTime();
        return Number.isFinite(slot) && Math.abs(slot - at) <= 12 * 3600000;
      });
    }
    if (!match && day) {
      const earlyUntil = shiftDay(day, 3);
      match = open.find((row) => row.day > day && row.day <= earlyUntil);
    }
    if (match) closed.add(match);
  }
  const today = localDayKey(now, tz);
  const open = rows.filter((row) => !closed.has(row));
  const upcoming = open.filter((row) => row.day >= today);
  const stale = open.filter((row) => row.day < today);
  const next = upcoming[0] || null;
  let at = null;
  if (next) {
    const scheduled = new Date(next.scheduled_at).getTime();
    at = Number.isFinite(scheduled) ? scheduled : localInstant(next.day, 10, 0, tz);
  }
  return {
    next,
    at,
    hours: at == null ? null : (at - now.getTime()) / 3600000,
    upcoming,
    stale,
  };
}

export function fastStatus(meals, tz = DEFAULT_TIME_ZONE, now = new Date(), capHours = FAST_CAP_HOURS) {
  let last = null;
  for (const meal of meals || []) {
    const at = new Date(meal?.eaten_at).getTime();
    if (!Number.isFinite(at) || at > now.getTime()) continue;
    if (!last || at > last.at) last = { at, day: localDayKey(meal.eaten_at, tz), item: meal.item || "" };
  }
  if (!last) return { hours: null, capHours, over: false, last: null };
  const hours = (now.getTime() - last.at) / 3600000;
  return { hours, capHours, over: hours > capHours, last };
}

export function todayNutrition(totals, meals, goals, today, tz = DEFAULT_TIME_ZONE) {
  const row = (totals || []).find((item) => String(item?.date || "").slice(0, 10) === today);
  let calories = Number(row?.calories);
  let protein = Number(row?.protein_g);
  if (!row) {
    calories = 0;
    protein = 0;
    let any = false;
    for (const meal of meals || []) {
      if (localDayKey(meal?.eaten_at, tz) !== today) continue;
      any = true;
      calories += Number(meal.calories) || 0;
      protein += Number(meal.protein_g) || 0;
    }
    if (!any) {
      calories = null;
      protein = null;
    }
  } else {
    if (!Number.isFinite(calories)) calories = null;
    if (!Number.isFinite(protein)) protein = null;
  }
  const calorieTarget = Number(goals?.calories) > 0 ? Number(goals.calories) : null;
  const proteinTarget = Number(goals?.protein) > 0 ? Number(goals.protein) : null;
  return {
    calories,
    protein,
    calorieTarget,
    proteinTarget,
    calorieLeft: calories == null || calorieTarget == null ? null : calorieTarget - calories,
    proteinLeft: protein == null || proteinTarget == null ? null : proteinTarget - protein,
  };
}

/** 7-day time-constant trend. A long gap moves the line; a second weigh-in the same hour barely does. */
export function timedWeightTrend(weights, tz = DEFAULT_TIME_ZONE, tauDays = 7) {
  const rows = [];
  for (const weight of weights || []) {
    const at = new Date(weight?.measured_at).getTime();
    const lb = Number(weight?.weight_lb);
    if (!Number.isFinite(at) || !Number.isFinite(lb)) continue;
    rows.push({ at, lb, day: localDayKey(weight.measured_at, tz) });
  }
  rows.sort((a, b) => a.at - b.at);
  let trend = null;
  let prev = null;
  return rows.map((row) => {
    if (trend == null) trend = row.lb;
    else {
      const dtDays = Math.max(0, (row.at - prev) / 86400000);
      trend += (1 - Math.exp(-dtDays / tauDays)) * (row.lb - trend);
    }
    prev = row.at;
    return { ...row, trend };
  });
}

export function stallReport(weights, tz = DEFAULT_TIME_ZONE, days = 28, now = new Date(), tauDays = 7) {
  const points = timedWeightTrend(weights, tz, tauDays).filter((point) => point.at <= now.getTime());
  const blank = { ready: false, verdict: "unknown", weeklyLb: null, pctPerWeek: null, points };
  if (points.length < 2) return { ...blank, reason: "At least two weigh-ins are needed." };
  const last = points[points.length - 1];
  const full = !days || days >= 9999;
  const cutoff = full ? points[0].at : last.at - days * 86400000;
  let anchor = null;
  if (!full) {
    const before = [...points].reverse().find((point) => point.at <= cutoff);
    if (before && cutoff - before.at <= 7 * 86400000) anchor = before;
  }
  if (!anchor) anchor = points.find((point) => point.at >= cutoff && point.at <= last.at) || null;
  if (!anchor || anchor === last) return { ...blank, reason: "This range does not cover two weigh-ins." };
  const spanDays = (last.at - anchor.at) / 86400000;
  const inWindow = points.filter((point) => point.at >= anchor.at && point.at <= last.at);
  if (inWindow.length < 4 || spanDays < 10) {
    return { ...blank, reason: `Only ${inWindow.length} weigh-ins across ${Math.round(spanDays)} days. A rate needs four readings and at least 10 days.` };
  }
  const weeklyLb = (last.trend - anchor.trend) / spanDays * 7;
  const pctPerWeek = last.trend ? weeklyLb / last.trend * 100 : null;
  let verdict = "flat";
  if (pctPerWeek <= -STALL_BAND_PCT) verdict = "losing";
  else if (pctPerWeek >= STALL_BAND_PCT) verdict = "gaining";
  const low = inWindow.reduce((best, point) => point.lb < best.lb ? point : best, inWindow[0]);
  return {
    ready: true,
    verdict,
    weeklyLb,
    pctPerWeek,
    trend: last.trend,
    scale: last.lb,
    spanDays,
    weighIns: inWindow.length,
    anchorDay: anchor.day,
    lastDay: last.day,
    lowLb: low.lb,
    lowDay: low.day,
    daysSinceLow: Math.round((calendarDayTime(last.day) - calendarDayTime(low.day)) / 86400000),
    reason: "",
    points,
  };
}

function daySpan(fromDay, toDay) {
  const days = [];
  if (!fromDay || !toDay || fromDay > toDay) return days;
  for (let day = fromDay; day <= toDay; day = shiftDay(day, 1)) days.push(day);
  return days;
}

export function loggingGaps(meals, weights, tz = DEFAULT_TIME_ZONE, now = new Date(), lookback = 14) {
  const today = localDayKey(now, tz);
  const start = today ? shiftDay(today, -(lookback - 1)) : "";
  const mealDays = new Set();
  for (const meal of meals || []) {
    const at = new Date(meal?.eaten_at).getTime();
    if (!Number.isFinite(at) || at > now.getTime()) continue;
    const day = localDayKey(meal.eaten_at, tz);
    if (day) mealDays.add(day);
  }
  const windowDays = daySpan(start, today);
  const missingMealDays = windowDays.filter((day) => day < today && !mealDays.has(day));
  let lastWeigh = null;
  const weighDays = new Set();
  for (const weight of weights || []) {
    const at = new Date(weight?.measured_at).getTime();
    if (!Number.isFinite(at) || at > now.getTime()) continue;
    const day = localDayKey(weight.measured_at, tz);
    if (!day) continue;
    weighDays.add(day);
    if (!lastWeigh || at >= lastWeigh.at) lastWeigh = { at, day, lb: Number(weight.weight_lb) };
  }
  const missingWeighDays = windowDays.filter((day) => day < today && !weighDays.has(day));
  let weighGapDays = null;
  if (lastWeigh && today) {
    weighGapDays = Math.round((calendarDayTime(today) - calendarDayTime(lastWeigh.day)) / 86400000);
  }
  return {
    today,
    lookback,
    todayLogged: mealDays.has(today),
    weighedToday: weighDays.has(today),
    missingMealDays,
    missingWeighDays,
    lastWeigh,
    weighGapDays,
  };
}

function finiteMetric(healthMetrics, key) {
  const pts = healthMetrics?.[key];
  if (!Array.isArray(pts)) return [];
  return pts
    .map((point) => ({ day: String(point?.[0] || "").slice(0, 10), value: Number(point?.[1]) }))
    .filter((point) => /^\d{4}-\d{2}-\d{2}$/.test(point.day) && Number.isFinite(point.value));
}

function mean(values) {
  return values.length ? values.reduce((sum, value) => sum + value, 0) / values.length : null;
}

function median(values) {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

/** Hours from the previous noon, so 00:30 and 23:30 sit next to each other. */
function bedtimeClock(hour) {
  return hour < 12 ? hour + 24 : hour;
}

export function sleepRecovery(dailyHealth, healthMetrics, tz = DEFAULT_TIME_ZONE, now = new Date()) {
  const today = localDayKey(now, tz);
  const start = today ? shiftDay(today, -14) : "";
  const nights = (dailyHealth || [])
    .map((row) => ({ day: String(row?.day || "").slice(0, 10), hours: Number(row?.sleep_hours), rhr: Number(row?.resting_hr), hrv: Number(row?.hrv_ms) }))
    .filter((row) => row.day && row.day >= start && row.day <= today)
    .sort((a, b) => a.day.localeCompare(b.day));
  const asleep = nights.filter((row) => Number.isFinite(row.hours));
  const prior = asleep.filter((row) => row.day < today);
  const sample = prior.length ? prior : asleep;
  const latest = asleep.reduce((best, row) => !best || row.day > best.day ? row : best, null);
  const bedtimes = finiteMetric(healthMetrics, "sleep_bedtime_hour").filter((point) => point.day >= start && point.day <= today);
  const clocks = bedtimes.map((point) => bedtimeClock(point.value));
  const bedtimeMean = mean(clocks);
  let bedtimeSpread = null;
  if (clocks.length >= 2) {
    const center = bedtimeMean;
    const variance = clocks.reduce((sum, value) => sum + (value - center) ** 2, 0) / (clocks.length - 1);
    bedtimeSpread = Math.sqrt(variance);
  }
  const rhr = nights.map((row) => row.rhr).filter(Number.isFinite);
  const hrv = nights.map((row) => row.hrv).filter(Number.isFinite);
  const latestRhr = [...nights].reverse().find((row) => Number.isFinite(row.rhr)) || nights.find((row) => Number.isFinite(row.rhr));
  const latestHrv = [...nights].reverse().find((row) => Number.isFinite(row.hrv)) || nights.find((row) => Number.isFinite(row.hrv));
  const avgSleep = mean(sample.map((row) => row.hours));
  return {
    nights: sample.length,
    avgSleep,
    short: avgSleep != null && sample.length >= 4 && avgSleep < 6.5,
    lastNight: latest,
    bedtimeNights: bedtimes.length,
    bedtimeMeanHour: bedtimeMean == null ? null : (bedtimeMean >= 24 ? bedtimeMean - 24 : bedtimeMean),
    bedtimeSpread,
    late: bedtimeMean != null && bedtimes.length >= 4 && (bedtimeMean >= 23.5),
    irregular: bedtimeSpread != null && bedtimes.length >= 5 && bedtimeSpread >= 1,
    rhr: latestRhr ? { day: latestRhr.day, value: latestRhr.rhr, median: median(rhr) } : null,
    hrv: latestHrv ? { day: latestHrv.day, value: latestHrv.hrv, median: median(hrv) } : null,
  };
}

// Sign-in and refresh return the same envelope from log-auth.
export function readAccountSession(response, remember, previous = {}) {
  const session = response?.session;
  if (typeof session?.access_token !== "string" || !session.access_token) {
    throw new Error("Sign-in returned an incomplete session. Please sign in again.");
  }
  return {
    mode: "account",
    access_token: session.access_token,
    refresh_token: session.refresh_token || previous.refresh_token,
    expires_at: session.expires_at,
    email: session.user?.email || previous.email,
    remember,
  };
}
