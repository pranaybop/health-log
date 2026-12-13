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

// When the food day ends (profile.settings.day_start_hour): 0 (midnight) up to 6 (6 AM), whole
// hours, the same rule as the app and the daily_totals view.
export function dayStartHour(settings) {
  const raw = settings?.day_start_hour;
  if (typeof raw !== "number" || !Number.isFinite(raw)) return 0;
  return Math.min(6, Math.max(0, Math.floor(raw)));
}

// The food day a meal belongs to: with a 2 AM day start, a 1 AM snack counts for the day before.
export function foodDayKey(input = new Date(), tz = DEFAULT_TIME_ZONE, startHour = 0) {
  if (input == null || input === "") return "";
  const date = input instanceof Date ? input : new Date(input);
  if (!Number.isFinite(date.getTime())) return "";
  const hours = dayStartHour({ day_start_hour: Number(startHour) });
  const {year, month, day, hour} = dateParts(date, tz);
  const key = `${year}-${month}-${day}`;
  return Number(hour) < hours ? shiftDay(key, -1) : key;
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
