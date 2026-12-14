import {
  DEFAULT_TIME_ZONE,
  safeTimeZone,
  localDayKey,
  shiftDay,
  filterByDays,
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
  stallReport,
  loggingGaps,
  sleepRecovery,
  localInstant,
  FAST_CAP_HOURS,
} from "./dashboard-data.js?v=personal-1";

(() => {
  const SUPABASE_FUNCTIONS = "https://qnbshmenmurdaogslmrj.supabase.co/functions/v1";
  const AUTH_URL = `${SUPABASE_FUNCTIONS}/log-auth`;
  const DASHBOARD_URL = `${SUPABASE_FUNCTIONS}/log-dashboard`;
  const STORAGE_KEY = "health_log_web_session_v1";

  const state = {
    auth: null,
    dashboard: null,
    dashboardEtag: null,
    activeView: "overview",
    weightRange: 90,
    healthRange: 30,
    nutritionRange: 30,
    selectedMealDay: null,
    mealSearch: "",
    workoutActivity: "all",
    workoutSearch: "",
    weightSearch: "",
    // Deep Dive state
    compareA: "weight",
    compareB: "glp1",
    compareRange: 90,
    stallRange: 14,
    demo: false,
    // Day Inspector
    drawerDay: null,
  };

  // Registry of rendered charts for interactive hover scrubbing & click-to-inspect
  const chartRegistry = new Map();
  let chartSeq = 0;

  const $ = (id) => document.getElementById(id);
  const nowDate = () => (state.demo && state.dashboard?.as_of ? new Date(state.dashboard.as_of) : new Date());
  const esc = (s) =>
    String(s ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#39;");

  const num = (v) => {
    if (v == null || typeof v === "string" && !v.trim()) return null;
    const n = Number(v);
    return Number.isFinite(n) ? n : null;
  };
  const fmt = (v, digits = 0) => {
    const n = num(v);
    return n === null
      ? "—"
      : n.toLocaleString(undefined, { minimumFractionDigits: digits, maximumFractionDigits: digits });
  };

  function formatShortDate(dayStr, includeYear = false) {
    if (!dayStr) return "—";
    const [y, m, d] = String(dayStr).slice(0, 10).split("-").map(Number);
    if (!y || !m || !d) return dayStr;
    return new Date(y, m - 1, d).toLocaleDateString(undefined, { month: "short", day: "numeric", year: includeYear === true ? "numeric" : undefined });
  }

  function formatFullDate(dayStr) {
    if (!dayStr) return "—";
    const [y, m, d] = String(dayStr).slice(0, 10).split("-").map(Number);
    if (!y || !m || !d) return dayStr;
    return new Date(y, m - 1, d).toLocaleDateString(undefined, {
      weekday: "short",
      month: "short",
      day: "numeric",
      year: "numeric",
    });
  }

  function formatDateTime(iso, tz = DEFAULT_TIME_ZONE) {
    if (!iso) return "—";
    const dt = new Date(iso);
    if (Number.isNaN(dt.getTime())) return iso;
    return dt.toLocaleString(undefined, {
      timeZone: safeTimeZone(tz),
      month: "short",
      day: "numeric",
      hour: "numeric",
      minute: "2-digit",
    });
  }

  // Session persistence
  function saveSession(auth, remember) {
    sessionStorage.removeItem(STORAGE_KEY);
    localStorage.removeItem(STORAGE_KEY);
    // Static owner passcodes must never persist to localStorage across browser restarts.
    const persist = auth?.mode === "account" && !!remember;
    (persist ? localStorage : sessionStorage).setItem(STORAGE_KEY, JSON.stringify({ ...auth, remember: persist }));
  }

  function loadSession() {
    for (const store of [sessionStorage, localStorage]) {
      const raw = store.getItem(STORAGE_KEY);
      if (!raw) continue;
      try {
        const parsed = JSON.parse(raw);
        if (parsed?.mode === "account" && (parsed.access_token || parsed.refresh_token)) return parsed;
        if (parsed?.mode === "passcode" && parsed.passcode) {
          if (store === localStorage) {
            store.removeItem(STORAGE_KEY);
            continue;
          }
          return parsed;
        }
        store.removeItem(STORAGE_KEY);
      } catch {
        store.removeItem(STORAGE_KEY);
      }
    }
    return null;
  }

  const PAYLOAD_KEY = "health_log_web_payload_v1";

  function rememberPayload(data) {
    if (state.demo || !data) return;
    try { sessionStorage.setItem(PAYLOAD_KEY, JSON.stringify(data)); } catch { /* full storage */ }
  }

  function rememberedPayload() {
    try {
      const raw = sessionStorage.getItem(PAYLOAD_KEY);
      return raw ? JSON.parse(raw) : null;
    } catch {
      return null;
    }
  }

  function clearSession() {
    sessionStorage.removeItem(STORAGE_KEY);
    sessionStorage.removeItem(PAYLOAD_KEY);
    localStorage.removeItem(STORAGE_KEY);
    state.demo = false;
    state.auth = null;
    state.dashboard = null;
    state.dashboardEtag = null;
    chartRegistry.clear();
    $("section-date").textContent = "";
    closeDayDrawer();
    closePhoto();
    for (const view of document.querySelectorAll(".view")) view.replaceChildren();
    for (const id of ["chart-tooltip", "drawer-body", "topbar-updated"]) $(id).replaceChildren();
    $("chart-tooltip").classList.add("hidden");
    $("password-input").value = "";
    $("passcode-input").value = "";
    Object.assign(state, { drawerDay: null, activeView: "overview", selectedMealDay: null, mealSearch: "", weightSearch: "", workoutSearch: "", workoutActivity: "all" });
  }

  // Auth & Fetch
  async function authPost(payload, bearer) {
    const headers = { "Content-Type": "application/json" };
    if (bearer) headers.Authorization = `Bearer ${bearer}`;
    const res = await fetch(AUTH_URL, { method: "POST", headers, body: JSON.stringify(payload) });
    const data = await res.json().catch(() => ({}));
    if (!res.ok || data.ok === false) {
      if (payload.action === "refresh" && [400, 401, 403].includes(res.status)) throw new Error("unauthorized");
      throw new Error(data.message || data.error || `Sign-in failed (${res.status})`);
    }
    return data;
  }

  async function refreshSession(session = state.auth) {
    if (!session || session.mode !== "account" || !session.refresh_token) return false;
    const data = await authPost({ action: "refresh", refresh_token: session.refresh_token });
    if (session !== state.auth) throw new Error("Session changed");
    state.auth = readAccountSession(data, session.remember, session);
    saveSession(state.auth, state.auth.remember);
    return true;
  }

  async function refreshAccountIfNeeded() {
    if (!state.auth || state.auth.mode !== "account") return;
    const nowSec = Math.floor(Date.now() / 1000);
    if (state.auth.access_token && state.auth.expires_at - nowSec > 90) return;
    if (!state.auth.refresh_token) return;
    await refreshSession(state.auth);
  }

  async function fetchDashboardPayload(authOverride = null) {
    if (!authOverride) await refreshAccountIfNeeded();
    const requestWith = async (auth) => {
      const headers = {};
      if (auth.mode === "account") headers.Authorization = `Bearer ${auth.access_token}`;
      else headers["x-log-passcode"] = auth.passcode;
      if (!authOverride && state.dashboard && state.dashboardEtag) {
        headers["If-None-Match"] = state.dashboardEtag;
      }
      return await fetch(DASHBOARD_URL, { method: "GET", headers });
    };

    let auth = authOverride || state.auth;
    let res = await requestWith(auth);
    if (res.status === 401 && !authOverride && auth?.mode === "account" && auth.refresh_token) {
      await refreshSession(auth);
      auth = state.auth;
      res = await requestWith(auth);
    }
    if (res.status === 401) throw new Error("unauthorized");
    if (res.status === 304 && !authOverride && state.dashboard) {
      return { data: state.dashboard, etag: res.headers.get("ETag") || state.dashboardEtag };
    }
    if (!res.ok) throw new Error(`Dashboard request failed (${res.status})`);
    return { data: await res.json(), etag: res.headers.get("ETag") || null };
  }

  async function fetchDashboard(authOverride = null) {
    const { data, etag } = await fetchDashboardPayload(authOverride);
    if (!authOverride) state.dashboardEtag = etag;
    return data;
  }

  // Analytics Helpers
  function getGoals(d) {
    const goals = Array.isArray(d.goals) ? d.goals : [];
    const active = (...kinds) => goals.find((g) => kinds.includes(g.kind) && (g.status ?? "active") === "active" && num(g.target) > 0);
    return {
      calories: num(active("calories", "calorie", "kcal")?.target),
      protein: num(active("protein", "protein_g")?.target),
      weight: num(active("weight")?.target) ?? num(d.profile?.goal_weight_lb),
      startWeight: num(d.profile?.start_weight_lb) ?? num(d.weights?.[0]?.weight_lb),
      heightIn: num(d.profile?.height_in),
      tz: safeTimeZone(d.profile?.time_zone),
    };
  }

  // Match the native app, including legacy doses recorded without a compound.
  function isGlp1Dose(dose) {
    return ["", "tirzepatide", "retatrutide", "semaglutide"].includes(String(dose.compound ?? "").trim().toLowerCase());
  }

  function doseAmountLabel(dose) {
    const amount = num(dose.dose_mg);
    const mg = amount === null ? "" : `${fmt(amount, 2)} mg`;
    if (dose.skipped) return mg ? `Skipped · ${mg} planned` : "Skipped";
    return mg || "—";
  }

  function estimateGlp1Mg(doses, protocol, atMs = Date.now()) {
    const halfLifeByCompound = new Map();
    for (const p of protocol || []) {
      const hl = num(p.half_life_hours);
      if (p.compound && hl && hl > 0) halfLifeByCompound.set(String(p.compound).toLowerCase(), hl);
    }
    let total = null;
    for (const dose of doses || []) {
      if (!isGlp1Dose(dose) || dose.skipped || !dose.taken_at) continue;
      const mg = num(dose.dose_mg);
      const t = new Date(dose.taken_at).getTime();
      if (!(mg > 0) || Number.isNaN(t) || t > atMs) continue;
      const hours = (atMs - t) / 3600000;
      const key = String(dose.compound || "").toLowerCase();
      const halfLife = halfLifeByCompound.get(key) || ({ retatrutide: 144, semaglutide: 168 }[key] ?? 120);
      total = (total ?? 0) + mg * Math.pow(0.5, hours / halfLife);
    }
    return total;
  }

  function latestMetric(healthMetrics, key) {
    const pts = healthMetrics?.[key];
    if (!Array.isArray(pts)) return null;
    const last = pts.findLast((point) => point?.[0] && num(point[1]) !== null);
    return last ? { day: last[0], value: num(last[1]) } : null;
  }

  function metricOnDay(healthMetrics, key, dayStr) {
    const pts = healthMetrics?.[key];
    if (!Array.isArray(pts)) return null;
    const found = pts.find((p) => String(p[0]).slice(0, 10) === dayStr);
    return found ? num(found[1]) : null;
  }

  function pearsonR(xs, ys) {
    const pairs = [];
    for (let i = 0; i < Math.min(xs.length, ys.length); i++) {
      if (xs[i] !== null && ys[i] !== null && Number.isFinite(xs[i]) && Number.isFinite(ys[i])) {
        pairs.push([xs[i], ys[i]]);
      }
    }
    const n = pairs.length;
    if (n < 4) return { r: null, n };
    const mx = pairs.reduce((s, p) => s + p[0], 0) / n;
    const my = pairs.reduce((s, p) => s + p[1], 0) / n;
    let numSum = 0, dx = 0, dy = 0;
    for (const [x, y] of pairs) {
      numSum += (x - mx) * (y - my);
      dx += (x - mx) ** 2;
      dy += (y - my) ** 2;
    }
    if (dx === 0 || dy === 0) return { r: null, n };
    return { r: numSum / Math.sqrt(dx * dy), n };
  }

  function computeAdaptiveMetrics(d) {
    const g = getGoals(d);
    const todayKey = localDayKey(nowDate(), g.tz);
    const totals = d.daily_totals || [];
    const weights = d.weights || [];

    // Mon-Sun Weekly Bank (completed past days only: k < todayKey)
    const nowDt = new Date(`${todayKey}T12:00:00Z`);
    const dow = (nowDt.getUTCDay() + 6) % 7; // Mon=0 .. Sun=6
    const weekStart = shiftDay(todayKey, -dow);
    const completedDays = [];
    let bankedKcal = 0;
    let proteinHits = 0;
    const totalsMap = new Map(totals.map((t) => [String(t.date).slice(0, 10), t]));
    for (let i = 0; i < dow; i++) {
      const k = shiftDay(weekStart, i);
      const row = totalsMap.get(k);
      if (row && (num(row.calories) || 0) > 0) {
        completedDays.push(k);
        bankedKcal += g.calories - (num(row.calories) || 0);
        if (g.protein && num(row.protein_g) >= g.protein) proteinHits++;
      }
    }
    const remainingDays = 7 - dow;
    const rebalancedDaily = g.calories ? Math.max(1500, Math.round(g.calories + bankedKcal / remainingDays)) : null;

    return {
      weekStart,
      completedCount: completedDays.length,
      remainingDays,
      bankedKcal: g.calories ? Math.round(bankedKcal) : null,
      rebalancedDaily,
      proteinHits,
      ...estimateMaintenance(totalsMap, weights, { today: todayKey, tz: g.tz, calorieTarget: g.calories }),
    };
  }

  function computeDoseCycleStats(d, firstDay, lastDay) {
    const g = getGoals(d);
    const doses = (d.doses || [])
      .filter((x) => isGlp1Dose(x) && !x.skipped && num(x.dose_mg) > 0 && x.taken_at)
      .map((x) => localDayKey(new Date(x.taken_at), g.tz))
      .filter(Boolean).sort().reverse();
    if (!doses.length) return [];

    const buckets = Array.from({ length: 7 }, (_, i) => ({
      dayIdx: i,
      label: i === 6 ? "Days 6–14" : `Day ${i}`,
      cals: [],
      pros: [],
      noise: [],
    }));

    const dayToBucket = (dayStr) => {
      if (dayStr < firstDay || dayStr > lastDay) return null;
      const lastDose = doses.find((day) => day <= dayStr);
      if (!lastDose) return null;
      const diff = (Date.parse(dayStr) - Date.parse(lastDose)) / 86400000;
      if (diff < 0 || diff > 14) return null;
      return buckets[Math.min(6, diff)];
    };

    for (const row of d.daily_totals || []) {
      const b = dayToBucket(String(row.date).slice(0, 10));
      if (b && (num(row.calories) || 0) >= 400) {
        b.cals.push(num(row.calories));
        if (num(row.protein_g) !== null) b.pros.push(num(row.protein_g));
      }
    }
    for (const c of d.checkins || []) {
      const b = dayToBucket(String(c.day).slice(0, 10));
      if (b && num(c.food_noise) !== null) b.noise.push(num(c.food_noise));
    }

    const avg = (arr) => (arr.length ? arr.reduce((a, b) => a + b, 0) / arr.length : null);
    return buckets.map((b) => ({
      label: b.label,
      n: b.cals.length,
      checkins: b.noise.length,
      avgCal: avg(b.cals),
      avgPro: avg(b.pros),
      avgNoise: avg(b.noise),
    }));
  }

  // Hero Circular Ring SVG
  function buildRingSVG(pct, color) {
    const r = 27;
    const c = 2 * Math.PI * r;
    const clamped = Math.max(0, Math.min(1, pct || 0));
    const offset = c * (1 - clamped);
    return `
      <svg class="ring-svg" viewBox="0 0 68 68" aria-hidden="true">
        <circle cx="34" cy="34" r="${r}" fill="none" stroke="var(--line)" stroke-width="6.5"/>
        <circle cx="34" cy="34" r="${r}" fill="none" stroke="${color}" stroke-width="6.5"
          stroke-linecap="round" stroke-dasharray="${c.toFixed(1)}" stroke-dashoffset="${offset.toFixed(1)}"
          transform="rotate(-90 34 34)"/>
      </svg>
    `;
  }

  // Interactive SVG Charts (Line, Dual-Axis, Bar)
  const compactCharts = window.matchMedia("(max-width: 660px)");

  function buildLineChart({ series, labels, height = 230, refLines = [], markers = [], yUnit = "", yFloor = null, dualAxis = false, comparison = false }) {
    const width = compactCharts.matches ? 350 : 680;
    const pad = { top: 18, right: dualAxis ? 48 : 16, bottom: 28, left: 48 };
    const innerW = width - pad.left - pad.right;
    const innerH = height - pad.top - pad.bottom;

    if (!labels.length) return `<div class="empty-state">Not enough data points for this range yet.</div>`;

    const calcRange = (arr) => {
      const vals = arr.filter((v) => v !== null && Number.isFinite(v));
      if (!vals.length) return [0, 1];
      let lo = Math.min(...vals);
      let hi = Math.max(...vals);
      if (lo === hi) { lo -= 1; hi += 1; }
      else { const m = (hi - lo) * 0.1; lo -= m; hi += m; }
      if (yFloor != null && lo < yFloor) lo = yFloor;
      if (!(hi > lo)) hi = lo + 1;
      return [lo, hi];
    };

    const leftSeries = dualAxis ? series.filter((s) => s.axis !== "right") : series;
    const rightSeries = dualAxis ? series.filter((s) => s.axis === "right") : [];

    const seriesVals = leftSeries.flatMap((s) => s.values).filter((v) => Number.isFinite(v));
    const dataLo = seriesVals.length ? Math.min(...seriesVals) : 0;
    const dataHi = seriesVals.length ? Math.max(...seriesVals) : 1;
    const nearPad = Math.max(2, (dataHi - dataLo) * 0.2);
    const leftVals = seriesVals.concat(refLines.filter((r) => Number.isFinite(r.value) && r.value >= dataLo - nearPad && r.value <= dataHi + nearPad).map((r) => r.value));
    const rightVals = rightSeries.flatMap((s) => s.values);
    if (!series.some((s) => s.values.some(Number.isFinite))) {
      return `<div class="empty-state">Not enough data points for this range yet.</div>`;
    }

    const [minL, maxL] = calcRange(leftVals);
    const [minR, maxR] = dualAxis && rightVals.some((v) => v !== null && Number.isFinite(v)) ? calcRange(rightVals) : [0, 1];

    const positions = chartDayPositions(labels);
    const xAt = (i) => pad.left + positions[i] * innerW;
    const yAtL = (v) => pad.top + ((maxL - v) / (maxL - minL)) * innerH;
    const yAtR = (v) => pad.top + ((maxR - v) / (maxR - minR)) * innerH;

    const showLeftTicks = !comparison || leftVals.some(Number.isFinite);
    const showRightTicks = dualAxis && rightSeries.length && (!comparison || rightVals.some(Number.isFinite));
    const leftTickColor = comparison ? leftSeries[0].color : "var(--muted)";
    let gridSvg = "";
    for (let g = 0; g <= 4; g++) {
      const y = pad.top + (g / 4) * innerH;
      const valL = maxL - (g / 4) * (maxL - minL);
      gridSvg += `<line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="var(--chart-grid)"/>`;
      if (showLeftTicks) {
        gridSvg += `<text x="${pad.left - 8}" y="${(y + 4).toFixed(1)}" text-anchor="end" fill="${leftTickColor}" font-size="11">${fmt(valL, Math.abs(maxL - minL) < 10 ? 1 : 0)}${esc(yUnit)}</text>`;
      }
      if (showRightTicks) {
        const valR = maxR - (g / 4) * (maxR - minR);
        gridSvg += `<text x="${width - pad.right + 8}" y="${(y + 4).toFixed(1)}" text-anchor="start" fill="${rightSeries[0].color}" font-size="11" opacity="0.85">${fmt(valR, Math.abs(maxR - minR) < 10 ? 1 : 0)}${esc(comparison ? "" : rightSeries[0].unit || "")}</text>`;
      }
    }

    let refSvg = "";
    for (const r of refLines) {
      if (r.value === null || !Number.isFinite(r.value)) continue;
      const y = yAtL(r.value);
      if (y < pad.top || y > pad.top + innerH) continue;
      refSvg += `<line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="${r.color || "var(--chart-periwinkle)"}" stroke-width="1.2" stroke-dasharray="5 5" opacity="0.85"/>`;
      if (r.label) {
        refSvg += `<text x="${width - pad.right - 4}" y="${(y - 5).toFixed(1)}" text-anchor="end" fill="${r.color || "var(--chart-periwinkle)"}" font-size="11">${esc(r.label)}</text>`;
      }
    }
    for (const marker of markers) {
      const index = labels.indexOf(marker.day);
      if (index < 0) continue;
      const x = xAt(index);
      refSvg += `<line x1="${x.toFixed(1)}" y1="${pad.top}" x2="${x.toFixed(1)}" y2="${(pad.top + innerH).toFixed(1)}" stroke="${marker.color || "var(--chart-sand)"}" stroke-width="1.2" stroke-dasharray="2 3"/>`;
      if (marker.label) {
        refSvg += `<text x="${(x + 4).toFixed(1)}" y="${(pad.top + 12).toFixed(1)}" fill="${marker.color || "var(--chart-sand)"}" font-size="11">${esc(marker.label)}</text>`;
      }
    }

    const chartId = `chart-${++chartSeq}`;
    let defsSvg = "";
    let seriesSvg = "";

    series.forEach((s, sIdx) => {
      const yFn = s.axis === "right" ? yAtR : yAtL;
      const segments = [];
      let segment = [];
      s.values.forEach((v, i) => {
        if (!Number.isFinite(v)) {
          segment = [];
          return;
        }
        if (!segment.length) segments.push(segment);
        segment.push([xAt(i), yFn(v)]);
      });
      const gradId = `${chartId}-g-${sIdx}`;
      if (s.fill) defsSvg += `<linearGradient id="${gradId}" x1="0" y1="0" x2="0" y2="1"><stop stop-color="${s.color}" stop-opacity="0.24"/><stop offset="100%" stop-color="${s.color}" stop-opacity="0.01"/></linearGradient>`;
      for (const pts of segments) {
        if (s.type === "dots" || pts.length === 1) {
          seriesSvg += pts.map(([x, y]) => `<circle cx="${x}" cy="${y}" r="2.7" fill="${s.color}"/>`).join("");
          continue;
        }
        const path = pts.map(([x, y], i) => `${i ? "L" : "M"}${x.toFixed(1)},${y.toFixed(1)}`).join(" ");
        if (s.fill) {
          const bottom = pad.top + innerH;
          seriesSvg += `<path d="${path} L${pts[pts.length - 1][0]},${bottom} L${pts[0][0]},${bottom} Z" fill="url(#${gradId})"/>`;
        }
        const dashed = s.dashed || (comparison && s.axis === "right");
        seriesSvg += `<path d="${path}" fill="none" stroke="${s.color}" stroke-width="${s.width || 2.3}" ${dashed ? 'stroke-dasharray="5 4"' : ""} stroke-linecap="round" stroke-linejoin="round"/>`;
      }
    });

    const middle = positions.reduce((nearest, position, i) =>
      Math.abs(position - 0.5) < Math.abs(positions[nearest] - 0.5) ? i : nearest, 0);
    const showMiddle = Math.min(positions[middle], 1 - positions[middle]) * innerW >= 56;
    const tickIdx = Array.from(new Set(showMiddle ? [0, middle, labels.length - 1] : [0, labels.length - 1]));
    const xLabelsSvg = tickIdx
      .map((i) => `<text x="${xAt(i).toFixed(1)}" y="${height - 6}" text-anchor="${i === 0 ? "start" : i === labels.length - 1 ? "end" : "middle"}" fill="var(--muted)" font-size="11">${esc(formatShortDate(labels[i]))}</text>`)
      .join("");

    chartRegistry.set(chartId, {
      kind: "line",
      width,
      height,
      pad,
      labels,
      series: series.map((s) => ({
        name: s.name,
        color: s.color,
        unit: s.unit !== undefined ? s.unit : yUnit,
        values: s.values,
        yFn: s.axis === "right" ? yAtR : yAtL,
      })),
      xAt,
    });

    const legend = series
      .map((s) => `<span class="legend-item"><span class="legend-swatch" style="background:${s.color}"></span>${esc(s.name)}</span>`)
      .join("");

    return `
      <div class="chart-wrap">
        <svg class="chart-svg" data-chart-id="${chartId}" viewBox="0 0 ${width} ${height}" tabindex="0" role="group" aria-label="${esc(series.map((s) => s.name).join(" and "))} chart. Use arrow keys to select a day and Enter to inspect it.">
          <defs>${defsSvg}</defs>
          ${gridSvg}
          ${refSvg}
          ${seriesSvg}
          <line class="chart-crosshair" x1="0" y1="${pad.top}" x2="0" y2="${pad.top + innerH}" stroke="var(--control-border)" stroke-dasharray="3 3" visibility="hidden"/>
          <g class="chart-dots"></g>
          ${xLabelsSvg}
          <rect class="chart-hit" x="${pad.left}" y="${pad.top}" width="${innerW}" height="${innerH}" fill="transparent"/>
        </svg>
        ${comparison ? "" : `<div class="chart-legend">
          <div class="legend-left">${legend}</div>
          <span class="chart-hint">Select a point to inspect its day</span>
        </div>`}
      </div>
    `;
  }

  function buildBarChart({ items, target = null, color = "var(--chart-blue)", overColor = "var(--chart-amber)", height = 215, unit = "", seriesName = "Value" }) {
    const width = compactCharts.matches ? 350 : 680;
    const pad = { top: 18, right: 16, bottom: 28, left: 48 };
    const innerW = width - pad.left - pad.right;
    const innerH = height - pad.top - pad.bottom;

    if (!items.length) return `<div class="empty-state">No logged entries in this range.</div>`;

    const maxVal = Math.max(...items.map((x) => x.value || 0), target || 0, 1) * 1.12;
    const step = innerW / items.length;
    const barW = Math.min(26, step * 0.68);
    const yAt = (v) => pad.top + ((maxVal - v) / maxVal) * innerH;
    const xAt = (i) => pad.left + i * step + step / 2;

    let gridSvg = "";
    for (let g = 0; g <= 3; g++) {
      const y = pad.top + (g / 3) * innerH;
      const val = maxVal * (1 - g / 3);
      gridSvg += `<line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="var(--chart-grid)"/>`;
      gridSvg += `<text x="${pad.left - 8}" y="${(y + 4).toFixed(1)}" text-anchor="end" fill="var(--muted)" font-size="11">${fmt(val)}</text>`;
    }

    const barsSvg = items
      .map((item, i) => {
        const x = pad.left + i * step + (step - barW) / 2;
        const y = yAt(item.value);
        const h = Math.max(1, pad.top + innerH - y);
        const fill = target && item.value > target ? overColor : color;
        return `<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${barW.toFixed(1)}" height="${h.toFixed(1)}" rx="3.5" fill="${fill}" opacity="0.9"/>`;
      })
      .join("");

    let refSvg = "";
    if (target) {
      const y = yAt(target);
      refSvg = `
        <line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="var(--chart-periwinkle)" stroke-width="1.3" stroke-dasharray="5 5"/>
        <text x="${width - pad.right - 4}" y="${(y - 5).toFixed(1)}" text-anchor="end" fill="var(--chart-periwinkle)" font-size="11">Target ${fmt(target)}${esc(unit)}</text>
      `;
    }

    const tickIdx = Array.from(new Set([0, Math.floor(items.length / 2), items.length - 1]));
    const xLabels = tickIdx
      .map((i) => `<text x="${xAt(i).toFixed(1)}" y="${height - 6}" text-anchor="${i === 0 ? "start" : i === items.length - 1 ? "end" : "middle"}" fill="var(--muted)" font-size="11">${esc(formatShortDate(items[i].label))}</text>`)
      .join("");

    const chartId = `chart-${++chartSeq}`;
    chartRegistry.set(chartId, {
      kind: "bar",
      width,
      height,
      pad,
      labels: items.map((x) => x.label),
      series: [{ name: seriesName, color, unit, values: items.map((x) => x.value), yFn: yAt }],
      xAt,
      target,
    });

    return `
      <div class="chart-wrap">
        <svg class="chart-svg" data-chart-id="${chartId}" viewBox="0 0 ${width} ${height}" tabindex="0" role="group" aria-label="${esc(seriesName)} chart. Use arrow keys to select a day and Enter to inspect it.">
          ${gridSvg}
          ${barsSvg}
          ${refSvg}
          <line class="chart-crosshair" x1="0" y1="${pad.top}" x2="0" y2="${pad.top + innerH}" stroke="var(--control-border)" stroke-dasharray="3 3" visibility="hidden"/>
          <g class="chart-dots"></g>
          ${xLabels}
          <rect class="chart-hit" x="${pad.left}" y="${pad.top}" width="${innerW}" height="${innerH}" fill="transparent"/>
        </svg>
        <div class="chart-legend">
          <div class="legend-left"><span class="legend-item"><span class="legend-swatch" style="background:${color}"></span>${esc(seriesName)}</span></div>
          <span class="chart-hint">Select a bar to inspect its day</span>
        </div>
      </div>
    `;
  }

  function attachChartInteractions() {
    const tooltip = $("chart-tooltip");
    const charts = [...document.querySelectorAll("svg[data-chart-id]")];
    const visibleIds = new Set(charts.map((svg) => svg.dataset.chartId));
    for (const id of chartRegistry.keys()) if (!visibleIds.has(id)) chartRegistry.delete(id);
    charts.forEach((svg) => {
      if (svg.dataset.bound) return;
      const cfg = chartRegistry.get(svg.dataset.chartId);
      if (!cfg) return;
      const hit = svg.querySelector(".chart-hit");
      const crosshair = svg.querySelector(".chart-crosshair");
      const dotsGroup = svg.querySelector(".chart-dots");
      if (!hit || !crosshair || !dotsGroup) return;

      svg.dataset.bound = "true";
      const idxFromEvent = (e) => {
        const rect = svg.getBoundingClientRect();
        const svgX = ((e.clientX - rect.left) / rect.width) * cfg.width;
        const innerW = cfg.width - cfg.pad.left - cfg.pad.right;
        const frac = Math.max(0, Math.min(1, (svgX - cfg.pad.left) / innerW));
        if (cfg.kind === "bar") return Math.min(cfg.labels.length - 1, Math.floor(frac * cfg.labels.length));
        return cfg.labels.reduce((nearest, _, i) =>
          Math.abs(cfg.xAt(i) - svgX) <= Math.abs(cfg.xAt(nearest) - svgX) ? i : nearest, 0);
      };

      let selected = cfg.labels.length - 1;
      const updateHover = (e, idx = idxFromEvent(e)) => {
        selected = idx;
        const day = cfg.labels[idx];
        const x = cfg.xAt(idx);
        crosshair.setAttribute("x1", x.toFixed(1));
        crosshair.setAttribute("x2", x.toFixed(1));
        crosshair.setAttribute("visibility", "visible");

        let dotsHtml = "";
        const rowsHtml = cfg.series
          .map((s) => {
            const v = s.values[idx];
            if (v !== null && Number.isFinite(v)) {
              const y = s.yFn(v);
              dotsHtml += `<circle cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="4.5" fill="${s.color}" stroke="var(--card)" stroke-width="2"/>`;
            }
            return `
              <div class="tt-row">
                <span class="tt-name"><span class="legend-swatch" style="background:${s.color}"></span>${esc(s.name)}</span>
                <span class="tt-val">${v !== null && Number.isFinite(v) ? `${fmt(v, Math.abs(v) < 20 ? 2 : 1)}${esc(s.unit || "")}` : "—"}</span>
              </div>
            `;
          })
          .join("");
        dotsGroup.innerHTML = dotsHtml;

        tooltip.innerHTML = `
          <div class="tt-date">${esc(formatFullDate(day))}</div>
          ${rowsHtml}
          <div class="tt-foot">Click to open Day Inspector</div>
        `;
        tooltip.classList.remove("hidden");

        const tw = tooltip.offsetWidth || 200;
        const th = tooltip.offsetHeight || 100;
        const left = e.clientX + 16 + tw > window.innerWidth ? e.clientX - tw - 16 : e.clientX + 16;
        const top = Math.max(12, Math.min(window.innerHeight - th - 12, e.clientY - 24));
        tooltip.style.left = `${left}px`;
        tooltip.style.top = `${top}px`;
      };

      svg.addEventListener("keydown", (e) => {
        if (e.key === "Enter") {
          e.preventDefault();
          tooltip.classList.add("hidden");
          openDayDrawer(cfg.labels[selected]);
        } else if (["ArrowLeft", "ArrowRight", "Home", "End"].includes(e.key)) {
          e.preventDefault();
          const last = cfg.labels.length - 1;
          const next = e.key === "Home" ? 0 : e.key === "End" ? last : selected + (e.key === "ArrowRight" ? 1 : -1);
          selected = Math.max(0, Math.min(last, next));
          const rect = svg.getBoundingClientRect();
          updateHover({ clientX: rect.left + rect.width * cfg.xAt(selected) / cfg.width, clientY: rect.top + rect.height / 2 }, selected);
          svg.setAttribute("aria-label", tooltip.innerText.trim());
        }
      });
      svg.addEventListener("blur", () => tooltip.classList.add("hidden"));
      hit.addEventListener("pointermove", updateHover);
      hit.addEventListener("pointerleave", () => {
        crosshair.setAttribute("visibility", "hidden");
        dotsGroup.innerHTML = "";
        tooltip.classList.add("hidden");
      });
      hit.addEventListener("click", (e) => {
        const idx = idxFromEvent(e);
        const day = cfg.labels[idx];
        if (day && /^\d{4}-\d{2}-\d{2}/.test(day)) {
          tooltip.classList.add("hidden");
          openDayDrawer(day.slice(0, 10));
        }
      });
    });
  }

  const exportColumns = new Map([
    ["weights", ["measured_at", "weight_lb", "notes"]],
    ["meals", ["eaten_at", "meal_type", "item", "quantity", "calories", "protein_g", "carbs_g", "fat_g", "fiber_g", "source"]],
    ["daily_health", ["day", "steps", "distance_mi", "active_kcal", "exercise_min", "resting_hr", "hrv_ms", "vo2max", "sleep_hours", "source"]],
    ["workouts", ["started_at", "activity", "duration_min", "distance_mi", "active_kcal", "avg_hr", "max_hr", "source"]],
  ]);

  function downloadCSV(kind, dashboard) {
    const columns = exportColumns.get(kind);
    if (!columns) return;
    const rows = dashboard[kind] || [];
    const cell = (v) => {
      let value = String(v ?? "");
      if (typeof v === "string" && /^[\s]*[=+@-]/.test(value)) value = "'" + value;
      return `"${value.replace(/"/g, '""')}"`;
    };
    const csv = [
      columns.map(cell).join(","),
      ...rows.map((row) => columns.map((key) => cell(row[key])).join(",")),
    ].join("\n");
    const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `health-log-${kind.replace("_", "-")}.csv`;
    a.click();
    URL.revokeObjectURL(url);
  }

  // Day Inspector Slide-Over Drawer
  let drawerOpener;
  function openDayDrawer(dayStr) {
    if (!state.dashboard) return;
    if (!/^\d{4}-\d{2}-\d{2}$/.test(dayStr) || !Number.isFinite(Date.parse(dayStr))) return;
    const opening = !state.drawerDay;
    if (opening) drawerOpener = document.activeElement;
    state.drawerDay = dayStr;
    $("drawer-date-input").value = dayStr;
    $("drawer-backdrop").classList.remove("hidden");
    $("day-drawer").classList.remove("hidden");
    $("app-shell").inert = true;
    renderDayDrawer(dayStr);
    if (opening) $("drawer-close").focus();
  }

  function closeDayDrawer() {
    $("drawer-backdrop").classList.add("hidden");
    $("day-drawer").classList.add("hidden");
    $("app-shell").inert = false;
    state.drawerDay = null;
    drawerOpener?.focus();
    drawerOpener = null;
  }

  function renderDayDrawer(dayStr) {
    const d = state.dashboard;
    const g = getGoals(d);
    const dayWeights = (d.weights || []).filter((w) => localDayKey(new Date(w.measured_at), g.tz) === dayStr);
    const dayMeals = (d.meals || []).filter((m) => localDayKey(new Date(m.eaten_at), g.tz) === dayStr);
    const dayTotals = (d.daily_totals || []).find((r) => String(r.date).slice(0, 10) === dayStr);
    const dayHealth = (d.daily_health || []).find((r) => String(r.day).slice(0, 10) === dayStr);
    const dayWorkouts = (d.workouts || []).filter((w) => localDayKey(new Date(w.started_at), g.tz) === dayStr);
    const dayCheckin = (d.checkins || []).find((c) => String(c.day).slice(0, 10) === dayStr);
    const dayDoses = (d.doses || []).filter((x) => localDayKey(x.taken_at, g.tz) === dayStr);
    const dayThoughts = (d.food_thoughts || []).filter((t) => localDayKey(new Date(t.thought_at), g.tz) === dayStr);
    const dayEffects = (d.side_effects || []).filter((s) => String(s.recorded_on).slice(0, 10) === dayStr);

    const estMg = estimateGlp1Mg(d.doses, d.protocol, snapshotTime(dayStr, g.tz));
    const hm = d.health_metrics || {};
    const deep = metricOnDay(hm, "sleep_deep_min", dayStr);
    const rem = metricOnDay(hm, "sleep_rem_min", dayStr);
    const core = metricOnDay(hm, "sleep_core_min", dayStr);
    const whoopHr = metricOnDay(hm, "whoop_hr_bpm", dayStr);
    const whoopHrv = metricOnDay(hm, "whoop_hrv_rmssd_ms", dayStr);
    const whoopStress = metricOnDay(hm, "whoop_stress", dayStr);

    $("drawer-body").innerHTML = `
      <div class="kpi-sub" style="margin-top:-6px">${esc(formatFullDate(dayStr))}</div>

      <div class="metric-chip-grid">
        <div class="metric-chip"><div class="metric-chip-label">Weight</div><div class="metric-chip-val">${dayWeights.length ? `${fmt(dayWeights[dayWeights.length - 1].weight_lb, 1)} lb` : "—"}</div></div>
        <div class="metric-chip"><div class="metric-chip-label">Calories</div><div class="metric-chip-val">${fmt(dayTotals?.calories)} <span class="muted" style="font-size:0.75rem">/ ${fmt(g.calories)}</span></div></div>
        <div class="metric-chip"><div class="metric-chip-label">Protein</div><div class="metric-chip-val">${dayTotals ? `${fmt(dayTotals.protein_g)}g` : "—"} <span class="muted" style="font-size:0.75rem">/ ${fmt(g.protein)}g</span></div></div>
        <div class="metric-chip"><div class="metric-chip-label">Est. GLP-1</div><div class="metric-chip-val">${fmt(estMg, 2)} mg</div></div>
      </div>

      <div class="drawer-section">
        <h3>Sleep, Recovery &amp; Activity</h3>
        ${dayHealth || [whoopHr, whoopHrv, whoopStress, deep, rem, core].some(Number.isFinite) ? `
          <div class="metric-chip-grid">
            <div class="metric-chip"><div class="metric-chip-label">Sleep</div><div class="metric-chip-val">${fmt(dayHealth?.sleep_hours, 1)} h</div><div class="metric-chip-sub">${deep !== null ? `D ${fmt(deep)}m · R ${fmt(rem)}m · C ${fmt(core)}m` : ""}</div></div>
            <div class="metric-chip"><div class="metric-chip-label">HRV / RHR</div><div class="metric-chip-val">${fmt(dayHealth?.hrv_ms, 0)} ms</div><div class="metric-chip-sub">RHR ${fmt(dayHealth?.resting_hr, 0)} bpm</div></div>
            <div class="metric-chip"><div class="metric-chip-label">Steps / Burn</div><div class="metric-chip-val">${fmt(dayHealth?.steps)}</div><div class="metric-chip-sub">${fmt(dayHealth?.active_kcal)} active kcal</div></div>
            ${([whoopHr, whoopHrv, whoopStress].some(Number.isFinite)) ? `<div class="metric-chip"><div class="metric-chip-label">WHOOP</div><div class="metric-chip-val">${fmt(whoopHrv, 1)} ms</div><div class="metric-chip-sub">HR ${fmt(whoopHr)} · Stress ${fmt(whoopStress, 2)}</div></div>` : ""}
          </div>
        ` : `<div class="muted">No health metrics synced for this date.</div>`}
      </div>

      <div class="drawer-section">
        <h3>Meals (${dayMeals.length})</h3>
        ${dayMeals.map((m) => `
          <div class="list-item">
            <div>
              <div><strong>${esc(m.item)}</strong></div>
              <div class="kpi-sub">${esc(m.meal_type || "meal")} · ${esc(formatDateTime(m.eaten_at, g.tz))}</div>
            </div>
            <div style="text-align:right">
              <div><strong>${fmt(m.calories)} kcal</strong></div>
              <div class="kpi-sub">P ${fmt(m.protein_g)}g · C ${fmt(m.carbs_g)}g · F ${fmt(m.fat_g)}g</div>
            </div>
          </div>
        `).join("") || `<div class="muted">No meals logged.</div>`}
      </div>

      ${dayWorkouts.length ? `
        <div class="drawer-section">
          <h3>Workouts (${dayWorkouts.length})</h3>
          ${dayWorkouts.map((w) => `
            <div class="list-item">
              <div><strong>${esc(w.activity)}</strong><div class="kpi-sub">${fmt(w.duration_min)} min · ${esc(w.source || "")}</div></div>
              <div style="text-align:right"><strong>${fmt(w.active_kcal)} kcal</strong><div class="kpi-sub">Avg HR ${fmt(w.avg_hr)}</div></div>
            </div>
          `).join("")}
        </div>
      ` : ""}

      ${(dayDoses.length || dayCheckin || dayThoughts.length || dayEffects.length) ? `
        <div class="drawer-section">
          <h3>GLP-1, Check-in &amp; Notes</h3>
          ${dayDoses.map((x) => `<div class="list-item"><span>Dose: <strong>${esc(x.compound || "GLP-1")}</strong><br>${doseAmountLabel(x)}</span>${x.skipped ? "" : `<span class="pill blue">${esc(x.site || "Taken")}</span>`}</div>`).join("")}
          ${dayCheckin ? `<div class="list-item"><span>Check-in: Noise ${fmt(dayCheckin.food_noise)} · Energy ${fmt(dayCheckin.energy)} · Mood ${fmt(dayCheckin.mood)}</span></div>` : ""}
          ${dayCheckin?.notes ? `<div class="kpi-sub" style="margin:4px 0 8px">${esc(dayCheckin.notes)}</div>` : ""}
          ${dayThoughts.map((t) => `<div class="list-item"><span>Food thought: ${esc(t.note || "logged")}</span><span class="pill ${num(t.strength) >= 3 ? "rose" : "amber"}">${fmt(t.strength)}/3</span></div>`).join("")}
          ${dayEffects.map((s) => `<div class="list-item"><span>Side effect: ${esc(s.effect)}</span><span class="pill rose">${esc(s.severity || "")}</span></div>`).join("")}
        </div>
      ` : ""}
    `;
  }

  // Deep Dive Metric Series Builder
  const COMPARE_METRICS = {
    weight: { label: "Weight", unit: " lb", color: "var(--chart-blue)" },
    weight_ema: { label: "Smoothed weight", unit: " lb", color: "var(--chart-sand)" },
    glp1: { label: "Estimated GLP-1", unit: " mg", color: "var(--chart-violet)" },
    calories: { label: "Calories", unit: " kcal", color: "var(--chart-amber)" },
    protein: { label: "Protein", unit: " g", color: "var(--chart-periwinkle)" },
    sleep: { label: "Sleep duration", unit: " h", color: "var(--chart-plum)" },
    hrv: { label: "HRV", unit: " ms", color: "var(--chart-periwinkle)" },
    rhr: { label: "Resting heart rate", unit: " bpm", color: "var(--chart-rose)" },
    steps: { label: "Steps", unit: "", color: "var(--chart-sand)" },
    active_kcal: { label: "Active calories", unit: " kcal", color: "var(--chart-coral)" },
    whoop_hrv: { label: "WHOOP HRV (RMSSD)", unit: " ms", color: "var(--chart-cyan)" },
    whoop_stress: { label: "WHOOP stress", unit: "", color: "var(--chart-pink)" },
    food_noise: { label: "Food noise (1–10)", unit: "", color: "var(--chart-pink)" },
  };

  function buildDailySeriesMap(d, daysCount) {
    const g = getGoals(d);
    const todayKey = localDayKey(nowDate(), g.tz);
    const labels = [];
    for (let i = daysCount - 1; i >= 0; i--) labels.push(shiftDay(todayKey, -i));

    const { weightByDay, emaByDay } = buildWeightTrendSeries(d.weights, g.tz, 9999);
    const foodByDay = new Map((d.daily_totals || []).map((r) => [String(r.date).slice(0, 10), r]));
    const healthByDay = new Map((d.daily_health || []).map((r) => [String(r.day).slice(0, 10), r]));
    const checkinByDay = new Map((d.checkins || []).map((c) => [String(c.day).slice(0, 10), c]));

    const rawWeights = labels.map((day) => weightByDay.get(day) ?? null);
    const emaWeights = labels.map((day) => emaByDay.get(day) ?? null);

    const seriesFor = (key) => {
      switch (key) {
        case "whoop_hrv":
        case "whoop_stress": {
          const metric = key === "whoop_hrv" ? "whoop_hrv_rmssd_ms" : "whoop_stress";
          const byDay = new Map(d.health_metrics?.[metric] || []);
          return labels.map((day) => num(byDay.get(day)));
        }
        case "weight": return rawWeights;
        case "weight_ema": return emaWeights;
        case "glp1": return labels.map((day) => estimateGlp1Mg(d.doses, d.protocol, snapshotTime(day, g.tz)));
        case "calories": return labels.map((day) => num(foodByDay.get(day)?.calories));
        case "protein": return labels.map((day) => num(foodByDay.get(day)?.protein_g));
        case "sleep": return labels.map((day) => num(healthByDay.get(day)?.sleep_hours));
        case "hrv": return labels.map((day) => num(healthByDay.get(day)?.hrv_ms));
        case "rhr": return labels.map((day) => num(healthByDay.get(day)?.resting_hr));
        case "steps": return labels.map((day) => num(healthByDay.get(day)?.steps));
        case "active_kcal": return labels.map((day) => num(healthByDay.get(day)?.active_kcal));
        case "food_noise": return labels.map((day) => num(checkinByDay.get(day)?.food_noise));
        default: return labels.map(() => null);
      }
    };

    return { labels, seriesFor };
  }

  // Local HTML equivalent of ObsidianUI's Analytics Dashboard stat card.
  function statCard(view, label, value, unit, detail, indicator) {
    return `<button type="button" class="stat" data-jump-view="${view}">
      <span class="stat-label">${label}</span>
      <span class="stat-row">
        <span class="stat-value">${value}<small>${unit}</small></span>
        ${indicator}
      </span>
      <span class="stat-detail">${detail}</span>
    </button>`;
  }

  function datedMetricChip(label, point, digits, unit = "") {
    return `<div class="metric-chip">
      <div class="metric-chip-label">${esc(label)}</div>
      <div class="metric-chip-val">${point ? `${fmt(point.value, digits)}${esc(unit)}` : "—"}</div>
      <div class="metric-chip-sub">${point ? esc(formatShortDate(point.day)) : "No data"}</div>
    </div>`;
  }

  function recoveryForecast(prediction, today) {
    const { day, state: timing } = forecastWindow(prediction?.day, today);
    const current = timing === "today" || timing === "tomorrow";
    const probability = num(prediction?.sleep_crash_prob);
    const risk = probability !== null && probability >= 0 && probability <= 1 ? probability : null;
    const hrv = num(prediction?.predicted_hrv_ms);
    const baseline = num(prediction?.hrv_baseline_28d);
    const showForecast = current && (risk !== null || hrv !== null);
    const level = String(prediction?.sleep_crash_level || "").toLowerCase();
    const riskColor = level === "high" ? "rose" : level === "moderate" ? "amber" : "";
    const drivers = Array.isArray(prediction?.drivers) ? prediction.drivers : [];
    const patterns = Array.isArray(prediction?.patterns) ? prediction.patterns : [];
    const dateLabel = (current || timing === "expired") ? formatFullDate(day) : "";

    return `<section class="card" id="recovery-forecast" data-forecast-today="${esc(today)}">
      <div class="card-header">
        <h2 class="card-title">Sleep and recovery forecast</h2>
        ${dateLabel ? `<span class="pill">${esc(dateLabel)}</span>` : ""}
      </div>
      ${showForecast ? `
        ${risk !== null ? `<div class="kpi-sub">Chance of sleeping under 5.5 hours
          <span class="pill ${riskColor}">${Math.round(risk * 100)}%${["high", "moderate", "low"].includes(level) ? ` · ${level} risk` : ""}</span>
        </div>` : ""}
        ${hrv !== null ? `<div class="kpi-sub">Predicted HRV <strong>${fmt(hrv)} ms</strong>${baseline !== null ? ` (28-day baseline ${fmt(baseline)} ms)` : ""}</div>` : ""}
        ${drivers.length ? `
          <h3 class="card-title" style="margin:12px 0 6px">Factors in this forecast</h3>
          ${drivers.map((driver) => `<div class="list-item">
            <span>${esc(typeof driver === "string" ? driver : driver?.label || driver?.feature)}</span>
            ${driver?.direction ? `<span class="pill">${esc(driver.direction)}</span>` : ""}
          </div>`).join("")}
        ` : ""}
      ` : `<div class="kpi-sub">${timing === "expired" ? "This forecast has expired." : "No current forecast available."}</div>`}
      ${patterns.length ? `
        <h3 class="card-title" style="margin:12px 0 6px">Verified personal patterns</h3>
        ${patterns.map((pattern) => `<div class="list-item">
          <span>${esc(pattern.summary || pattern.label || `${pattern.x} → ${pattern.y}`)}</span>
          ${pattern.r !== undefined ? `<span class="pill blue">r = ${fmt(pattern.r, 2)}</span>` : ""}
        </div>`).join("")}
      ` : ""}
    </section>`;
  }

  // ObsidianUI Status Bars, keyed to journal days in the profile time zone.
  function mealLogStrip(totals, today) {
    const counts = new Map((totals || []).map((row) => [String(row.date).slice(0, 10), num(row.meal_count)]));
    const days = Array.from({ length: 14 }, (_, i) => shiftDay(today, i - 13));
    const logged = days.filter((day) => counts.get(day) > 0).length;
    return `<section class="card meal-log" aria-labelledby="meal-log-title">
      <div><h2 class="card-title" id="meal-log-title">Meal log</h2>
        <div class="kpi-sub">${logged} of 14 days logged</div>
        <div class="log-range">${esc(formatShortDate(days[0]))} – ${esc(formatShortDate(today))}</div>
      </div>
      <div class="status-bars">${days.map((day) => {
        const count = counts.get(day) || 0;
        const label = `${formatFullDate(day)} · ${count ? `${fmt(count)} meal${count === 1 ? "" : "s"} logged` : "No meals logged"}`;
        return `<button type="button" class="status-day" data-inspect-day="${esc(day)}"
          data-logged="${count > 0}" aria-label="${esc(label)}" title="${esc(label)}">
          <span aria-hidden="true">${Number(day.slice(-2))}</span></button>`;
      }).join("")}</div>
    </section>`;
  }

  function compoundName(compound) {
    const key = String(compound || "").trim().toLowerCase();
    if (key === "tirzepatide") return "Tirzepatide";
    if (key === "retatrutide") return "Retatrutide";
    if (key === "semaglutide") return "Semaglutide";
    return key ? key.charAt(0).toUpperCase() + key.slice(1) : "Tirzepatide";
  }

  function formatSpan(hours) {
    if (hours == null || !Number.isFinite(hours)) return "—";
    const totalMin = Math.round(Math.abs(hours) * 60);
    const days = Math.floor(totalMin / 1440);
    const hrs = Math.floor(totalMin / 60) % 24;
    const mins = totalMin % 60;
    if (days) return `${days}d ${hrs}h`;
    if (hrs) return `${hrs} h ${mins} m`;
    return `${mins} min`;
  }

  function meterBar(value, max, over) {
    const pct = max > 0 ? Math.max(0, Math.min(1, (Number(value) || 0) / max)) : 0;
    return `<div class="meter${over ? " over" : ""}" role="meter" aria-valuemin="0" aria-valuemax="${esc(max)}" aria-valuenow="${Math.round(Number(value) || 0)}"><span style="width:${(pct * 100).toFixed(1)}%"></span></div>`;
  }

  function leftLine(left, unit) {
    if (left == null) return "";
    return left >= 0 ? `${fmt(Math.abs(left))} ${unit} left` : `${fmt(Math.abs(left))} ${unit} over`;
  }

  function fastCopy(fast) {
    if (fast.hours == null) return { value: "—", note: "Log a meal to start the fast timer.", over: false, meter: 0 };
    const note = fast.over
      ? `${formatSpan(fast.hours - fast.capHours)} past the ${fmt(fast.capHours)} h cap`
      : `${formatSpan(fast.capHours - fast.hours)} left under the ${fmt(fast.capHours)} h cap`;
    const since = fast.last?.item ? ` · since ${fast.last.item}` : "";
    return { value: formatSpan(fast.hours), note: note + since, over: fast.over, meter: fast.hours };
  }

  function doseCopy(countdown) {
    if (!countdown.next) {
      return { value: "—", note: "No upcoming dose on the plan." };
    }
    const name = compoundName(countdown.next.compound);
    const when = formatShortDate(countdown.next.day);
    const amount = `${fmt(countdown.next.dose_mg, 2)} mg`;
    const lead = countdown.hours < 0 ? `${formatSpan(countdown.hours)} overdue` : `in ${formatSpan(countdown.hours)}`;
    return { value: lead, note: `${name} ${amount} · ${when}` };
  }

  function stallCopy(report) {
    if (!report.ready) return report.reason || "Not enough weigh-ins in this range.";
    const rate = `${report.weeklyLb > 0 ? "+" : ""}${fmt(report.weeklyLb, 2)} lb/week`;
    const pct = `${report.pctPerWeek > 0 ? "+" : ""}${fmt(report.pctPerWeek, 2)}% of body weight`;
    const low = `Low ${fmt(report.lowLb, 1)} lb on ${formatShortDate(report.lowDay)}`;
    if (report.verdict === "losing") return `Losing ${rate} (${pct}). ${low}.`;
    if (report.verdict === "gaining") return `Up ${rate} (${pct}). ${low}.`;
    return `Flat. ${rate} (${pct}), inside ±${fmt(0.25, 2)}% per week. ${low}.`;
  }

  function renderStallCard(report, range) {
    const ranges = [[14, "14D"], [28, "28D"], [60, "60D"], [90, "90D"]];
    const label = report.verdict === "losing" ? "Losing" : report.verdict === "gaining" ? "Gaining" : report.verdict === "flat" ? "Flat" : "Not enough data";
    return `<section class="card" aria-labelledby="stall-title">
      <div class="card-header">
        <h2 id="stall-title" class="card-title">Weight rate</h2>
        <div class="seg-group" role="group" aria-label="Stall window">
          ${ranges.map(([days, text]) => `<button type="button" class="seg-btn ${range === days ? "active" : ""}" aria-pressed="${range === days}" data-stall-range="${days}">${text}</button>`).join("")}
        </div>
      </div>
      <div class="kpi-value stall-${esc(report.verdict)}">${esc(label)}</div>
      <p class="kpi-sub">${esc(stallCopy(report))}</p>
      ${report.ready ? `<p class="kpi-sub">7-day trend ${fmt(report.trend, 1)} lb · scale ${fmt(report.scale, 1)} lb · ${fmt(report.weighIns)} weigh-ins from ${esc(formatShortDate(report.anchorDay))} to ${esc(formatShortDate(report.lastDay))}.</p>` : ""}
    </section>`;
  }

  function renderGapCard(gaps) {
    const mealCount = gaps.missingMealDays.length;
    const weighCount = gaps.missingWeighDays.length;
    const mealList = gaps.missingMealDays.slice(-5).map((day) => formatShortDate(day)).join(", ");
    const weighList = gaps.missingWeighDays.slice(-5).map((day) => formatShortDate(day)).join(", ");
    const weighNote = gaps.weighGapDays > 1 && gaps.lastWeigh
      ? `Last weigh-in was ${formatShortDate(gaps.lastWeigh.day)} (${gaps.weighGapDays} days ago).`
      : gaps.weighedToday ? "Weighed in today." : "No weigh-in yet today.";
    return `<section class="card" aria-labelledby="gaps-title">
      <h2 id="gaps-title" class="card-title">Logging gaps</h2>
      <p class="nudge${mealCount ? "" : " quiet"}"><strong>${mealCount ? `${mealCount} day${mealCount === 1 ? "" : "s"} with no meals` : "Meals logged every day"}</strong> in the last ${gaps.lookback - 1} full days${mealList ? `: ${esc(mealList)}` : "."}</p>
      <p class="nudge${weighCount ? "" : " quiet"}"><strong>${weighCount ? `${weighCount} day${weighCount === 1 ? "" : "s"} without a weigh-in` : "Weigh-ins are filled in"}</strong>${weighList ? `: ${esc(weighList)}. ` : ". "}${esc(weighNote)}</p>
      ${gaps.todayLogged ? "" : `<p class="nudge">Nothing logged for today yet.</p>`}
    </section>`;
  }

  function clockHour(hour) {
    if (hour == null || !Number.isFinite(hour)) return "—";
    const h = ((Math.floor(hour) % 24) + 24) % 24;
    const m = Math.round((hour - Math.floor(hour)) * 60) % 60;
    const suffix = h >= 12 ? "PM" : "AM";
    const h12 = h % 12 || 12;
    return `${h12}:${String(m).padStart(2, "0")} ${suffix}`;
  }

  function renderSleepCard(sleep) {
    if (!sleep.nights && !sleep.rhr && !sleep.hrv) return "";
    const bits = [];
    if (sleep.short) bits.push(`Averaging ${fmt(sleep.avgSleep, 1)} h, under 6.5 h.`);
    else if (sleep.avgSleep != null) bits.push(`Averaging ${fmt(sleep.avgSleep, 1)} h across ${sleep.nights} night${sleep.nights === 1 ? "" : "s"}.`);
    if (sleep.bedtimeNights >= 4) {
      const habit = sleep.late ? "Late" : "Bedtime";
      const spread = sleep.bedtimeSpread != null ? `, spread ${fmt(sleep.bedtimeSpread, 1)} h` : "";
      bits.push(`${habit} around ${clockHour(sleep.bedtimeMeanHour)}${spread}${sleep.irregular ? " — irregular." : "."}`);
    } else if (sleep.nights) {
      bits.push("Bedtime is not in the synced metrics, so this cannot tell whether nights run late.");
    }
    return `<section class="card" aria-labelledby="sleep-title">
      <div class="card-header"><h2 id="sleep-title" class="card-title">Sleep and recovery</h2>
        ${sleep.lastNight ? `<span class="pill violet">${esc(formatShortDate(sleep.lastNight.day))} · ${fmt(sleep.lastNight.hours, 1)} h</span>` : ""}
      </div>
      <p>${bits.map(esc).join(" ")}</p>
      <div class="metric-chip-grid">
        ${sleep.rhr ? `<div class="metric-chip"><div class="metric-chip-label">Resting HR</div><div class="metric-chip-val">${fmt(sleep.rhr.value)}<span class="metric-chip-sub"> bpm</span></div><div class="metric-chip-sub">14-day median ${fmt(sleep.rhr.median)} · ${esc(formatShortDate(sleep.rhr.day))}</div></div>` : ""}
        ${sleep.hrv ? `<div class="metric-chip"><div class="metric-chip-label">HRV</div><div class="metric-chip-val">${fmt(sleep.hrv.value)}<span class="metric-chip-sub"> ms</span></div><div class="metric-chip-sub">14-day median ${fmt(sleep.hrv.median)} · ${esc(formatShortDate(sleep.hrv.day))}</div></div>` : ""}
      </div>
    </section>`;
  }

  function renderFastDose(fast, countdown, staleNote) {
    const fastText = fastCopy(fast);
    const doseText = doseCopy(countdown);
    return `<div class="grid grid-2">
      <section class="card" id="fast-card" aria-labelledby="fast-title">
        <h2 id="fast-title" class="card-title">Fast</h2>
        <div class="kpi-value" id="fast-readout">${esc(fastText.value)}</div>
        <div id="fast-meter">${meterBar(fastText.meter, FAST_CAP_HOURS, fastText.over)}</div>
        <p class="kpi-sub" id="fast-note">${esc(fastText.note)}</p>
      </section>
      <section class="card" aria-labelledby="dose-title">
        <h2 id="dose-title" class="card-title">Next dose</h2>
        <div class="kpi-value">${esc(doseText.value)}</div>
        <p class="kpi-sub">${esc(doseText.note)}</p>
        ${staleNote ? `<p class="kpi-sub">${esc(staleNote)}</p>` : ""}
      </section>
    </div>`;
  }

  // View Renderers
  function renderOverview(d) {
    const g = getGoals(d);
    const clock = nowDate();
    const todayKey = localDayKey(clock, g.tz);
    const weights = d.weights || [];
    const latestW = weights[weights.length - 1];
    const currentWeight = num(latestW?.weight_lb);
    const lostLb = currentWeight !== null && g.startWeight !== null ? g.startWeight - currentWeight : null;
    const totalToLose = g.startWeight !== null && g.weight !== null ? g.startWeight - g.weight : 0;
    const pctGoal = lostLb !== null && totalToLose !== 0 ? Math.max(0, Math.min(100, (lostLb / totalToLose) * 100)) : null;

    const board = todayNutrition(d.daily_totals, d.meals, g, todayKey, g.tz);
    const todayCal = board.calories;
    const todayPro = board.protein;
    const calorieNote = g.calories ? leftLine(board.calorieLeft, "kcal") || `Goal ${fmt(g.calories)} kcal` : "No calorie target";
    const proteinNote = g.protein ? leftLine(board.proteinLeft, "g") || `Floor ${fmt(g.protein)} g` : "No protein target";

    const healthRows = d.daily_health || [];
    const latestSleep = healthRows.findLast((r) => num(r.sleep_hours) !== null);
    const sleepDetail = latestSleep ? [
      esc(formatShortDate(latestSleep.day)),
      num(latestSleep.hrv_ms) !== null ? `HRV ${fmt(latestSleep.hrv_ms)} ms` : "",
      num(latestSleep.resting_hr) !== null ? `RHR ${fmt(latestSleep.resting_hr)} bpm` : "",
    ].filter(Boolean).join(" · ") : "No sleep readings";

    const switched = glp1Switch(d.doses, d.protocol, d.profile?.settings, g.tz);
    const plannedStart = protocolSwitch(d.protocol);
    const onReta = switched?.day && switched.day <= todayKey;
    const activeMg = levelMg(d.doses, d.protocol, onReta ? "retatrutide" : "tirzepatide", clock.getTime());
    const otherMg = levelMg(d.doses, d.protocol, onReta ? "tirzepatide" : "retatrutide", clock.getTime());
    const countdown = doseCountdown(d.doses, d.dose_plan, g.tz, clock);
    const fast = fastStatus(d.meals, g.tz, clock);
    const levelNote = [
      onReta ? "Retatrutide" : "Tirzepatide",
      otherMg != null ? `${onReta ? "Tirzepatide" : "Retatrutide"} still ${fmt(otherMg, 2)} mg` : "",
      switched ? `switch ${formatShortDate(switched.day)}` : "",
    ].filter(Boolean).join(" · ");
    const staleNote = countdown.stale.length
      ? `${countdown.stale.map((row) => `${compoundName(row.compound)} ${formatShortDate(row.day)}`).join(", ")} is still on the sheet and was not logged.`
      : (plannedStart && switched && plannedStart.day !== switched.day
        ? `The protocol row still says ${formatShortDate(plannedStart.day)}. The switch date is the first logged dose.`
        : "");

    const whoopHr = latestMetric(d.health_metrics, "whoop_hr_bpm");
    const whoopHrv = latestMetric(d.health_metrics, "whoop_hrv_rmssd_ms");
    const whoopStress = latestMetric(d.health_metrics, "whoop_stress");
    const whoopBat = latestMetric(d.health_metrics, "whoop_battery_pct");

    const recentWeights = filterByDays(weights, (w) => localDayKey(w.measured_at, g.tz), 60, g.tz);
    const weightTrend = buildWeightTrendSeries(weights, g.tz, 60);
    const wVals = weightTrend.points.map((p) => p.weight);
    const wLabels = weightTrend.points.map((p) => p.day);
    const wEma = weightTrend.points.map((p) => p.ema);

    const recentFood = (d.daily_totals || []).slice(-14);
    const adaptive = computeAdaptiveMetrics(d);

    $("view-overview").innerHTML = `
      <div class="stack">
        <div class="stats">
          ${statCard("nutrition", "Calories today", fmt(todayCal), "kcal",
            calorieNote,
            buildRingSVG(g.calories ? todayCal / g.calories : 0, g.calories && todayCal > g.calories ? "var(--chart-amber)" : "var(--chart-blue)"))}
          ${statCard("nutrition", "Protein today", fmt(todayPro), "g",
            proteinNote,
            buildRingSVG(g.protein ? todayPro / g.protein : 0, "var(--chart-periwinkle)"))}
          ${statCard("health", "Latest sleep", fmt(latestSleep?.sleep_hours, 1), latestSleep ? "h" : "",
            sleepDetail,
            buildRingSVG((num(latestSleep?.sleep_hours) || 0) / 7.5, "var(--chart-violet)"))}
          ${statCard("glp1", onReta ? "Retatrutide now" : "Tirzepatide now", fmt(activeMg, 2), "mg",
            levelNote,
            '<svg class="dose-icon" viewBox="0 0 24 24" aria-hidden="true"><path d="m5 12 7-7a5 5 0 0 1 7 7l-7 7a5 5 0 0 1-7-7Zm4-4 7 7"/></svg>')}
        </div>

        ${renderFastDose(fast, countdown, staleNote)}
        ${renderStallCard(stallReport(d.weights, g.tz, state.stallRange, clock), state.stallRange)}
        ${renderGapCard(loggingGaps(d.meals, d.weights, g.tz, clock))}
        ${renderSleepCard(sleepRecovery(d.daily_health, d.health_metrics, g.tz, clock))}

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Weight trend</h2>
              <span class="pill blue">60 days · ${recentWeights.length} weigh-ins</span>
            </div>
            ${buildLineChart({
              labels: wLabels,
              series: [
                { name: "Scale", values: wVals, color: "var(--chart-blue)", type: "dots", unit: " lb" },
                { name: "Smoothed EMA", values: wEma, color: "var(--chart-sand)", fill: true, unit: " lb" },
              ],
              refLines: [{ value: g.weight, label: `Goal ${fmt(g.weight)} lb`, color: "var(--chart-periwinkle)" }],
              yUnit: " lb",
            })}
          </div>

          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Calorie history</h2>
              <span class="pill">Last 14 logged days</span>
            </div>
            ${buildBarChart({
              items: recentFood.map((r) => ({ label: String(r.date).slice(0, 10), value: num(r.calories) ?? 0 })),
              target: g.calories,
              color: "var(--chart-blue)",
              overColor: "var(--chart-amber)",
              unit: " kcal",
              seriesName: "Calories",
            })}
          </div>
        </div>

        ${mealLogStrip(d.daily_totals, todayKey)}

        <div class="grid grid-3">
          <div class="card card-interactive" role="button" tabindex="0" data-jump-view="weight">
            <div class="card-header">
              <div class="card-title">Weight Progress</div>
              <span class="pill blue">${pctGoal !== null ? fmt(pctGoal) + "%" : "No target"}</span>
            </div>
            <div class="kpi-value">${fmt(currentWeight, 1)}<span class="kpi-unit">lb</span></div>
            <div class="kpi-sub">${lostLb !== null ? `${lostLb >= 0 ? "↓" : "↑"} ${fmt(Math.abs(lostLb), 1)} lb from ${fmt(g.startWeight, 1)} lb` : "—"}</div>
            <div class="progress-track"><div class="progress-fill" style="width:${(pctGoal ?? 0).toFixed(1)}%"></div></div>
            <div class="kpi-sub">Goal ${fmt(g.weight, 0)} lb · ${adaptive.weeklyRateLb !== null ? `${fmt(adaptive.weeklyRateLb, 2)} lb/wk` : "tracking"}</div>
          </div>

          <div class="card card-interactive" role="button" tabindex="0" data-jump-view="deepdive">
            <div class="card-header">
              <div class="card-title">Weekly Calorie Bank</div>
              <span class="pill ${adaptive.bankedKcal >= 0 ? "" : "amber"}">${Number.isFinite(adaptive.bankedKcal) && adaptive.bankedKcal >= 0 ? "+" : ""}${fmt(adaptive.bankedKcal)} kcal</span>
            </div>
            <div class="kpi-value">${fmt(adaptive.rebalancedDaily)}<span class="kpi-unit">kcal/day</span></div>
            <div class="kpi-sub">Rebalanced target for ${adaptive.remainingDays} remaining day${adaptive.remainingDays === 1 ? "" : "s"}</div>
            <div class="kpi-sub" style="margin-top:8px">Protein floor hit: <strong>${adaptive.proteinHits}/${adaptive.completedCount}</strong> completed days</div>
          </div>

          <div class="card card-interactive" role="button" tabindex="0" data-jump-view="deepdive">
            <div class="card-header">
              <div class="card-title">Estimated daily burn</div>
              <span class="pill violet">${esc(adaptive.confidence)}</span>
            </div>
            <div class="kpi-value">${adaptive.estTdee !== null ? `${fmt(adaptive.estTdee)}<span class="kpi-unit">kcal</span>` : "—"}</div>
            ${adaptive.nextTarget !== null ? `<div class="kpi-sub">Next-week target: <strong>${fmt(adaptive.nextTarget)} kcal</strong></div>` : ""}
            <div class="kpi-sub" style="margin-top:8px">${adaptive.food28Count} food days between weigh-ins · ${adaptive.weight28Count} weigh-in days (last 28 days)</div>
          </div>
        </div>

        ${(whoopHr || whoopHrv || whoopStress || whoopBat) ? `
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Latest WHOOP readings</h2>
            </div>
            <div class="metric-chip-grid">
              ${datedMetricChip("Heart rate", whoopHr, 0, " bpm")}
              ${datedMetricChip("HRV (RMSSD)", whoopHrv, 1, " ms")}
              ${datedMetricChip("Stress", whoopStress, 2)}
              ${datedMetricChip("Band battery", whoopBat, 0, "%")}
            </div>
          </div>
        ` : ""}

        ${recoveryForecast(d.ml_prediction, todayKey)}

      </div>
    `;
  }

  function metricLabel(metric) {
    const unit = metric.unit.trim();
    return unit ? `${metric.label} (${unit})` : metric.label;
  }

  function metricReadout(metric, values, labels, axis, digits) {
    let index = values.length - 1;
    while (index >= 0 && !Number.isFinite(values[index])) index--;
    return `<div class="dive-reading" style="--series:${metric.color}">
      <div class="dive-series-name"><i class="series-key ${axis}" aria-hidden="true"></i>${esc(metric.label)}</div>
      <div class="dive-number">${fmt(values[index], digits)}<small>${esc(metric.unit)}</small></div>
      <div class="dive-meta">${index < 0 ? "No readings in range" : `Latest · ${esc(formatShortDate(labels[index]))}`}</div>
    </div>`;
  }

  function relationshipPlot(days, left, right) {
    if (!days.length) return "";
    const extent = (values) => [Math.min(...values), Math.max(...values)];
    const [minA, maxA] = extent(days.map((d) => d.a));
    const [minB, maxB] = extent(days.map((d) => d.b));
    const position = (v, min, max) => min === max ? 0.5 : (v - min) / (max - min);
    const dots = days.map(({ a, b }) => {
      const x = 12 + 216 * position(a, minA, maxA);
      const y = 86 - 76 * position(b, minB, maxB);
      return `<circle cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="2.6"/>`;
    }).join("");
    return `<figure class="relationship-plot">
      <figcaption>↑ ${esc(metricLabel(right))}</figcaption>
      <svg viewBox="0 0 240 96" role="img" aria-label="One dot per paired day. Horizontal axis: ${esc(left.label)}. Vertical axis: ${esc(right.label)}.">
        <path d="M8 6V90H232 M8 48H232 M120 6V90" fill="none" stroke="var(--line)" stroke-dasharray="2 3"/>
        <g fill="currentColor" fill-opacity=".65">${dots}</g>
      </svg>
      <div>${esc(metricLabel(left))} →</div>
    </figure>`;
  }

  function renderDeepDive(d, target = $("view-deepdive")) {
    const g = getGoals(d);
    const { labels, seriesFor } = buildDailySeriesMap(d, state.compareRange);
    const metaA = COMPARE_METRICS[state.compareA] || COMPARE_METRICS.weight;
    const metaB = COMPARE_METRICS[state.compareB] || COMPARE_METRICS.glp1;
    const valsA = seriesFor(state.compareA);
    const valsB = seriesFor(state.compareB);
    const hasReadings = valsA.some(Number.isFinite) || valsB.some(Number.isFinite);
    const corr = pearsonR(valsA, valsB);
    const pairedDays = labels.map((day, i) => ({ day, a: valsA[i], b: valsB[i] }))
      .filter(({ a, b }) => Number.isFinite(a) && Number.isFinite(b)).reverse();
    const rightColor = metaA.color === metaB.color ? "var(--chart-amber)" : metaB.color;
    const strength = Math.abs(corr.r);
    const relationship = corr.r === null
      ? (corr.n < 4 ? "Four days with both readings are needed to measure a relationship." : "A reading stayed constant across these days.")
      : strength < 0.3 ? "Little linear relationship in this range."
      : corr.r > 0 ? "Higher values tended to occur together." : "Higher values of one tended to coincide with lower values of the other.";
    const metricSelect = (id, selected, other, label) => `<label>${label}
      <select id="${id}" class="control-select">
        ${Object.entries(COMPARE_METRICS).map(([key, m]) => `<option value="${key}" ${key === selected ? "selected" : ""} ${key === other ? "disabled" : ""}>${esc(metricLabel(m))}</option>`).join("")}
      </select></label>`;
    const decimals = { glp1: 2, weight: 1, weight_ema: 1, sleep: 1, whoop_stress: 1, whoop_hrv: 1 };
    const adaptive = computeAdaptiveMetrics(d);
    const cycleStats = computeDoseCycleStats(d, labels[0], labels[labels.length - 1]);
    const maxCycleCal = Math.max(...cycleStats.map((c) => c.avgCal || 0), g.calories, 1);

    const acrossYears = labels[0].slice(0, 4) !== labels[labels.length - 1].slice(0, 4);
    const presets = [
      ["weight", "glp1", "Weight vs. GLP-1"],
      ["weight_ema", "glp1", "Smoothed weight vs. GLP-1"],
      ["calories", "glp1", "Calories vs. GLP-1"],
      ["hrv", "sleep", "HRV vs. Sleep"],
      ["rhr", "active_kcal", "Resting HR vs. Active Burn"],
      ["food_noise", "glp1", "Food Noise vs. GLP-1"],
    ];

    target.innerHTML = `
      <div class="stack">
        <section class="card dive-comparison" aria-labelledby="comparison-title">
          <header class="dive-head">
            <div><h2 id="comparison-title">Metric comparison</h2>
              <p class="dive-meta">${esc(formatShortDate(labels[0], acrossYears))} – ${esc(formatShortDate(labels[labels.length - 1], acrossYears))}</p>
            </div>
            <div class="seg-group" role="group" aria-label="Comparison period">
              ${[30, 90, 180, 365].map((days) => `<button type="button" id="compare-range-${days}" class="seg-btn ${state.compareRange === days ? "active" : ""}" aria-pressed="${state.compareRange === days}" data-compare-range="${days}">${days === 365 ? "1Y" : `${days}D`}</button>`).join("")}
            </div>
          </header>
          <div class="dive-workspace">
            <div class="dive-trends">
              <details class="dive-settings" ${document.querySelector(".dive-settings[open]") ? "open" : ""}>
                <summary>Change metrics</summary>
                <div class="dive-fields">
                  <label>Quick comparison<select id="compare-preset" class="control-select">
                    <option value="">Custom pair</option>
                    ${presets.map(([a,b,title]) => `<option value="${a}/${b}" ${a === state.compareA && b === state.compareB ? "selected" : ""}>${esc(title)}</option>`).join("")}
                  </select></label>
                  ${metricSelect("compare-a", state.compareA, state.compareB, "Left axis")}
                  ${metricSelect("compare-b", state.compareB, state.compareA, "Right axis")}
                </div>
              </details>
              <div data-result="comparison">
                <div class="dive-readings">
                  ${metricReadout(metaA, valsA, labels, "left", decimals[state.compareA] ?? 0)}
                  ${metricReadout({ ...metaB, color: rightColor }, valsB, labels, "right", decimals[state.compareB] ?? 0)}
                </div>
                ${buildLineChart({
                  labels, height: compactCharts.matches ? 175 : 224, dualAxis: true, comparison: true,
                  series: [
                    { name: metaA.label, values: valsA, color: metaA.color, unit: metaA.unit, fill: true },
                    { name: metaB.label, values: valsB, color: rightColor, unit: metaB.unit, axis: "right" },
                  ],
                })}
                ${hasReadings ? '<p class="dive-chart-note">Each line uses its own scale. Select a day to see its records.</p>' : ""}
              </div>
            </div>
            <aside class="dive-relationship" data-result="correlation">
              <h3>Same-day relationship</h3>
              <div class="correlation-value">${corr.r === null ? "—" : (corr.r > 0 ? "+" : "") + fmt(corr.r, 2)}<small>Pearson r</small></div>
              <p>${relationship}</p>
              ${relationshipPlot(pairedDays, metaA, metaB)}
              <div class="dive-meta">${corr.n} of ${labels.length} days with both readings</div>
            </aside>
          </div>
          <div data-result="paired">
            ${pairedDays.length ? `<details class="paired-days" ${document.querySelector(".paired-days[open]") ? "open" : ""}>
              <summary>Paired daily readings <span>${pairedDays.length}</span></summary>
              <div class="table-wrap"><table>
                <thead><tr><th>Date</th><th class="num">${esc(metricLabel(metaA))}</th><th class="num">${esc(metricLabel(metaB))}</th></tr></thead>
                <tbody>${pairedDays.map(({ day, a, b }) => `<tr>
                  <td><button type="button" class="day-link" data-inspect-day="${day}">${esc(formatFullDate(day))}</button></td>
                  <td class="num">${fmt(a, 2)}</td>
                  <td class="num">${fmt(b, 2)}</td></tr>`).join("")}</tbody>
              </table></div>
            </details>` : ""}
          </div>
        </section>

        <div class="grid grid-2 dive-support">
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Days since a GLP-1 dose</h2>
              <span class="dive-meta">Past ${state.compareRange} days</span>
            </div>
            <p class="kpi-sub">Day 0 is the local date of a dose. Food averages include days with at least 400 logged kcal.</p>
            ${cycleStats.some((c) => c.n || c.checkins) ? `
              <div class="table-wrap">
                <table>
                  <thead><tr><th>Cycle Day</th><th class="num">Food days</th><th>Avg Calories</th><th class="num">Avg Protein</th><th class="num">Food Noise (logs)</th></tr></thead>
                  <tbody>
                    ${cycleStats.map((c) => `
                      <tr>
                        <td><strong>${esc(c.label)}</strong></td>
                        <td class="num muted">${c.n}</td>
                        <td>
                          <span class="cycle-bar-track"><span class="cycle-bar-fill" style="width:${c.avgCal ? Math.min(100, (c.avgCal / maxCycleCal) * 100).toFixed(0) : 0}%"></span></span>
                          <strong>${c.avgCal ? fmt(c.avgCal) : "—"}</strong>
                        </td>
                        <td class="num">${c.avgPro ? `${fmt(c.avgPro)}g` : "—"}</td>
                        <td class="num">${c.checkins ? `${fmt(c.avgNoise, 1)} (${c.checkins})` : "—"}</td>
                      </tr>
                    `).join("")}
                  </tbody>
                </table>
              </div>
            ` : `<div class="empty-state">No food or check-in days matched a logged dose in this range.</div>`}
          </div>

          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Energy expenditure &amp; calorie bank</h2>
              <span class="pill violet">${esc(adaptive.confidence)}</span>
            </div>
            <div class="metric-chip-grid" style="margin-bottom:14px">
              <div class="metric-chip"><div class="metric-chip-label">Est. daily burn · 28 days</div><div class="metric-chip-val">${adaptive.estTdee ? `${fmt(adaptive.estTdee)} kcal` : "—"}</div></div>
              <div class="metric-chip"><div class="metric-chip-label">Weight pace · 28 days</div><div class="metric-chip-val">${adaptive.weeklyRateLb !== null ? `${fmt(adaptive.weeklyRateLb, 2)} lb/wk` : "—"}</div></div>
              <div class="metric-chip"><div class="metric-chip-label">Banked This Week</div><div class="metric-chip-val">${Number.isFinite(adaptive.bankedKcal) && adaptive.bankedKcal >= 0 ? "+" : ""}${fmt(adaptive.bankedKcal)} kcal</div></div>
              <div class="metric-chip"><div class="metric-chip-label">Rebalanced Daily</div><div class="metric-chip-val">${fmt(adaptive.rebalancedDaily)} kcal</div></div>
            </div>
            <div class="kpi-sub">
              ${g.calories ? `Saved target <strong>${fmt(g.calories)} kcal</strong>` : "No saved calorie target."}
              ${adaptive.nextTarget !== null ? ` · Suggested next-week target <strong>${fmt(adaptive.nextTarget)} kcal</strong>` : ""}
            </div>
          </div>
        </div>

        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Download records</h2>
            <span class="kpi-sub">CSV files · loaded records</span>
          </div>
          <div class="controls-row">
            <button type="button" class="btn ghost" data-export="weights">Export Weigh-ins (${(d.weights || []).length})</button>
            <button type="button" class="btn ghost" data-export="meals">Export Meals (${(d.meals || []).length})</button>
            <button type="button" class="btn ghost" data-export="daily_health">Export Daily Health (${(d.daily_health || []).length})</button>
            <button type="button" class="btn ghost" data-export="workouts">Export Workouts (${(d.workouts || []).length})</button>
          </div>
        </div>
      </div>
    `;
  }

  function getFilteredWeights(d, g) {
    const weights = d.weights || [];
    const q = state.weightSearch.trim().toLowerCase();
    return [...weights].reverse().filter((w) => {
      if (!q) return true;
      const localDay = localDayKey(w.measured_at, g.tz);
      return (
        String(w.notes || "").toLowerCase().includes(q) ||
        String(w.measured_at || "").toLowerCase().includes(q) ||
        localDay.includes(q)
      );
    });
  }

  function renderWeightRowsHtml(tableWeights, tz) {
    return tableWeights.slice(0, 40).map((w) => {
      const dk = localDayKey(w.measured_at, tz);
      return `
        <tr class="clickable-row" tabindex="0" data-inspect-day="${esc(dk)}">
          <td>${esc(formatDateTime(w.measured_at, tz))}</td>
          <td class="num"><strong>${fmt(w.weight_lb, 1)} lb</strong></td>
          <td class="muted">${esc(w.notes || "—")}</td>
        </tr>
      `;
    }).join("") || `<tr><td colspan="3" class="muted">No matching weigh-ins.</td></tr>`;
  }

  function updateWeightResults(d) {
    const target = $("view-weight");
    if (!target) return;
    const g = getGoals(d);
    const tableWeights = getFilteredWeights(d, g);
    const countEl = target.querySelector('[data-result="weight-count"]');
    const rowsEl = target.querySelector('[data-result="weights"]');
    if (countEl) countEl.textContent = `${tableWeights.length} rows`;
    if (rowsEl) rowsEl.innerHTML = renderWeightRowsHtml(tableWeights, g.tz);
  }

  function renderWeight(d, target = $("view-weight")) {
    const g = getGoals(d);
    const weights = d.weights || [];
    const weightTrend = buildWeightTrendSeries(weights, g.tz, state.weightRange);
    const vals = weightTrend.points.map((p) => p.weight);
    const labels = weightTrend.points.map((p) => p.day);
    const ema = weightTrend.points.map((p) => p.ema);

    const bfRows = filterByDays((d.measurements || []).filter((m) => m.metric === "body_fat_pct"), (m) => localDayKey(m.measured_at, g.tz), state.weightRange, g.tz);
    const lmRows = filterByDays((d.measurements || []).filter((m) => m.metric === "lean_mass_lb"), (m) => localDayKey(m.measured_at, g.tz), state.weightRange, g.tz);
    const latestBf = bfRows[bfRows.length - 1];
    const latestLm = lmRows[lmRows.length - 1];

    const currentW = num(weights[weights.length - 1]?.weight_lb);
    const nextMilestone = currentW !== null ? Math.floor((currentW - 0.01) / 5) * 5 : null;
    const bmi = currentW && g.heightIn ? (currentW / (g.heightIn * g.heightIn)) * 703 : null;

    const tableWeights = getFilteredWeights(d, g);
    const photos = (d.progress_photos || []).filter((p) => p.url);

    target.innerHTML = `
      <div class="stack">
        <div class="grid grid-4">
          <div class="card"><div class="card-title">Latest Weight</div><div class="kpi-value">${fmt(currentW, 1)}<span class="kpi-unit">lb</span></div><div class="kpi-sub">${esc(formatDateTime(weights[weights.length - 1]?.measured_at, g.tz))}</div></div>
          <div class="card"><div class="card-title">Next 5-lb Milestone</div><div class="kpi-value">${fmt(nextMilestone, 0)}<span class="kpi-unit">lb</span></div><div class="kpi-sub">${currentW && nextMilestone ? `${fmt(currentW - nextMilestone, 1)} lb to go` : "—"}</div></div>
          <div class="card"><div class="card-title">Body Fat</div><div class="kpi-value">${fmt(latestBf?.value, 1)}<span class="kpi-unit">%</span></div><div class="kpi-sub">Lean mass: ${fmt(latestLm?.value, 1)} lb</div></div>
          <div class="card"><div class="card-title">BMI</div><div class="kpi-value">${fmt(bmi, 1)}</div><div class="kpi-sub">Goal: ${fmt(g.weight, 0)} lb</div></div>
        </div>

        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Weight History &amp; Trend</h2>
            <div class="seg-group">
              ${[30, 90, 365, 9999].map((days) => `<button type="button" class="seg-btn ${state.weightRange === days ? "active" : ""}" aria-pressed="${state.weightRange === days}" data-weight-range="${days}">${days === 9999 ? "All" : days === 365 ? "1Y" : `${days}D`}</button>`).join("")}
            </div>
          </div>
          ${buildLineChart({
            labels,
            height: 260,
            series: [
              { name: "Weigh-ins", values: vals, color: "var(--chart-blue)", type: "dots", unit: " lb" },
              { name: "Smoothed EMA", values: ema, color: "var(--chart-sand)", fill: true, unit: " lb" },
            ],
            refLines: [{ value: g.weight, label: `Goal ${fmt(g.weight)} lb`, color: "var(--chart-periwinkle)" }],
            yUnit: " lb",
          })}
          <p class="kpi-sub">${esc(stallCopy(stallReport(weights, g.tz, state.weightRange, nowDate())))} The line above is a separate smoother. This rate uses a 7-day trend.</p>
        </div>

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header"><h2 class="card-title">Body Fat %</h2><span class="pill">${bfRows.length} pts</span></div>
            ${buildLineChart({
              labels: bfRows.map((r) => localDayKey(new Date(r.measured_at), g.tz)),
              series: [{ name: "Body Fat %", values: bfRows.map((r) => num(r.value)), color: "var(--chart-amber)", fill: true, unit: "%" }],
              yUnit: "%",
            })}
          </div>
          <div class="card">
            <div class="card-header"><h2 class="card-title">Lean Mass (lb)</h2><span class="pill">${lmRows.length} pts</span></div>
            ${buildLineChart({
              labels: lmRows.map((r) => localDayKey(new Date(r.measured_at), g.tz)),
              series: [{ name: "Lean Mass", values: lmRows.map((r) => num(r.value)), color: "var(--chart-periwinkle)", fill: true, unit: " lb" }],
              yUnit: " lb",
            })}
          </div>
        </div>

        ${photos.length ? `
          <div class="card">
            <div class="card-header"><h2 class="card-title">Private Progress Photos</h2><span class="pill violet">${photos.length} signed</span></div>
            <div class="photo-grid">
              ${photos.map((p) => `
                <div class="photo-card" role="button" tabindex="0" data-photo-url="${esc(p.url)}" data-photo-caption="${esc(`${formatFullDate(p.day)} · ${p.weight_lb ? `${fmt(p.weight_lb, 1)} lb` : ""} ${p.notes || ""}`)}">
                  <img src="${esc(p.url)}" alt="Progress photo ${esc(p.day)}" loading="lazy">
                  <div class="photo-meta">
                    <strong>${esc(formatShortDate(p.day))}</strong>
                    ${p.weight_lb ? `${fmt(p.weight_lb, 1)} lb` : ""}
                  </div>
                </div>
              `).join("")}
            </div>
          </div>
        ` : ""}

        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Weigh-in Log</h2>
            <div class="controls-row">
              <input id="weight-search" class="control-input" style="width:210px" type="text" placeholder="Filter by date or notes…" value="${esc(state.weightSearch)}">
              <span data-result="weight-count" class="pill">${tableWeights.length} rows</span>
            </div>
          </div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Date</th><th class="num">Weight</th><th>Notes</th></tr></thead>
              <tbody data-result="weights">
                ${renderWeightRowsHtml(tableWeights, g.tz)}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    `;
  }

  function getVisibleMeals(d, g) {
    const q = state.mealSearch.trim().toLowerCase();
    const visibleMeals = q
      ? [...(d.meals || [])].reverse().filter((m) => `${m.item} ${m.meal_type || ""} ${m.notes || ""}`.toLowerCase().includes(q)).slice(0, 60)
      : (d.meals || []).filter((m) => localDayKey(m.eaten_at, g.tz) === state.selectedMealDay);

    const daySum = visibleMeals.reduce(
      (acc, m) => ({
        cal: acc.cal + (num(m.calories) || 0),
        pro: acc.pro + (num(m.protein_g) || 0),
        carb: acc.carb + (num(m.carbs_g) || 0),
        fat: acc.fat + (num(m.fat_g) || 0),
        fib: acc.fib + (num(m.fiber_g) || 0),
      }),
      { cal: 0, pro: 0, carb: 0, fat: 0, fib: 0 }
    );
    return { q, visibleMeals, daySum };
  }

  function renderMealTotalsHtml(q, visibleMeals, daySum) {
    return `${q ? `Matching ${visibleMeals.length} meals:` : "Day total:"} <strong>${fmt(daySum.cal)} kcal</strong> · P <strong>${fmt(daySum.pro)}g</strong> · C ${fmt(daySum.carb)}g · F ${fmt(daySum.fat)}g · Fiber ${fmt(daySum.fib)}g`;
  }

  function renderMealRowsHtml(visibleMeals, tz) {
    return visibleMeals.map((m) => {
      const dk = localDayKey(m.eaten_at, tz);
      return `
        <tr class="clickable-row" tabindex="0" data-inspect-day="${esc(dk)}">
          <td class="muted">${esc(formatDateTime(m.eaten_at, tz))}</td>
          <td><span class="pill">${esc(m.meal_type || "meal")}</span></td>
          <td>${esc(m.item)}${m.quantity ? ` <span class="muted">(${esc(m.quantity)})</span>` : ""}</td>
          <td class="num"><strong>${fmt(m.calories)}</strong></td>
          <td class="num">${fmt(m.protein_g)}g</td>
          <td class="num">${fmt(m.carbs_g)}g</td>
          <td class="num">${fmt(m.fat_g)}g</td>
        </tr>
      `;
    }).join("") || `<tr><td colspan="7" class="muted">No matching meals.</td></tr>`;
  }

  function updateNutritionResults(d) {
    const target = $("view-nutrition");
    if (!target) return;
    const g = getGoals(d);
    const { q, visibleMeals, daySum } = getVisibleMeals(d, g);
    const titleEl = target.querySelector('[data-result="meal-title"]');
    const totalsEl = target.querySelector('[data-result="meal-totals"]');
    const rowsEl = target.querySelector('[data-result="meals"]');
    if (titleEl) titleEl.textContent = q ? `Meal Log (Search: "${state.mealSearch}")` : "Meal Log";
    if (totalsEl) totalsEl.innerHTML = renderMealTotalsHtml(q, visibleMeals, daySum);
    if (rowsEl) rowsEl.innerHTML = renderMealRowsHtml(visibleMeals, g.tz);
  }

  function renderNutrition(d, target = $("view-nutrition")) {
    const g = getGoals(d);
    const totals = d.daily_totals || [];
    const filteredTotals = filterByDays(totals, (r) => r.date, state.nutritionRange, g.tz);
    const avgCal = filteredTotals.length ? filteredTotals.reduce((a, b) => a + (num(b.calories) || 0), 0) / filteredTotals.length : null;
    const avgPro = filteredTotals.length ? filteredTotals.reduce((a, b) => a + (num(b.protein_g) || 0), 0) / filteredTotals.length : null;
    const proHitDays = g.protein ? filteredTotals.filter((r) => num(r.protein_g) >= g.protein).length : null;

    const mealDays = Array.from(new Set((d.meals || []).map((m) => localDayKey(m.eaten_at, g.tz)).filter(Boolean))).sort().reverse();
    if (!state.selectedMealDay || !mealDays.includes(state.selectedMealDay)) {
      state.selectedMealDay = mealDays[0] || localDayKey(nowDate(), g.tz);
    }

    const { q, visibleMeals, daySum } = getVisibleMeals(d, g);

    target.innerHTML = `
      <div class="stack">
        <div class="grid grid-4">
          <div class="card"><div class="card-title">Daily Calorie Target</div><div class="kpi-value">${fmt(g.calories)}<span class="kpi-unit">kcal</span></div><div class="kpi-sub">Avg (${state.nutritionRange}D): ${fmt(avgCal)} kcal</div></div>
          <div class="card"><div class="card-title">Daily Protein Floor</div><div class="kpi-value">${fmt(g.protein)}<span class="kpi-unit">g</span></div><div class="kpi-sub">Avg (${state.nutritionRange}D): ${fmt(avgPro)} g</div></div>
          <div class="card"><div class="card-title">Protein Floor Hits</div><div class="kpi-value">${fmt(proHitDays)}<span class="kpi-unit">/ ${filteredTotals.length} d</span></div><div class="kpi-sub">${proHitDays !== null && filteredTotals.length ? Math.round((proHitDays / filteredTotals.length) * 100) + "% hit rate" : "No target or food days"}</div></div>
          <div class="card"><div class="card-title">Logged Days</div><div class="kpi-value">${totals.length}</div><div class="kpi-sub">${(d.meals || []).length} total meals logged</div></div>
        </div>

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Daily Calories vs. Target</h2>
              <div class="seg-group">
                ${[14, 30, 90].map((days) => `<button type="button" class="seg-btn ${state.nutritionRange === days ? "active" : ""}" aria-pressed="${state.nutritionRange === days}" data-nutrition-range="${days}">${days}D</button>`).join("")}
              </div>
            </div>
            ${buildBarChart({
              items: filteredTotals.map((r) => ({ label: String(r.date).slice(0, 10), value: num(r.calories) ?? 0 })),
              target: g.calories,
              color: "var(--chart-blue)",
              overColor: "var(--chart-amber)",
              unit: " kcal",
              seriesName: "Calories",
            })}
          </div>

          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Daily Protein vs. Floor</h2>
              <span class="pill">${fmt(g.protein)} g floor</span>
            </div>
            ${buildBarChart({
              items: filteredTotals.map((r) => ({ label: String(r.date).slice(0, 10), value: num(r.protein_g) ?? 0 })),
              target: g.protein,
              color: "var(--chart-periwinkle)",
              overColor: "var(--chart-periwinkle)",
              unit: " g",
              seriesName: "Protein",
            })}
          </div>
        </div>

        <div class="card">
          <div class="card-header">
            <h2 class="card-title" data-result="meal-title">Meal Log ${q ? `(Search: "${esc(state.mealSearch)}")` : ""}</h2>
            <div class="controls-row">
              <input id="meal-search" class="control-input" style="width:210px" type="text" placeholder="Search all meals…" value="${esc(state.mealSearch)}">
              <select id="meal-day-select" class="control-select" style="width:auto;min-width:170px">
                ${mealDays.map((day) => `<option value="${esc(day)}" ${day === state.selectedMealDay ? "selected" : ""}>${esc(day)} (${esc(formatShortDate(day))})</option>`).join("")}
              </select>
            </div>
          </div>
          <div class="kpi-sub" data-result="meal-totals" style="margin-bottom:12px">
            ${renderMealTotalsHtml(q, visibleMeals, daySum)}
          </div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Time</th><th>Meal</th><th>Item</th><th class="num">kcal</th><th class="num">P</th><th class="num">C</th><th class="num">F</th></tr></thead>
              <tbody data-result="meals">
                ${renderMealRowsHtml(visibleMeals, g.tz)}
              </tbody>
            </table>
          </div>
        </div>

        <div class="card">
          <div class="card-header"><h2 class="card-title">Weekly Summary</h2></div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Week</th><th class="num">Days Logged</th><th class="num">Avg kcal</th><th class="num">Avg Protein</th><th class="num">Avg Weight</th></tr></thead>
              <tbody>
                ${[...(d.weekly_summary || [])].reverse().slice(0, 12).map((w) => `
                  <tr>
                    <td>${esc(formatShortDate(w.week))}</td>
                    <td class="num">${fmt(w.days_logged)}</td>
                    <td class="num">${fmt(w.avg_daily_calories)} kcal</td>
                    <td class="num">${fmt(w.avg_protein_g)} g</td>
                    <td class="num">${fmt(w.avg_weight_lb, 1)} lb</td>
                  </tr>
                `).join("") || `<tr><td colspan="5" class="muted">No weekly summaries yet.</td></tr>`}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    `;
  }

  function renderGlp1(d) {
    const g = getGoals(d);
    const clock = nowDate();
    const todayKey = localDayKey(clock, g.tz);
    const switched = glp1Switch(d.doses, d.protocol, d.profile?.settings, g.tz);
    const plannedStart = protocolSwitch(d.protocol);
    const countdown = doseCountdown(d.doses, d.dose_plan, g.tz, clock);
    const futureShots = countdown.upcoming.map((row) => ({
      taken_at: row.scheduled_at || new Date(localInstant(row.day, 10, 0, g.tz)).toISOString(),
      dose_mg: row.dose_mg,
      compound: row.compound,
    }));
    const curveLabels = [];
    const tirz = [];
    const reta = [];
    const tirzPlan = [];
    const retaPlan = [];
    for (let offset = -28; offset <= 7; offset++) {
      const day = shiftDay(todayKey, offset);
      const at = snapshotTime(day, g.tz);
      curveLabels.push(day);
      tirz.push(levelMg(d.doses, d.protocol, "tirzepatide", at));
      reta.push(levelMg(d.doses, d.protocol, "retatrutide", at));
      const planned = at > clock.getTime();
      tirzPlan.push(planned ? levelMg(d.doses, d.protocol, "tirzepatide", at, futureShots) : null);
      retaPlan.push(planned ? levelMg(d.doses, d.protocol, "retatrutide", at, futureShots) : null);
    }
    const retaNow = levelMg(d.doses, d.protocol, "retatrutide", clock.getTime());
    const tirzNow = levelMg(d.doses, d.protocol, "tirzepatide", clock.getTime());
    const switchNote = switched
      ? `Switch is the first logged retatrutide dose, ${formatShortDate(switched.day)} (${fmt(switched.mg, 2)} mg).`
      : "No retatrutide dose is logged yet.";
    const planNote = plannedStart && (!switched || plannedStart.day !== switched.day)
      ? ` The protocol row still lists ${formatShortDate(plannedStart.day)} (${plannedStart.status || "planned"}).`
      : "";

    const upcomingPlan = countdown.upcoming.slice(0, 8);
    const recentCheckins = [...(d.checkins || [])].reverse().slice(0, 16);
    const recentThoughts = [...(d.food_thoughts || [])].reverse().slice(0, 14);
    const recentEffects = [...(d.side_effects || [])].reverse().slice(0, 14);

    $("view-glp1").innerHTML = `
      <div class="stack">
        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Estimated drug level</h2>
            <span class="pill">Tirz ${fmt(tirzNow, 2)} mg · Reta ${fmt(retaNow, 2)} mg</span>
          </div>
          <p class="kpi-sub">${esc(switchNote + planNote)} Dashed lines assume the next open plan rows are taken. An unlogged past row is not treated as a dose.</p>
          ${buildLineChart({
            labels: curveLabels,
            height: 240,
            series: [
              { name: "Tirzepatide", values: tirz, color: "var(--chart-blue)", fill: true, unit: " mg" },
              { name: "Retatrutide", values: reta, color: "var(--chart-sand)", fill: true, unit: " mg" },
              { name: "Tirzepatide if planned", values: tirzPlan, logged: tirz, color: "var(--chart-blue)", dashed: true, unit: " mg" },
              { name: "Retatrutide if planned", values: retaPlan, logged: reta, color: "var(--chart-sand)", dashed: true, unit: " mg" },
            ].filter((series) => series.values.some((value, index) => Number.isFinite(value) && (!series.dashed || value !== series.logged[index]))),
            markers: switched ? [{ day: switched.day, label: switched.mg ? `${fmt(switched.mg, 1)} mg` : "First dose" }] : [],
            yFloor: 0,
            yUnit: " mg",
          })}
        </div>

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header"><h2 class="card-title">Logged Doses</h2><span class="pill">${(d.doses || []).length} total</span></div>
            <div class="table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Compound</th><th class="num">Dose</th><th>Site</th></tr></thead>
                <tbody>
                  ${[...(d.doses || [])].reverse().map((dose) => `
                    <tr class="clickable-row" tabindex="0" data-inspect-day="${esc(localDayKey(dose.taken_at, g.tz))}">
                      <td>${esc(formatDateTime(dose.taken_at, g.tz))}</td>
                      <td>${esc(compoundName(dose.compound))}</td>
                      <td class="num"><strong>${doseAmountLabel(dose)}</strong></td>
                      <td class="muted">${esc(dose.skipped ? "—" : dose.site || "—")}</td>
                    </tr>
                  `).join("") || `<tr><td colspan="4" class="muted">No doses logged.</td></tr>`}
                </tbody>
              </table>
            </div>
          </div>

          <div class="card">
            <div class="card-header"><h2 class="card-title">Upcoming Dose Plan</h2><span class="pill violet">${upcomingPlan.length} planned</span></div>
            <div class="table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Compound</th><th class="num">Dose</th><th>Draw</th></tr></thead>
                <tbody>
                  ${upcomingPlan.map((p) => `
                    <tr>
                      <td>${esc(formatShortDate(p.planned_on))}</td>
                      <td>${esc(compoundName(p.compound))}</td>
                      <td class="num"><strong>${fmt(p.dose_mg, 2)} mg</strong></td>
                      <td class="muted">${esc(p.vial_draw || (p.units ? `${p.units} u` : "—"))}</td>
                    </tr>
                  `).join("") || `<tr><td colspan="4" class="muted">No upcoming planned doses.</td></tr>`}
                </tbody>
              </table>
            </div>
          </div>
        </div>

        <div class="card">
          <div class="card-header"><h2 class="card-title">Recent Daily Check-ins</h2><span class="pill">${(d.checkins || []).length} total</span></div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Day</th><th class="num">Food Noise</th><th class="num">Energy</th><th class="num">Mood</th><th class="num">Sleep Qual</th><th>Notes</th></tr></thead>
              <tbody>
                ${recentCheckins.map((c) => `
                  <tr class="clickable-row" tabindex="0" data-inspect-day="${esc(String(c.day).slice(0, 10))}">
                    <td>${esc(formatShortDate(c.day))}</td>
                    <td class="num">${fmt(c.food_noise)}</td>
                    <td class="num">${fmt(c.energy)}</td>
                    <td class="num">${fmt(c.mood)}</td>
                    <td class="num">${fmt(c.sleep_quality)}</td>
                    <td class="muted">${esc(c.notes || "—")}</td>
                  </tr>
                `).join("") || `<tr><td colspan="6" class="muted">No check-ins logged.</td></tr>`}
              </tbody>
            </table>
          </div>
        </div>

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header"><h2 class="card-title">Food Thoughts</h2><span class="pill">${(d.food_thoughts || []).length} logged</span></div>
            ${recentThoughts.map((t) => `
              <div class="list-item">
                <div>
                  <div>${esc(t.note || "Food thought logged")}</div>
                  <div class="kpi-sub">${esc(formatDateTime(t.thought_at, g.tz))}</div>
                </div>
                <span class="pill ${num(t.strength) >= 3 ? "rose" : "amber"}">Strength ${fmt(t.strength)}/3</span>
              </div>
            `).join("") || `<div class="empty-state">No food thoughts logged.</div>`}
          </div>

          <div class="card">
            <div class="card-header"><h2 class="card-title">Side Effects</h2><span class="pill">${(d.side_effects || []).length} logged</span></div>
            ${recentEffects.map((s) => `
              <div class="list-item">
                <div>
                  <div><strong>${esc(s.effect)}</strong>${s.notes ? ` — ${esc(s.notes)}` : ""}</div>
                  <div class="kpi-sub">${esc(formatShortDate(s.recorded_on))}</div>
                </div>
                <span class="pill amber">${esc(s.severity || "logged")}</span>
              </div>
            `).join("") || `<div class="empty-state">No side effects logged.</div>`}
          </div>
        </div>
      </div>
    `;
  }

  function getFilteredWorkouts(d, g) {
    const wq = state.workoutSearch.trim().toLowerCase();
    return (d.workouts || []).filter((w) => {
      if (state.workoutActivity !== "all" && w.activity !== state.workoutActivity) return false;
      if (wq) {
        const localDay = localDayKey(w.started_at, g.tz);
        if (!`${w.activity} ${w.source || ""} ${w.started_at} ${localDay}`.toLowerCase().includes(wq)) return false;
      }
      return true;
    });
  }

  function renderWorkoutRowsHtml(filteredWorkouts, tz) {
    return filteredWorkouts.map((w) => `
      <tr class="clickable-row" tabindex="0" data-inspect-day="${esc(localDayKey(w.started_at, tz))}">
        <td>${esc(formatDateTime(w.started_at, tz))}</td>
        <td><strong>${esc(w.activity)}</strong></td>
        <td class="num">${fmt(w.duration_min, 0)} min</td>
        <td class="num">${num(w.distance_mi) ? `${fmt(w.distance_mi, 2)} mi` : "—"}</td>
        <td class="num">${fmt(w.active_kcal, 0)}</td>
        <td class="num">${fmt(w.avg_hr, 0)}</td>
        <td class="muted">${esc(w.source || "—")}</td>
      </tr>
    `).join("") || `<tr><td colspan="7" class="muted">No matching workouts.</td></tr>`;
  }

  function updateWorkoutResults(d) {
    const target = $("view-health");
    if (!target) return;
    const g = getGoals(d);
    const filteredWorkouts = getFilteredWorkouts(d, g);
    const countEl = target.querySelector('[data-result="workout-count"]');
    const rowsEl = target.querySelector('[data-result="workouts"]');
    if (countEl) countEl.textContent = `Workouts (${filteredWorkouts.length} shown of ${fmt(d.workout_count)} total)`;
    if (rowsEl) rowsEl.innerHTML = renderWorkoutRowsHtml(filteredWorkouts, g.tz);
  }

  function renderHealth(d, target = $("view-health")) {
    const g = getGoals(d);
    const rows = filterByDays(d.daily_health || [], (r) => r.day, state.healthRange, g.tz);
    const labels = rows.map((r) => String(r.day).slice(0, 10));

    const hm = d.health_metrics || {};
    const whoopKeys = [
      ["whoop_hr_bpm", "WHOOP HR", "bpm", 0],
      ["whoop_hrv_rmssd_ms", "WHOOP HRV RMSSD", "ms", 1],
      ["whoop_hrv_sdnn_ms", "WHOOP HRV SDNN", "ms", 1],
      ["whoop_hrv_pnn50_pct", "WHOOP pNN50", "%", 1],
      ["whoop_stress", "WHOOP Stress", "", 2],
      ["whoop_battery_pct", "WHOOP Battery", "%", 0],
      ["spo2_avg", "SpO2 Avg", "%", 1],
      ["respiratory_rate", "Resp. Rate", "br/m", 1],
      ["daylight_min", "Daylight", "min", 0],
      ["hr_recovery_1min_bpm", "HR Recovery 1m", "bpm", 0],
    ];

    const latestSleep = rows.findLast((r) => num(r.sleep_hours) !== null);
    const latestSleepDay = latestSleep ? String(latestSleep.day).slice(0, 10) : "";
    const sleepStages = [
      ["Deep", metricOnDay(hm, "sleep_deep_min", latestSleepDay)],
      ["REM", metricOnDay(hm, "sleep_rem_min", latestSleepDay)],
    ].filter(([, value]) => value !== null);
    const activities = Array.from(new Set((d.workouts || []).map((w) => w.activity).filter(Boolean))).sort();
    const filteredWorkouts = getFilteredWorkouts(d, g);

    target.innerHTML = `
      <div class="stack">
        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Latest biometrics</h2>
            <div class="seg-group">
              ${[14, 30, 90, 365].map((days) => `<button type="button" class="seg-btn ${state.healthRange === days ? "active" : ""}" aria-pressed="${state.healthRange === days}" data-health-range="${days}">${days === 365 ? "1Y" : `${days}D`}</button>`).join("")}
            </div>
          </div>
          <div class="metric-chip-grid">
            ${whoopKeys.map(([key, label, unit, digits]) => {
              const pt = latestMetric(hm, key);
              return `
                <div class="metric-chip">
                  <div class="metric-chip-label">${esc(label)}</div>
                  <div class="metric-chip-val">${pt ? `${fmt(pt.value, digits)}${unit ? ` ${esc(unit)}` : ""}` : "—"}</div>
                  <div class="metric-chip-sub">${pt ? esc(formatShortDate(pt.day)) : "No data"}</div>
                </div>
              `;
            }).join("")}
          </div>
        </div>

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header"><h2 class="card-title">HRV &amp; Resting Heart Rate</h2></div>
            ${buildLineChart({
              labels,
              dualAxis: true,
              yUnit: " ms",
              series: [
                { name: "HRV (ms)", values: rows.map((r) => num(r.hrv_ms)), color: "var(--chart-periwinkle)", fill: true, unit: " ms", axis: "left" },
                { name: "Resting HR (bpm)", values: rows.map((r) => num(r.resting_hr)), color: "var(--chart-rose)", unit: " bpm", axis: "right" },
              ],
            })}
          </div>

          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Sleep Duration</h2>
              ${sleepStages.length ? `<span class="pill violet">${esc(formatShortDate(latestSleepDay))} · ${sleepStages.map(([label, value]) => `${label} ${fmt(value)}m`).join(" · ")}</span>` : ""}
            </div>
            ${buildBarChart({
              items: rows.filter((r) => num(r.sleep_hours) !== null).map((r) => ({ label: String(r.day).slice(0, 10), value: num(r.sleep_hours) })),
              target: 7.5,
              color: "var(--chart-violet)",
              overColor: "var(--chart-periwinkle)",
              unit: " h",
              seriesName: "Sleep",
            })}
          </div>
        </div>

        <div class="card">
          <div class="card-header"><h2 class="card-title">Daily Steps</h2></div>
          ${buildBarChart({
            items: rows.filter((r) => num(r.steps) !== null).map((r) => ({ label: String(r.day).slice(0, 10), value: num(r.steps) })),
            target: 8000,
            color: "var(--chart-sand)",
            overColor: "var(--chart-periwinkle)",
            unit: " steps",
            seriesName: "Steps",
          })}
        </div>

        <div class="card">
          <div class="card-header">
            <h2 class="card-title" data-result="workout-count">Workouts (${filteredWorkouts.length} shown of ${fmt(d.workout_count)} total)</h2>
            <div class="controls-row">
              <select id="workout-activity-select" class="control-select" style="width:auto;min-width:140px">
                <option value="all" ${state.workoutActivity === "all" ? "selected" : ""}>All activities</option>
                ${activities.map((a) => `<option value="${esc(a)}" ${state.workoutActivity === a ? "selected" : ""}>${esc(a)}</option>`).join("")}
              </select>
              <input id="workout-search" class="control-input" style="width:180px" type="text" placeholder="Filter workouts…" value="${esc(state.workoutSearch)}">
            </div>
          </div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Date</th><th>Activity</th><th class="num">Duration</th><th class="num">Distance</th><th class="num">Active kcal</th><th class="num">Avg HR</th><th>Source</th></tr></thead>
              <tbody data-result="workouts">
                ${renderWorkoutRowsHtml(filteredWorkouts, g.tz)}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    `;
  }

  const views = { overview: renderOverview, weight: renderWeight, nutrition: renderNutrition,
    health: renderHealth, glp1: renderGlp1, deepdive: renderDeepDive };
  function routeFromHash() {
    const key = location.hash.slice(1).toLowerCase();
    return Object.prototype.hasOwnProperty.call(views, key) ? key : "overview";
  }

  function renderAll() {
    const d = state.dashboard;
    if (!d) return;
    chartRegistry.clear();
    chartSeq = 0;

    const g = getGoals(d);
    $("topbar-updated").textContent = d.as_of ? `Updated ${formatDateTime(d.as_of, g.tz)}` : "";

    $("section-date").textContent = formatFullDate(localDayKey(nowDate(), g.tz));
    for (const view of document.querySelectorAll(".view")) view.replaceChildren();
    showView(state.activeView);
  }

  function rerenderSection(fn) {
    if (!state.dashboard) return;
    const focusedId = document.activeElement?.id;
    fn(state.dashboard);
    attachChartInteractions();
    if (focusedId) $(focusedId)?.focus({ preventScroll: true });
  }

  // Keep native selects and text inputs mounted while their results change.
  function updateResults(render, view) {
    const target = $("view-" + view);
    if (!target) return;
    const staged = document.createElement("div");
    render(state.dashboard, staged);
    for (const result of staged.querySelectorAll("[data-result]")) {
      target.querySelector(`[data-result="${result.dataset.result}"]`)?.replaceWith(result);
    }
    attachChartInteractions();
  }

  function setComparison(left, right) {
    state.compareA = left;
    state.compareB = right;
    const selectA = $("compare-a");
    const selectB = $("compare-b");
    for (const option of selectA.options) option.disabled = option.value === right;
    for (const option of selectB.options) option.disabled = option.value === left;
    selectA.value = left;
    selectB.value = right;
    const preset = $("compare-preset");
    const pair = `${left}/${right}`;
    preset.value = Array.from(preset.options).some((option) => option.value === pair) ? pair : "";
    updateResults(renderDeepDive, "deepdive");
  }

  function showView(name) {
    if (!Object.prototype.hasOwnProperty.call(views, name)) return;
    state.activeView = name;
    document.querySelectorAll(".nav-tab").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.view === name);
      if (btn.dataset.view === name) {
        btn.setAttribute("aria-current", "page");
        $("section-title").textContent = name === "overview" ? "Today" : btn.textContent.trim();
      } else btn.removeAttribute("aria-current");
    });
    document.querySelectorAll(".view").forEach((sec) => {
      sec.classList.toggle("hidden", sec.id !== `view-${name}`);
    });
    const target = $("view-" + name);
    if (name === "overview") refreshForecastDate();
    if (!state.dashboard || target.firstElementChild) return;
    try {
      views[name](state.dashboard);
      attachChartInteractions();
    } catch (error) {
      console.error("Dashboard section failed", name, error.name);
      target.innerHTML = '<div class="card load-error" role="alert">This section couldn’t load. <button type="button" class="btn" data-retry-view>Try again</button></div>';
    }
  }

  function refreshForecastDate() {
    const card = $("recovery-forecast");
    if (!card || !state.dashboard) return;
    const today = localDayKey(nowDate(), state.dashboard.profile?.time_zone);
    if (card.dataset.forecastToday !== today) {
      card.outerHTML = recoveryForecast(state.dashboard.ml_prediction, today);
    }
  }

  function paintFastClock() {
    const readout = $("fast-readout");
    if (!readout || !state.dashboard || state.demo) return;
    const g = getGoals(state.dashboard);
    const copy = fastCopy(fastStatus(state.dashboard.meals, g.tz, nowDate()));
    readout.textContent = copy.value;
    const note = $("fast-note");
    if (note) note.textContent = copy.note;
    const meter = $("fast-meter");
    if (meter) meter.innerHTML = meterBar(copy.meter, FAST_CAP_HOURS, copy.over);
  }

  window.setInterval(refreshForecastDate, 60000);
  window.setInterval(paintFastClock, 30000);
  document.addEventListener("visibilitychange", () => {
    if (!document.hidden) {
      refreshForecastDate();
      paintFastClock();
    }
  });

  function showBanner(msg) {
    const el = $("status-banner");
    el.textContent = msg || "";
    el.classList.toggle("hidden", !msg);
  }

  function showAuthError(msg) {
    const el = $("auth-error");
    el.textContent = msg || "";
    el.classList.toggle("hidden", !msg);
  }

  let loadGeneration = 0;
  async function loadAndShowApp() {
    const generation = ++loadGeneration;
    $("auth-screen").classList.add("hidden");
    $("app-shell").classList.remove("hidden");
    $("refresh-btn").disabled = true;
    if (!state.dashboard) {
      showView(routeFromHash());
      $("topbar-updated").textContent = "Loading records…";
      $("inspect-today-btn").disabled = true;
    }
    showBanner("");
    try {
      const data = await fetchDashboard();
      if (generation !== loadGeneration) return;
      state.dashboard = data;
      rememberPayload(data);
      $("inspect-today-btn").disabled = false;
      renderAll();
      if (state.drawerDay) renderDayDrawer(state.drawerDay);
    } catch (err) {
      if (generation !== loadGeneration) return;
      if (err.message === "unauthorized") {
        clearSession();
        $("app-shell").classList.add("hidden");
        $("auth-screen").classList.remove("hidden");
        showAuthError("Session expired or credentials rejected. Please sign in again.");
      } else {
        const cached = rememberedPayload();
        if (!state.dashboard && cached) {
          state.dashboard = cached;
          $("inspect-today-btn").disabled = false;
          renderAll();
          showBanner("Offline. Showing the last records opened in this tab.");
        } else {
          $("topbar-updated").textContent = "Refresh failed";
          showBanner("Couldn’t load your records. Use Refresh to try again.");
        }
      }
    } finally {
      if (generation === loadGeneration) $("refresh-btn").disabled = false;
    }
  }

  // Event Wiring
  document.querySelectorAll(".auth-tab").forEach((tab) => {
    tab.addEventListener("click", () => {
      const mode = tab.dataset.authMode;
      document.querySelectorAll(".auth-tab").forEach((t) => {
        const on = t.dataset.authMode === mode;
        t.classList.toggle("active", on);
        t.setAttribute("aria-selected", String(on));
      });
      $("account-form").classList.toggle("hidden", mode !== "account");
      $("passcode-form").classList.toggle("hidden", mode !== "passcode");
      showAuthError("");
    });
  });

  $("account-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    showAuthError("");
    const btn = $("account-submit");
    btn.disabled = true;
    try {
      const email = $("email-input").value.trim();
      const password = $("password-input").value;
      const remember = $("remember-account").checked;
      const data = await authPost({ action: "signin", email, password });
      state.auth = readAccountSession(data, remember, { email });
      saveSession(state.auth, remember);
      await loadAndShowApp();
    } catch (err) {
      showAuthError(err.message || "Sign-in failed.");
    } finally {
      btn.disabled = false;
    }
  });

  $("passcode-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    showAuthError("");
    const passcode = $("passcode-input").value.trim();
    if (!passcode) {
      showAuthError("Please enter your passcode.");
      $("passcode-input").focus();
      return;
    }
    const btn = $("passcode-submit");
    btn.disabled = true;
    try {
      const candidateAuth = { mode: "passcode", passcode, remember: false };
      const { data, etag } = await fetchDashboardPayload(candidateAuth);
      ++loadGeneration;
      state.auth = candidateAuth;
      saveSession(state.auth, false);
      state.dashboard = data;
      state.dashboardEtag = etag;
      rememberPayload(data);
      $("auth-screen").classList.add("hidden");
      $("app-shell").classList.remove("hidden");
      $("inspect-today-btn").disabled = false;
      $("refresh-btn").disabled = false;
      showBanner("");
      state.activeView = routeFromHash();
      renderAll();
    } catch (err) {
      if (err.message === "unauthorized") {
        showAuthError("Invalid passcode. Please try again.");
      } else {
        showAuthError("Couldn’t verify passcode right now. Please try again.");
      }
    } finally {
      btn.disabled = false;
    }
  });

  document.querySelector(".skip-link").addEventListener("click", (e) => {
    e.preventDefault();
    $("dashboard-main").focus();
  });

  $("rail-toggle").addEventListener("click", (event) => {
    const collapsed = $("app-shell").classList.toggle("rail-collapsed");
    const button = event.currentTarget;
    button.setAttribute("aria-expanded", String(!collapsed));
    button.title = collapsed ? "Expand sidebar" : "Collapse sidebar";
    button.setAttribute("aria-label", button.title);
  });

  $("nav-tabs").addEventListener("click", (e) => {
    const btn = e.target.closest("[data-view]");
    if (btn && !e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) {
      e.preventDefault();
      navigateTo(btn.dataset.view);
    }
  });

  function navigateTo(name) {
    if (location.hash !== "#" + name) location.hash = name;
    showView(name);
    window.scrollTo(0, 0);
  }
  window.addEventListener("hashchange", () => {
    if (!$("app-shell").classList.contains("hidden")) showView(routeFromHash());
  });

  $("inspect-today-btn").addEventListener("click", () => {
    if (!state.dashboard) return;
    const g = getGoals(state.dashboard);
    openDayDrawer(localDayKey(nowDate(), g.tz));
  });

  $("refresh-btn").addEventListener("click", () => {
    if (state.demo) {
      loadDemo().catch((err) => showBanner(err.message || "Sample data failed to load."));
      return;
    }
    loadAndShowApp();
  });

  $("signout-btn").addEventListener("click", () => {
    if (state.auth?.mode === "account" && state.auth.access_token) {
      authPost({ action: "signout" }, state.auth.access_token).catch(() => {});
    }
    ++loadGeneration;
    const url = new URL(location.href);
    url.searchParams.delete("demo");
    history.replaceState(null, "", url.pathname + url.search + url.hash);
    clearSession();
    $("app-shell").classList.add("hidden");
    $("auth-screen").classList.remove("hidden");
  });

  // Drawer & Lightbox controls
  $("drawer-close").addEventListener("click", closeDayDrawer);
  $("drawer-backdrop").addEventListener("click", closeDayDrawer);
  $("drawer-prev").addEventListener("click", () => state.drawerDay && openDayDrawer(shiftDay(state.drawerDay, -1)));
  $("drawer-next").addEventListener("click", () => state.drawerDay && openDayDrawer(shiftDay(state.drawerDay, 1)));
  $("drawer-date-input").addEventListener("change", (e) => e.target.value && openDayDrawer(e.target.value));

  let photoOpener;
  function closePhoto() {
    $("lightbox").classList.add("hidden");
    $("lightbox-img").removeAttribute("src");
    $("lightbox-caption").textContent = "";
    $("app-shell").inert = false;
    photoOpener?.focus();
    photoOpener = null;
  }
  $("lightbox-close").addEventListener("click", closePhoto);
  $("lightbox").addEventListener("click", (e) => {
    if (e.target.id === "lightbox") closePhoto();
  });
  document.addEventListener("keydown", (e) => {
    if (["Enter", " "].includes(e.key) && e.target.matches('[data-jump-view][role="button"], [data-photo-url], tr[data-inspect-day]')) {
      e.preventDefault();
      e.target.click();
    }
    if (e.key === "Escape") {
      if (!$("lightbox").classList.contains("hidden")) closePhoto();
      else if (state.drawerDay) closeDayDrawer();
    }
  });

  // Delegated UI clicks
  document.addEventListener("click", (e) => {
    if (!state.dashboard) return;

    if (e.target.closest("[data-retry-view]")) {
      $("view-" + state.activeView).replaceChildren();
      showView(state.activeView);
      return;
    }
    const jump = e.target.closest("[data-jump-view]");
    if (jump) {
      navigateTo(jump.dataset.jumpView);
      return;
    }

    const inspectRow = e.target.closest("[data-inspect-day]");
    if (inspectRow) {
      openDayDrawer(inspectRow.dataset.inspectDay);
      return;
    }

    const photoCard = e.target.closest("[data-photo-url]");
    if (photoCard) {
      photoOpener = photoCard;
      $("app-shell").inert = true;
      $("lightbox-img").src = photoCard.dataset.photoUrl;
      $("lightbox-caption").textContent = photoCard.dataset.photoCaption || "";
      $("lightbox").classList.remove("hidden");
      $("lightbox-close").focus();
      return;
    }

    const wBtn = e.target.closest("[data-weight-range]");
    if (wBtn) {
      state.weightRange = Number(wBtn.dataset.weightRange);
      rerenderSection(renderWeight);
      return;
    }

    const nBtn = e.target.closest("[data-nutrition-range]");
    if (nBtn) {
      state.nutritionRange = Number(nBtn.dataset.nutritionRange);
      rerenderSection(renderNutrition);
      return;
    }

    const hBtn = e.target.closest("[data-health-range]");
    if (hBtn) {
      state.healthRange = Number(hBtn.dataset.healthRange);
      rerenderSection(renderHealth);
      return;
    }

    const cBtn = e.target.closest("[data-compare-range]");
    if (cBtn) {
      state.compareRange = Number(cBtn.dataset.compareRange);
      rerenderSection(renderDeepDive);
      return;
    }

    const stallBtn = e.target.closest("[data-stall-range]");
    if (stallBtn) {
      state.stallRange = Number(stallBtn.dataset.stallRange);
      rerenderSection(renderOverview);
      return;
    }

    const exp = e.target.closest("[data-export]");
    if (exp) downloadCSV(exp.dataset.export, state.dashboard);
  });

  document.addEventListener("change", (e) => {
    if (!state.dashboard) return;
    if (e.target.id === "meal-day-select") {
      state.selectedMealDay = e.target.value;
      state.mealSearch = "";
      $("meal-search").value = "";
      updateNutritionResults(state.dashboard);
    } else if (e.target.id === "compare-preset") {
      if (e.target.value) {
        const [left, right] = e.target.value.split("/");
        setComparison(left, right);
      } else {
        $("compare-a").focus();
      }
    } else if (e.target.id === "compare-a" || e.target.id === "compare-b") {
      setComparison($("compare-a").value, $("compare-b").value);
    } else if (e.target.id === "workout-activity-select") {
      state.workoutActivity = e.target.value;
      updateWorkoutResults(state.dashboard);
    }
  });

  document.addEventListener("input", (e) => {
    if (!state.dashboard) return;
    if (e.target.id === "meal-search") {
      state.mealSearch = e.target.value;
      updateNutritionResults(state.dashboard);
    } else if (e.target.id === "workout-search") {
      state.workoutSearch = e.target.value;
      updateWorkoutResults(state.dashboard);
    } else if (e.target.id === "weight-search") {
      state.weightSearch = e.target.value;
      updateWeightResults(state.dashboard);
    }
  });

  if (compactCharts.addEventListener) compactCharts.addEventListener("change", renderAll);
  else compactCharts.addListener(renderAll);

  async function loadDemo() {
    const res = await fetch("./fixtures/sample-dashboard.json");
    if (!res.ok) throw new Error("Sample data failed to load.");
    const data = await res.json();
    ++loadGeneration;
    state.demo = true;
    state.auth = { mode: "demo" };
    state.dashboard = data;
    state.dashboardEtag = null;
    $("auth-screen").classList.add("hidden");
    $("app-shell").classList.remove("hidden");
    $("inspect-today-btn").disabled = false;
    $("refresh-btn").disabled = false;
    showBanner("Sample data in this browser. This is not your log, and nothing is saved.");
    state.activeView = routeFromHash();
    renderAll();
  }

  $("demo-btn").addEventListener("click", () => {
    const url = new URL(location.href);
    url.searchParams.set("demo", "1");
    history.replaceState(null, "", url.pathname + url.search + url.hash);
    loadDemo().catch((err) => showAuthError(err.message || "Sample data failed to load."));
  });

  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("./sw.js").catch(() => {});
  }

  // Boot
  const existing = loadSession();
  if (new URLSearchParams(location.search).has("demo")) {
    loadDemo().catch((err) => showAuthError(err.message || "Sample data failed to load."));
  } else if (existing) {
    state.auth = existing;
    loadAndShowApp();
  }
})();
