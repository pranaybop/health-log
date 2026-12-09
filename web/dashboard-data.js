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

// Deduplicate weigh-ins by local day (keeping the latest reading per day) and compute EMA
// across full history before applying any range window so range toggles never shift EMA values.
export function buildWeightTrendSeries(weights, tz = DEFAULT_TIME_ZONE, days = 9999, options = {}) {
  const { alpha = 0.25, now = new Date() } = options;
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
  const allDays = [...byDay.keys()].sort();
  const weightByDay = new Map(allDays.map((day) => [day, byDay.get(day).val]));
  const allVals = allDays.map((day) => weightByDay.get(day));
  const allEma = computeEMA(allVals, alpha);
  const emaByDay = new Map(allDays.map((day, i) => [day, allEma[i]]));
  const fullPoints = allDays.map((day, i) => ({ day, weight: allVals[i], ema: allEma[i] }));
  const points = filterByDays(fullPoints, (p) => p.day, days, tz, now);
  return { points, weightByDay, emaByDay };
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
