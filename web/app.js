(() => {
  const SUPABASE_FUNCTIONS = "https://qnbshmenmurdaogslmrj.supabase.co/functions/v1";
  const AUTH_URL = `${SUPABASE_FUNCTIONS}/log-auth`;
  const DASHBOARD_URL = `${SUPABASE_FUNCTIONS}/log-dashboard`;
  const STORAGE_KEY = "health_log_web_session_v1";

  const state = {
    auth: null, // { mode: 'account', access_token, refresh_token, expires_at, email } | { mode: 'passcode', passcode }
    dashboard: null,
    activeView: "overview",
    weightRange: 90,
    healthRange: 30,
    nutritionRange: 30,
    selectedMealDay: null,
  };

  // DOM helpers
  const $ = (id) => document.getElementById(id);
  const esc = (s) =>
    String(s ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");

  const num = (v) => {
    const n = Number(v);
    return Number.isFinite(n) ? n : null;
  };
  const fmt = (v, digits = 0) => {
    const n = num(v);
    return n === null ? "—" : n.toLocaleString(undefined, { minimumFractionDigits: digits, maximumFractionDigits: digits });
  };

  function localDayKey(date = new Date(), tz = "America/Chicago") {
    try {
      return new Intl.DateTimeFormat("en-CA", {
        timeZone: tz,
        year: "numeric",
        month: "2-digit",
        day: "2-digit",
      }).format(date);
    } catch {
      return date.toISOString().slice(0, 10);
    }
  }

  function formatShortDate(dayStr) {
    if (!dayStr) return "—";
    const [y, m, d] = String(dayStr).slice(0, 10).split("-").map(Number);
    if (!y || !m || !d) return dayStr;
    return new Date(y, m - 1, d).toLocaleDateString(undefined, { month: "short", day: "numeric" });
  }

  function formatDateTime(iso, tz = "America/Chicago") {
    if (!iso) return "—";
    const dt = new Date(iso);
    if (Number.isNaN(dt.getTime())) return iso;
    return dt.toLocaleString(undefined, {
      timeZone: tz,
      month: "short",
      day: "numeric",
      hour: "numeric",
      minute: "2-digit",
    });
  }

  function greetingText(name) {
    const hour = new Date().getHours();
    let part = "Good evening";
    if (hour >= 5 && hour < 12) part = "Good morning";
    else if (hour >= 12 && hour < 17) part = "Good afternoon";
    const first = String(name || "").trim().split(/\s+/)[0];
    return first ? `${part}, ${first}` : part;
  }

  // Session persistence
  function saveSession(auth, remember) {
    sessionStorage.removeItem(STORAGE_KEY);
    localStorage.removeItem(STORAGE_KEY);
    const store = remember ? localStorage : sessionStorage;
    store.setItem(STORAGE_KEY, JSON.stringify({ ...auth, remember: !!remember }));
  }

  function loadSession() {
    for (const store of [sessionStorage, localStorage]) {
      const raw = store.getItem(STORAGE_KEY);
      if (!raw) continue;
      try {
        const parsed = JSON.parse(raw);
        if (parsed && (parsed.mode === "account" || parsed.mode === "passcode")) return parsed;
      } catch {
        store.removeItem(STORAGE_KEY);
      }
    }
    return null;
  }

  function clearSession() {
    sessionStorage.removeItem(STORAGE_KEY);
    localStorage.removeItem(STORAGE_KEY);
    state.auth = null;
    state.dashboard = null;
  }

  // Auth API
  async function authPost(payload, bearer) {
    const headers = { "Content-Type": "application/json" };
    if (bearer) headers.Authorization = `Bearer ${bearer}`;
    const res = await fetch(AUTH_URL, {
      method: "POST",
      headers,
      body: JSON.stringify(payload),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok || data.ok === false) {
      throw new Error(data.message || data.error || `Sign-in failed (${res.status})`);
    }
    return data;
  }

  async function refreshAccountIfNeeded() {
    if (!state.auth || state.auth.mode !== "account") return;
    const nowSec = Math.floor(Date.now() / 1000);
    if (state.auth.expires_at && state.auth.expires_at - nowSec > 90) return;
    if (!state.auth.refresh_token) return;
    const data = await authPost({ action: "refresh", refresh_token: state.auth.refresh_token });
    state.auth = {
      mode: "account",
      access_token: data.access_token,
      refresh_token: data.refresh_token || state.auth.refresh_token,
      expires_at: data.expires_at,
      email: data.user?.email || state.auth.email,
      remember: state.auth.remember,
    };
    saveSession(state.auth, state.auth.remember);
  }

  async function fetchDashboard() {
    await refreshAccountIfNeeded();
    const headers = {};
    if (state.auth.mode === "account") {
      headers.Authorization = `Bearer ${state.auth.access_token}`;
    } else {
      headers["x-log-passcode"] = state.auth.passcode;
    }
    const res = await fetch(DASHBOARD_URL, { method: "GET", headers });
    if (res.status === 401) {
      throw new Error("unauthorized");
    }
    if (!res.ok) {
      throw new Error(`Dashboard request failed (${res.status})`);
    }
    return await res.json();
  }

  // Analytics helpers
  function getGoals(d) {
    const goals = Array.isArray(d.goals) ? d.goals : [];
    const active = (kind) => goals.find((g) => g.kind === kind && g.status === "active") || goals.find((g) => g.kind === kind);
    return {
      calories: num(active("calories")?.target) ?? 1900,
      protein: num(active("protein")?.target) ?? 185,
      weight: num(active("weight")?.target) ?? num(d.profile?.goal_weight_lb) ?? 235,
      startWeight: num(d.profile?.start_weight_lb) ?? num(d.weights?.[0]?.weight_lb) ?? 271.8,
      heightIn: num(d.profile?.height_in),
      tz: d.profile?.time_zone || "America/Chicago",
    };
  }

  function computeEMA(values, alpha = 0.25) {
    const out = [];
    let ema = null;
    for (const v of values) {
      if (v === null) {
        out.push(ema);
        continue;
      }
      ema = ema === null ? v : alpha * v + (1 - alpha) * ema;
      out.push(ema);
    }
    return out;
  }

  function estimateGlp1Mg(doses, protocol, atMs = Date.now()) {
    const halfLifeByCompound = new Map();
    for (const p of protocol || []) {
      const hl = num(p.half_life_hours);
      if (p.compound && hl && hl > 0) halfLifeByCompound.set(String(p.compound).toLowerCase(), hl);
    }
    let total = 0;
    for (const dose of doses || []) {
      if (dose.skipped) continue;
      const mg = num(dose.dose_mg);
      const t = new Date(dose.taken_at).getTime();
      if (!mg || Number.isNaN(t) || t > atMs) continue;
      const hours = (atMs - t) / 3600000;
      const key = String(dose.compound || "").toLowerCase();
      const halfLife = halfLifeByCompound.get(key) || (key.includes("retatrutide") ? 144 : 120);
      total += mg * Math.pow(0.5, hours / halfLife);
    }
    return total;
  }

  function latestMetric(healthMetrics, key) {
    const pts = healthMetrics?.[key];
    if (!Array.isArray(pts) || !pts.length) return null;
    const last = pts[pts.length - 1];
    return { day: last[0], value: num(last[1]) };
  }

  function filterByDays(items, getDay, days) {
    if (!days || days >= 9999) return items;
    const cutoff = new Date(Date.now() - days * 86400000).toISOString().slice(0, 10);
    return items.filter((item) => String(getDay(item) || "").slice(0, 10) >= cutoff);
  }

  // SVG Chart Builders
  function buildLineChart({ series, labels, height = 220, refLines = [], yUnit = "" }) {
    const width = 680;
    const pad = { top: 18, right: 16, bottom: 28, left: 46 };
    const innerW = width - pad.left - pad.right;
    const innerH = height - pad.top - pad.bottom;

    const allVals = [];
    for (const s of series) {
      for (const v of s.values) if (v !== null && Number.isFinite(v)) allVals.push(v);
    }
    for (const r of refLines) if (r.value !== null && Number.isFinite(r.value)) allVals.push(r.value);

    if (!allVals.length || !labels.length) {
      return `<div class="empty-state">Not enough data points for this range yet.</div>`;
    }

    let minY = Math.min(...allVals);
    let maxY = Math.max(...allVals);
    if (minY === maxY) {
      minY -= 1;
      maxY += 1;
    } else {
      const margin = (maxY - minY) * 0.1;
      minY -= margin;
      maxY += margin;
    }

    const xAt = (i) => pad.left + (labels.length === 1 ? innerW / 2 : (i / (labels.length - 1)) * innerW);
    const yAt = (v) => pad.top + ((maxY - v) / (maxY - minY)) * innerH;

    let gridSvg = "";
    for (let g = 0; g <= 4; g++) {
      const y = pad.top + (g / 4) * innerH;
      const val = maxY - (g / 4) * (maxY - minY);
      gridSvg += `<line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="rgba(255,255,255,0.07)" stroke-width="1"/>`;
      gridSvg += `<text x="${pad.left - 8}" y="${(y + 4).toFixed(1)}" text-anchor="end" fill="#909bad" font-size="11">${fmt(val, Math.abs(maxY - minY) < 10 ? 1 : 0)}${esc(yUnit)}</text>`;
    }

    let refSvg = "";
    for (const r of refLines) {
      if (r.value === null || !Number.isFinite(r.value)) continue;
      const y = yAt(r.value);
      refSvg += `<line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="${r.color || "#34d399"}" stroke-width="1.2" stroke-dasharray="5 5" opacity="0.8"/>`;
      if (r.label) {
        refSvg += `<text x="${width - pad.right - 4}" y="${(y - 5).toFixed(1)}" text-anchor="end" fill="${r.color || "#34d399"}" font-size="11">${esc(r.label)}</text>`;
      }
    }

    let seriesSvg = "";
    for (const s of series) {
      const pts = [];
      s.values.forEach((v, i) => {
        if (v !== null && Number.isFinite(v)) pts.push([xAt(i), yAt(v), v, labels[i]]);
      });
      if (!pts.length) continue;
      if (s.type === "dots") {
        seriesSvg += pts
          .map(([x, y, v, lbl]) => `<circle cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="2.8" fill="${s.color}" opacity="0.55"><title>${esc(lbl)}: ${fmt(v, 1)}${esc(yUnit)}</title></circle>`)
          .join("");
      } else {
        const dPath = pts.map(([x, y], idx) => `${idx === 0 ? "M" : "L"}${x.toFixed(1)},${y.toFixed(1)}`).join(" ");
        if (s.fill) {
          const areaPath = `${dPath} L${pts[pts.length - 1][0].toFixed(1)},${(pad.top + innerH).toFixed(1)} L${pts[0][0].toFixed(1)},${(pad.top + innerH).toFixed(1)} Z`;
          seriesSvg += `<path d="${areaPath}" fill="${s.color}" opacity="0.12"/>`;
        }
        seriesSvg += `<path d="${dPath}" fill="none" stroke="${s.color}" stroke-width="${s.width || 2.2}" stroke-linecap="round" stroke-linejoin="round"/>`;
        if (pts.length <= 45) {
          seriesSvg += pts
            .map(([x, y, v, lbl]) => `<circle cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="3" fill="${s.color}"><title>${esc(lbl)}: ${fmt(v, 1)}${esc(yUnit)}</title></circle>`)
            .join("");
        }
      }
    }

    const tickIdx = Array.from(new Set([0, Math.floor(labels.length / 2), labels.length - 1]));
    const xLabelsSvg = tickIdx
      .map((i) => `<text x="${xAt(i).toFixed(1)}" y="${height - 6}" text-anchor="${i === 0 ? "start" : i === labels.length - 1 ? "end" : "middle"}" fill="#909bad" font-size="11">${esc(formatShortDate(labels[i]))}</text>`)
      .join("");

    const legend = series
      .map((s) => `<span class="legend-item"><span class="legend-swatch" style="background:${s.color}"></span>${esc(s.name)}</span>`)
      .join("");

    return `
      <div class="chart-wrap">
        <svg class="chart-svg" viewBox="0 0 ${width} ${height}" role="img">
          ${gridSvg}
          ${refSvg}
          ${seriesSvg}
          ${xLabelsSvg}
        </svg>
        <div class="chart-legend">${legend}</div>
      </div>
    `;
  }

  function buildBarChart({ items, target = null, color = "#4d94ff", overColor = "#fbbf24", height = 210, unit = "" }) {
    const width = 680;
    const pad = { top: 18, right: 16, bottom: 28, left: 48 };
    const innerW = width - pad.left - pad.right;
    const innerH = height - pad.top - pad.bottom;

    if (!items.length) return `<div class="empty-state">No logged entries in this range.</div>`;

    const maxVal = Math.max(...items.map((x) => x.value || 0), target || 0, 1) * 1.12;
    const step = innerW / items.length;
    const barW = Math.max(4, Math.min(26, step * 0.68));
    const yAt = (v) => pad.top + ((maxVal - v) / maxVal) * innerH;

    let gridSvg = "";
    for (let g = 0; g <= 3; g++) {
      const y = pad.top + (g / 3) * innerH;
      const val = maxVal * (1 - g / 3);
      gridSvg += `<line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="rgba(255,255,255,0.07)"/>`;
      gridSvg += `<text x="${pad.left - 8}" y="${(y + 4).toFixed(1)}" text-anchor="end" fill="#909bad" font-size="11">${fmt(val)}</text>`;
    }

    let barsSvg = items
      .map((item, i) => {
        const x = pad.left + i * step + (step - barW) / 2;
        const y = yAt(item.value);
        const h = Math.max(1, pad.top + innerH - y);
        const fill = target && item.value > target ? overColor : color;
        return `<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${barW.toFixed(1)}" height="${h.toFixed(1)}" rx="3" fill="${fill}" opacity="0.88"><title>${esc(item.label)}: ${fmt(item.value)}${esc(unit)}</title></rect>`;
      })
      .join("");

    let refSvg = "";
    if (target) {
      const y = yAt(target);
      refSvg = `
        <line x1="${pad.left}" y1="${y.toFixed(1)}" x2="${width - pad.right}" y2="${y.toFixed(1)}" stroke="#34d399" stroke-width="1.3" stroke-dasharray="5 5"/>
        <text x="${width - pad.right - 4}" y="${(y - 5).toFixed(1)}" text-anchor="end" fill="#34d399" font-size="11">Target ${fmt(target)}${esc(unit)}</text>
      `;
    }

    const tickIdx = Array.from(new Set([0, Math.floor(items.length / 2), items.length - 1]));
    const xLabels = tickIdx
      .map((i) => {
        const x = pad.left + i * step + step / 2;
        return `<text x="${x.toFixed(1)}" y="${height - 6}" text-anchor="${i === 0 ? "start" : i === items.length - 1 ? "end" : "middle"}" fill="#909bad" font-size="11">${esc(formatShortDate(items[i].label))}</text>`;
      })
      .join("");

    return `
      <div class="chart-wrap">
        <svg class="chart-svg" viewBox="0 0 ${width} ${height}" role="img">
          ${gridSvg}
          ${barsSvg}
          ${refSvg}
          ${xLabels}
        </svg>
      </div>
    `;
  }

  // View Renderers
  function renderOverview(d) {
    const g = getGoals(d);
    const todayKey = localDayKey(new Date(), g.tz);
    const weights = d.weights || [];
    const latestW = weights[weights.length - 1];
    const currentWeight = num(latestW?.weight_lb);
    const lostLb = currentWeight !== null ? g.startWeight - currentWeight : null;
    const totalToLose = Math.max(0.1, g.startWeight - g.weight);
    const pctGoal = lostLb !== null ? Math.max(0, Math.min(100, (lostLb / totalToLose) * 100)) : 0;

    const todayTotals = (d.daily_totals || []).find((r) => String(r.date).slice(0, 10) === todayKey) || {};
    const todayCal = num(todayTotals.calories) ?? 0;
    const todayPro = num(todayTotals.protein_g) ?? 0;

    const healthRows = d.daily_health || [];
    const latestHealth = healthRows[healthRows.length - 1] || {};
    const latestSleep = [...healthRows].reverse().find((r) => num(r.sleep_hours) !== null);
    const latestHrv = [...healthRows].reverse().find((r) => num(r.hrv_ms) !== null);

    const estMg = estimateGlp1Mg(d.doses, d.protocol);
    const nextPlan = (d.dose_plan || []).find((p) => String(p.planned_on).slice(0, 10) >= todayKey);

    const whoopHr = latestMetric(d.health_metrics, "whoop_hr_bpm");
    const whoopHrv = latestMetric(d.health_metrics, "whoop_hrv_rmssd_ms");
    const whoopStress = latestMetric(d.health_metrics, "whoop_stress");
    const whoopBat = latestMetric(d.health_metrics, "whoop_battery_pct");

    const ml = d.ml_prediction;
    const riskProb = num(ml?.sleep_crash_prob);
    const riskLevel = String(ml?.sleep_crash_level || "").toLowerCase();
    const riskPillClass = riskLevel === "high" ? "rose" : riskLevel === "moderate" ? "amber" : "green";

    const recentWeights = filterByDays(weights, (w) => w.measured_at, 60);
    const wVals = recentWeights.map((w) => num(w.weight_lb));
    const wLabels = recentWeights.map((w) => String(w.measured_at).slice(0, 10));
    const wEma = computeEMA(wVals, 0.25);

    const recentFood = (d.daily_totals || []).slice(-14);

    $("view-overview").innerHTML = `
      <div class="stack">
        <div class="grid grid-4">
          <div class="card">
            <div class="card-title">Current Weight</div>
            <div class="kpi-value">${fmt(currentWeight, 1)}<span class="kpi-unit">lb</span></div>
            <div class="kpi-sub">${lostLb !== null ? `${lostLb >= 0 ? "↓" : "↑"} ${fmt(Math.abs(lostLb), 1)} lb from ${fmt(g.startWeight, 1)} lb` : "No weigh-ins yet"}</div>
            <div class="progress-track"><div class="progress-fill" style="width:${pctGoal.toFixed(1)}%"></div></div>
            <div class="kpi-sub">${fmt(pctGoal, 0)}% to ${fmt(g.weight, 0)} lb goal</div>
          </div>

          <div class="card">
            <div class="card-title">Today's Nutrition</div>
            <div class="kpi-value">${fmt(todayCal)}<span class="kpi-unit">/ ${fmt(g.calories)} kcal</span></div>
            <div class="progress-track"><div class="progress-fill ${todayCal > g.calories ? "amber" : "green"}" style="width:${Math.min(100, (todayCal / g.calories) * 100).toFixed(1)}%"></div></div>
            <div class="kpi-sub">Protein: <strong>${fmt(todayPro)}g</strong> / ${fmt(g.protein)}g (${Math.round((todayPro / g.protein) * 100)}%)</div>
          </div>

          <div class="card">
            <div class="card-title">Sleep &amp; Recovery</div>
            <div class="kpi-value">${fmt(latestSleep?.sleep_hours, 1)}<span class="kpi-unit">h</span></div>
            <div class="kpi-sub">HRV: <strong>${fmt(latestHrv?.hrv_ms, 0)} ms</strong> · RHR: <strong>${fmt(latestHealth?.resting_hr, 0)} bpm</strong></div>
            <div class="kpi-sub" style="margin-top:6px">Steps (${formatShortDate(latestHealth.day)}): ${fmt(latestHealth.steps)}</div>
          </div>

          <div class="card">
            <div class="card-title">Active GLP-1 Level</div>
            <div class="kpi-value">${fmt(estMg, 2)}<span class="kpi-unit">mg</span></div>
            <div class="kpi-sub">${nextPlan ? `Next: ${esc(nextPlan.compound)} ${fmt(nextPlan.dose_mg, 1)} mg on ${formatShortDate(nextPlan.planned_on)}` : "No upcoming dose scheduled"}</div>
            <div class="kpi-sub" style="margin-top:6px">${(d.doses || []).filter((x) => !x.skipped).length} doses logged</div>
          </div>
        </div>

        ${(whoopHr || whoopHrv || whoopStress) ? `
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">WHOOP 5.0 Signals</h2>
              <span class="pill violet">Latest sync ${formatShortDate(whoopHr?.day || whoopHrv?.day)}</span>
            </div>
            <div class="metric-chip-grid">
              <div class="metric-chip"><div class="metric-chip-label">Live / Recent HR</div><div class="metric-chip-val">${fmt(whoopHr?.value)} bpm</div></div>
              <div class="metric-chip"><div class="metric-chip-label">HRV (RMSSD)</div><div class="metric-chip-val">${fmt(whoopHrv?.value, 1)} ms</div></div>
              <div class="metric-chip"><div class="metric-chip-label">Stress</div><div class="metric-chip-val">${fmt(whoopStress?.value, 2)}</div></div>
              <div class="metric-chip"><div class="metric-chip-label">Band Battery</div><div class="metric-chip-val">${fmt(whoopBat?.value)}%</div></div>
            </div>
          </div>
        ` : ""}

        ${ml ? `
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Tomorrow's ML Forecast</h2>
              <span class="pill ${riskPillClass}">${riskProb !== null ? `${Math.round(riskProb * 100)}%` : "—"} ${esc(ml.sleep_crash_level || "Forecast")} (Sleep &lt; 5.5h)</span>
            </div>
            <div class="grid grid-2">
              <div>
                <div class="kpi-sub" style="margin-bottom:8px">
                  Predicted HRV: <strong>${fmt(ml.predicted_hrv_ms, 0)} ms</strong> (28d baseline ${fmt(ml.hrv_baseline_28d, 0)} ms)
                </div>
                <div class="card-title" style="margin:12px 0 6px">Today's Drivers</div>
                ${(Array.isArray(ml.drivers) ? ml.drivers : []).map((dr) => `
                  <div class="list-item">
                    <span>${esc(typeof dr === "string" ? dr : dr.label || dr.feature || JSON.stringify(dr))}</span>
                    ${dr?.direction ? `<span class="pill">${esc(dr.direction)}</span>` : ""}
                  </div>
                `).join("") || `<div class="muted">No drivers listed.</div>`}
              </div>
              <div>
                <div class="card-title" style="margin-bottom:6px">Verified Personal Patterns</div>
                ${(Array.isArray(ml.patterns) ? ml.patterns : []).map((pt) => `
                  <div class="list-item">
                    <span>${esc(pt.summary || pt.label || `${pt.x} → ${pt.y}`)}</span>
                    ${pt.r !== undefined ? `<span class="pill blue">r = ${fmt(pt.r, 2)}</span>` : ""}
                  </div>
                `).join("") || `<div class="muted">No verified patterns yet.</div>`}
              </div>
            </div>
          </div>
        ` : ""}

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Weight Trend (Last 60 Days)</h2>
              <span class="pill blue">${recentWeights.length} weigh-ins</span>
            </div>
            ${buildLineChart({
              labels: wLabels,
              series: [
                { name: "Scale", values: wVals, color: "#4d94ff", type: "dots" },
                { name: "Smoothed trend", values: wEma, color: "#38bdf8", fill: true },
              ],
              refLines: [{ value: g.weight, label: `Goal ${fmt(g.weight)} lb`, color: "#34d399" }],
              yUnit: " lb",
            })}
          </div>

          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Calories (Last 14 Logged Days)</h2>
              <span class="pill green">Target ${fmt(g.calories)} kcal</span>
            </div>
            ${buildBarChart({
              items: recentFood.map((r) => ({ label: String(r.date).slice(0, 10), value: num(r.calories) ?? 0 })),
              target: g.calories,
              color: "#4d94ff",
              overColor: "#fbbf24",
              unit: " kcal",
            })}
          </div>
        </div>
      </div>
    `;
  }

  function renderWeight(d) {
    const g = getGoals(d);
    const weights = d.weights || [];
    const filtered = filterByDays(weights, (w) => w.measured_at, state.weightRange);
    const vals = filtered.map((w) => num(w.weight_lb));
    const labels = filtered.map((w) => String(w.measured_at).slice(0, 10));
    const ema = computeEMA(vals, 0.25);

    const bfRows = filterByDays((d.measurements || []).filter((m) => m.metric === "body_fat_pct"), (m) => m.measured_at, state.weightRange);
    const lmRows = filterByDays((d.measurements || []).filter((m) => m.metric === "lean_mass_lb"), (m) => m.measured_at, state.weightRange);
    const latestBf = bfRows[bfRows.length - 1];
    const latestLm = lmRows[lmRows.length - 1];

    const currentW = num(weights[weights.length - 1]?.weight_lb);
    const nextMilestone = currentW !== null ? Math.floor((currentW - 0.01) / 5) * 5 : null;
    const bmi = currentW && g.heightIn ? (currentW / (g.heightIn * g.heightIn)) * 703 : null;

    $("view-weight").innerHTML = `
      <div class="stack">
        <div class="grid grid-4">
          <div class="card"><div class="card-title">Latest Weight</div><div class="kpi-value">${fmt(currentW, 1)}<span class="kpi-unit">lb</span></div><div class="kpi-sub">${formatDateTime(weights[weights.length - 1]?.measured_at, g.tz)}</div></div>
          <div class="card"><div class="card-title">Next 5-lb Milestone</div><div class="kpi-value">${fmt(nextMilestone, 0)}<span class="kpi-unit">lb</span></div><div class="kpi-sub">${currentW && nextMilestone ? `${fmt(currentW - nextMilestone, 1)} lb to go` : "—"}</div></div>
          <div class="card"><div class="card-title">Body Fat</div><div class="kpi-value">${fmt(latestBf?.value, 1)}<span class="kpi-unit">%</span></div><div class="kpi-sub">Lean mass: ${fmt(latestLm?.value, 1)} lb</div></div>
          <div class="card"><div class="card-title">BMI</div><div class="kpi-value">${fmt(bmi, 1)}</div><div class="kpi-sub">Goal: ${fmt(g.weight, 0)} lb</div></div>
        </div>

        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Weight History &amp; Trend</h2>
            <div class="seg-group" data-range-group="weight">
              ${[30, 90, 365, 9999].map((days) => `<button type="button" class="seg-btn ${state.weightRange === days ? "active" : ""}" data-weight-range="${days}">${days === 9999 ? "All" : days === 365 ? "1Y" : `${days}D`}</button>`).join("")}
            </div>
          </div>
          ${buildLineChart({
            labels,
            height: 250,
            series: [
              { name: "Weigh-ins", values: vals, color: "#4d94ff", type: "dots" },
              { name: "Smoothed EMA", values: ema, color: "#38bdf8", fill: true },
            ],
            refLines: [{ value: g.weight, label: `Goal ${fmt(g.weight)} lb`, color: "#34d399" }],
            yUnit: " lb",
          })}
        </div>

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header"><h2 class="card-title">Body Fat %</h2><span class="pill">${bfRows.length} pts</span></div>
            ${buildLineChart({
              labels: bfRows.map((r) => String(r.measured_at).slice(0, 10)),
              series: [{ name: "Body Fat %", values: bfRows.map((r) => num(r.value)), color: "#fbbf24", fill: true }],
              yUnit: "%",
            })}
          </div>
          <div class="card">
            <div class="card-header"><h2 class="card-title">Lean Mass (lb)</h2><span class="pill">${lmRows.length} pts</span></div>
            ${buildLineChart({
              labels: lmRows.map((r) => String(r.measured_at).slice(0, 10)),
              series: [{ name: "Lean Mass", values: lmRows.map((r) => num(r.value)), color: "#34d399", fill: true }],
              yUnit: " lb",
            })}
          </div>
        </div>

        <div class="card">
          <div class="card-header"><h2 class="card-title">Recent Weigh-ins</h2><span class="pill">${weights.length} total</span></div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Date</th><th class="num">Weight</th><th>Notes</th></tr></thead>
              <tbody>
                ${[...weights].reverse().slice(0, 25).map((w) => `
                  <tr>
                    <td>${esc(formatDateTime(w.measured_at, g.tz))}</td>
                    <td class="num"><strong>${fmt(w.weight_lb, 1)} lb</strong></td>
                    <td class="muted">${esc(w.notes || "—")}</td>
                  </tr>
                `).join("")}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    `;
  }

  function renderNutrition(d) {
    const g = getGoals(d);
    const totals = d.daily_totals || [];
    const filteredTotals = filterByDays(totals, (r) => r.date, state.nutritionRange);
    const avgCal = filteredTotals.length ? filteredTotals.reduce((a, b) => a + (num(b.calories) || 0), 0) / filteredTotals.length : null;
    const avgPro = filteredTotals.length ? filteredTotals.reduce((a, b) => a + (num(b.protein_g) || 0), 0) / filteredTotals.length : null;
    const proHitDays = filteredTotals.filter((r) => (num(r.protein_g) || 0) >= g.protein).length;

    const mealDays = Array.from(new Set((d.meals || []).map((m) => localDayKey(new Date(m.eaten_at), g.tz)))).sort().reverse();
    if (!state.selectedMealDay || !mealDays.includes(state.selectedMealDay)) {
      state.selectedMealDay = mealDays[0] || localDayKey(new Date(), g.tz);
    }
    const dayMeals = (d.meals || []).filter((m) => localDayKey(new Date(m.eaten_at), g.tz) === state.selectedMealDay);
    const daySum = dayMeals.reduce(
      (acc, m) => ({
        cal: acc.cal + (num(m.calories) || 0),
        pro: acc.pro + (num(m.protein_g) || 0),
        carb: acc.carb + (num(m.carbs_g) || 0),
        fat: acc.fat + (num(m.fat_g) || 0),
        fib: acc.fib + (num(m.fiber_g) || 0),
      }),
      { cal: 0, pro: 0, carb: 0, fat: 0, fib: 0 }
    );

    $("view-nutrition").innerHTML = `
      <div class="stack">
        <div class="grid grid-4">
          <div class="card"><div class="card-title">Daily Calorie Target</div><div class="kpi-value">${fmt(g.calories)}<span class="kpi-unit">kcal</span></div><div class="kpi-sub">Avg (${state.nutritionRange}D): ${fmt(avgCal)} kcal</div></div>
          <div class="card"><div class="card-title">Daily Protein Floor</div><div class="kpi-value">${fmt(g.protein)}<span class="kpi-unit">g</span></div><div class="kpi-sub">Avg (${state.nutritionRange}D): ${fmt(avgPro)} g</div></div>
          <div class="card"><div class="card-title">Protein Floor Hits</div><div class="kpi-value">${proHitDays}<span class="kpi-unit">/ ${filteredTotals.length} d</span></div><div class="kpi-sub">${filteredTotals.length ? Math.round((proHitDays / filteredTotals.length) * 100) : 0}% hit rate</div></div>
          <div class="card"><div class="card-title">Logged Days</div><div class="kpi-value">${totals.length}</div><div class="kpi-sub">${(d.meals || []).length} total meals logged</div></div>
        </div>

        <div class="grid grid-2">
          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Daily Calories vs. Target</h2>
              <div class="seg-group">
                ${[14, 30, 90].map((days) => `<button type="button" class="seg-btn ${state.nutritionRange === days ? "active" : ""}" data-nutrition-range="${days}">${days}D</button>`).join("")}
              </div>
            </div>
            ${buildBarChart({
              items: filteredTotals.map((r) => ({ label: String(r.date).slice(0, 10), value: num(r.calories) ?? 0 })),
              target: g.calories,
              color: "#4d94ff",
              overColor: "#fbbf24",
              unit: " kcal",
            })}
          </div>

          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Daily Protein vs. Floor</h2>
              <span class="pill green">${fmt(g.protein)} g floor</span>
            </div>
            ${buildBarChart({
              items: filteredTotals.map((r) => ({ label: String(r.date).slice(0, 10), value: num(r.protein_g) ?? 0 })),
              target: g.protein,
              color: "#34d399",
              overColor: "#34d399",
              unit: " g",
            })}
          </div>
        </div>

        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Meal Log</h2>
            <select id="meal-day-select" class="control-select" style="width:auto;min-width:170px">
              ${mealDays.map((day) => `<option value="${esc(day)}" ${day === state.selectedMealDay ? "selected" : ""}>${esc(day)} (${esc(formatShortDate(day))})</option>`).join("")}
            </select>
          </div>
          <div class="kpi-sub" style="margin-bottom:12px">
            Day total: <strong>${fmt(daySum.cal)} kcal</strong> · P <strong>${fmt(daySum.pro)}g</strong> · C ${fmt(daySum.carb)}g · F ${fmt(daySum.fat)}g · Fiber ${fmt(daySum.fib)}g
          </div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Time</th><th>Meal</th><th>Item</th><th class="num">kcal</th><th class="num">P</th><th class="num">C</th><th class="num">F</th></tr></thead>
              <tbody>
                ${dayMeals.map((m) => `
                  <tr>
                    <td class="muted">${esc(formatDateTime(m.eaten_at, g.tz))}</td>
                    <td><span class="pill">${esc(m.meal_type || "meal")}</span></td>
                    <td>${esc(m.item)}${m.quantity ? ` <span class="muted">(${esc(m.quantity)})</span>` : ""}</td>
                    <td class="num"><strong>${fmt(m.calories)}</strong></td>
                    <td class="num">${fmt(m.protein_g)}g</td>
                    <td class="num">${fmt(m.carbs_g)}g</td>
                    <td class="num">${fmt(m.fat_g)}g</td>
                  </tr>
                `).join("") || `<tr><td colspan="7" class="muted">No meals logged for this day.</td></tr>`}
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
    const todayKey = localDayKey(new Date(), g.tz);
    const nowMs = Date.now();
    const curveLabels = [];
    const curveVals = [];
    for (let offset = -28; offset <= 7; offset++) {
      const t = nowMs + offset * 86400000;
      curveLabels.push(localDayKey(new Date(t), g.tz));
      curveVals.push(estimateGlp1Mg(d.doses, d.protocol, t));
    }

    const upcomingPlan = (d.dose_plan || []).filter((p) => String(p.planned_on).slice(0, 10) >= todayKey).slice(0, 8);
    const recentCheckins = [...(d.checkins || [])].reverse().slice(0, 14);
    const recentThoughts = [...(d.food_thoughts || [])].reverse().slice(0, 12);
    const recentEffects = [...(d.side_effects || [])].reverse().slice(0, 12);

    $("view-glp1").innerHTML = `
      <div class="stack">
        <div class="card">
          <div class="card-header">
            <h2 class="card-title">Modeled Active GLP-1 Curve (28d History + 7d Projection)</h2>
            <span class="pill blue">Now: ${fmt(estimateGlp1Mg(d.doses, d.protocol), 2)} mg</span>
          </div>
          ${buildLineChart({
            labels: curveLabels,
            series: [{ name: "Estimated active mg", values: curveVals, color: "#38bdf8", fill: true }],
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
                    <tr>
                      <td>${esc(formatDateTime(dose.taken_at, g.tz))}</td>
                      <td>${esc(dose.compound)}</td>
                      <td class="num"><strong>${fmt(dose.dose_mg, 2)} mg</strong></td>
                      <td class="muted">${esc(dose.site || "—")}</td>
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
                      <td>${esc(p.compound)}</td>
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
                  <tr>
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
                <span class="pill ${num(t.strength) >= 4 ? "rose" : "amber"}">Strength ${fmt(t.strength)}/5</span>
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

  function renderHealth(d) {
    const g = getGoals(d);
    const rows = filterByDays(d.daily_health || [], (r) => r.day, state.healthRange);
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

    const sleepStageKeys = ["sleep_deep_min", "sleep_rem_min", "sleep_core_min", "sleep_awake_min"];
    const latestStages = sleepStageKeys.map((k) => latestMetric(hm, k));

    $("view-health").innerHTML = `
      <div class="stack">
        <div class="card">
          <div class="card-header">
            <h2 class="card-title">WHOOP &amp; Expanded Biometrics</h2>
            <div class="seg-group">
              ${[14, 30, 90, 365].map((days) => `<button type="button" class="seg-btn ${state.healthRange === days ? "active" : ""}" data-health-range="${days}">${days === 365 ? "1Y" : `${days}D`}</button>`).join("")}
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
              series: [
                { name: "HRV (ms)", values: rows.map((r) => num(r.hrv_ms)), color: "#34d399", fill: true },
                { name: "Resting HR (bpm)", values: rows.map((r) => num(r.resting_hr)), color: "#fb7185" },
              ],
            })}
          </div>

          <div class="card">
            <div class="card-header">
              <h2 class="card-title">Sleep Duration</h2>
              ${latestStages.some(Boolean) ? `<span class="pill violet">Deep ${fmt(latestStages[0]?.value)}m · REM ${fmt(latestStages[1]?.value)}m</span>` : ""}
            </div>
            ${buildBarChart({
              items: rows.filter((r) => num(r.sleep_hours) !== null).map((r) => ({ label: String(r.day).slice(0, 10), value: num(r.sleep_hours) })),
              target: 7.5,
              color: "#a78bfa",
              overColor: "#34d399",
              unit: " h",
            })}
          </div>
        </div>

        <div class="card">
          <div class="card-header"><h2 class="card-title">Daily Steps &amp; Active Burn</h2></div>
          ${buildBarChart({
            items: rows.filter((r) => num(r.steps) !== null).map((r) => ({ label: String(r.day).slice(0, 10), value: num(r.steps) })),
            target: 8000,
            color: "#38bdf8",
            overColor: "#34d399",
            unit: " steps",
          })}
        </div>

        <div class="card">
          <div class="card-header"><h2 class="card-title">Recent Workouts</h2><span class="pill">${fmt(d.workout_count)} total</span></div>
          <div class="table-wrap">
            <table>
              <thead><tr><th>Date</th><th>Activity</th><th class="num">Duration</th><th class="num">Distance</th><th class="num">Active kcal</th><th class="num">Avg HR</th><th>Source</th></tr></thead>
              <tbody>
                ${(d.workouts || []).map((w) => `
                  <tr>
                    <td>${esc(formatDateTime(w.started_at, g.tz))}</td>
                    <td><strong>${esc(w.activity)}</strong></td>
                    <td class="num">${fmt(w.duration_min, 0)} min</td>
                    <td class="num">${num(w.distance_mi) ? `${fmt(w.distance_mi, 2)} mi` : "—"}</td>
                    <td class="num">${fmt(w.active_kcal, 0)}</td>
                    <td class="num">${fmt(w.avg_hr, 0)}</td>
                    <td class="muted">${esc(w.source || "—")}</td>
                  </tr>
                `).join("") || `<tr><td colspan="7" class="muted">No workouts logged.</td></tr>`}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    `;
  }

  function renderAll() {
    const d = state.dashboard;
    if (!d) return;
    const g = getGoals(d);
    $("topbar-greeting").textContent = greetingText(d.profile?.display_name);
    $("topbar-updated").textContent = `Updated ${formatDateTime(d.as_of, g.tz)}${d.account?.email ? ` · ${d.account.email}` : ""}`;

    renderOverview(d);
    renderWeight(d);
    renderNutrition(d);
    renderGlp1(d);
    renderHealth(d);
    showView(state.activeView);
  }

  function showView(name) {
    state.activeView = name;
    document.querySelectorAll(".nav-tab").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.view === name);
    });
    document.querySelectorAll(".view").forEach((sec) => {
      sec.classList.toggle("hidden", sec.id !== `view-${name}`);
    });
  }

  function showBanner(msg) {
    const el = $("status-banner");
    if (!msg) {
      el.classList.add("hidden");
      el.textContent = "";
    } else {
      el.textContent = msg;
      el.classList.remove("hidden");
    }
  }

  async function loadAndShowApp() {
    $("auth-screen").classList.add("hidden");
    $("app-shell").classList.remove("hidden");
    $("refresh-btn").disabled = true;
    showBanner("");
    try {
      state.dashboard = await fetchDashboard();
      renderAll();
    } catch (err) {
      if (err.message === "unauthorized") {
        clearSession();
        $("app-shell").classList.add("hidden");
        $("auth-screen").classList.remove("hidden");
        showAuthError("Session expired or credentials rejected. Please sign in again.");
      } else {
        showBanner(err.message || "Could not load dashboard.");
      }
    } finally {
      $("refresh-btn").disabled = false;
    }
  }

  function showAuthError(msg) {
    const el = $("auth-error");
    if (!msg) {
      el.classList.add("hidden");
      el.textContent = "";
    } else {
      el.textContent = msg;
      el.classList.remove("hidden");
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
      state.auth = {
        mode: "account",
        access_token: data.access_token,
        refresh_token: data.refresh_token,
        expires_at: data.expires_at,
        email: data.user?.email || email,
        remember,
      };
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
    const btn = $("passcode-submit");
    btn.disabled = true;
    try {
      const passcode = $("passcode-input").value.trim();
      const remember = $("remember-passcode").checked;
      state.auth = { mode: "passcode", passcode, remember };
      saveSession(state.auth, remember);
      await loadAndShowApp();
    } finally {
      btn.disabled = false;
    }
  });

  $("nav-tabs").addEventListener("click", (e) => {
    const btn = e.target.closest("[data-view]");
    if (btn) showView(btn.dataset.view);
  });

  $("refresh-btn").addEventListener("click", () => loadAndShowApp());

  $("signout-btn").addEventListener("click", async () => {
    if (state.auth?.mode === "account" && state.auth.access_token) {
      authPost({ action: "signout" }, state.auth.access_token).catch(() => {});
    }
    clearSession();
    $("app-shell").classList.add("hidden");
    $("auth-screen").classList.remove("hidden");
  });

  document.addEventListener("click", (e) => {
    const wBtn = e.target.closest("[data-weight-range]");
    if (wBtn && state.dashboard) {
      state.weightRange = Number(wBtn.dataset.weightRange);
      renderWeight(state.dashboard);
    }
    const nBtn = e.target.closest("[data-nutrition-range]");
    if (nBtn && state.dashboard) {
      state.nutritionRange = Number(nBtn.dataset.nutritionRange);
      renderNutrition(state.dashboard);
    }
    const hBtn = e.target.closest("[data-health-range]");
    if (hBtn && state.dashboard) {
      state.healthRange = Number(hBtn.dataset.healthRange);
      renderHealth(state.dashboard);
    }
  });

  document.addEventListener("change", (e) => {
    if (e.target.id === "meal-day-select" && state.dashboard) {
      state.selectedMealDay = e.target.value;
      renderNutrition(state.dashboard);
    }
  });

  // Boot
  const existing = loadSession();
  if (existing) {
    state.auth = existing;
    loadAndShowApp();
  }
})();
