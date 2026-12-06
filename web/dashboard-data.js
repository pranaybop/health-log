const dayFormatters = new Map();
function dateParts(date, tz) {
  if (!dayFormatters.has(tz)) {
    dayFormatters.set(tz, new Intl.DateTimeFormat("en-US", {
      timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", hourCycle: "h23",
    }));
  }
  return Object.fromEntries(dayFormatters.get(tz).formatToParts(date).map(({type, value}) => [type, value]));
}

export function localDayKey(date = new Date(), tz = "America/Chicago") {
  if (!Number.isFinite(date.getTime())) return "";
  const {year, month, day} = dateParts(date, tz);
  return `${year}-${month}-${day}`;
}

export function shiftDay(dayStr, deltaDays) {
  const [y, m, d] = String(dayStr).slice(0, 10).split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + deltaDays));
  return dt.toISOString().slice(0, 10);
}

// Take a historical snapshot at the end of the selected local day, and today's at the current time.
export function snapshotTime(day, tz) {
  const now = Date.now();
  const today = localDayKey(new Date(now), tz);
  if (day === today) return now;
  const midnight = Date.parse(shiftDay(day, 1));
  const offsetAt = (ms) => {
    const {year, month, day, hour, minute} = dateParts(new Date(ms), tz);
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
