#!/usr/bin/env python3
"""Sync daily external context (DFW weather + Apple Calendar meeting load) into log.daily_context.

Usage:
    python3 scripts/sync_daily_context.py --days 180 --sql
    python3 scripts/sync_daily_context.py --days 30 --json
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta
from typing import Any

# Default: Coppell / DFW, TX (America/Chicago)
DEFAULT_LAT = 32.9546
DEFAULT_LON = -97.0150
DEFAULT_TZ = "America/Chicago"


def _fetch_json(url: str, timeout: int = 30) -> dict[str, Any]:
    req = urllib.request.Request(url, headers={"User-Agent": "health-log-context-sync/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def fetch_open_meteo_weather(
    start_day: date,
    end_day: date,
    lat: float = DEFAULT_LAT,
    lon: float = DEFAULT_LON,
    tz: str = DEFAULT_TZ,
) -> dict[str, dict[str, Any]]:
    """Fetch daily weather + mean surface pressure from free Open-Meteo APIs."""
    today = date.today()
    # Open-Meteo archive lags by ~5 days; split archive vs forecast/recent cleanly.
    archive_end = min(end_day, today - timedelta(days=5))
    rows: dict[str, dict[str, Any]] = {}

    def _merge_payload(data: dict[str, Any]) -> None:
        daily = data.get("daily") or {}
        hourly = data.get("hourly") or {}
        # Roll up hourly surface_pressure & relative_humidity_2m by date
        press_by_day: dict[str, list[float]] = {}
        hum_by_day: dict[str, list[float]] = {}
        h_times = hourly.get("time") or []
        h_press = hourly.get("surface_pressure") or []
        h_hum = hourly.get("relative_humidity_2m") or []
        for idx, ts in enumerate(h_times):
            d_str = ts[:10]
            if idx < len(h_press) and h_press[idx] is not None:
                press_by_day.setdefault(d_str, []).append(float(h_press[idx]))
            if idx < len(h_hum) and h_hum[idx] is not None:
                hum_by_day.setdefault(d_str, []).append(float(h_hum[idx]))

        times = daily.get("time") or []
        t_max = daily.get("temperature_2m_max") or []
        t_min = daily.get("temperature_2m_min") or []
        t_mean = daily.get("temperature_2m_mean") or []
        precip = daily.get("precipitation_sum") or []
        wind = daily.get("wind_speed_10m_max") or []

        for idx, d_str in enumerate(times):
            p_vals = press_by_day.get(d_str) or []
            h_vals = hum_by_day.get(d_str) or []
            rows[d_str] = {
                "day": d_str,
                "temp_max_f": _round_opt(t_max[idx] if idx < len(t_max) else None, 1),
                "temp_min_f": _round_opt(t_min[idx] if idx < len(t_min) else None, 1),
                "temp_mean_f": _round_opt(t_mean[idx] if idx < len(t_mean) else None, 1),
                "humidity_mean_pct": _round_opt(sum(h_vals) / len(h_vals) if h_vals else None, 1),
                "precip_in": _round_opt(precip[idx] if idx < len(precip) else None, 3),
                "wind_max_mph": _round_opt(wind[idx] if idx < len(wind) else None, 1),
                "pressure_mean_hpa": _round_opt(sum(p_vals) / len(p_vals) if p_vals else None, 2),
            }

    if start_day <= archive_end:
        params = urllib.parse.urlencode(
            {
                "latitude": lat,
                "longitude": lon,
                "start_date": start_day.isoformat(),
                "end_date": archive_end.isoformat(),
                "daily": "temperature_2m_max,temperature_2m_min,temperature_2m_mean,precipitation_sum,wind_speed_10m_max",
                "hourly": "surface_pressure,relative_humidity_2m",
                "temperature_unit": "fahrenheit",
                "wind_speed_unit": "mph",
                "precipitation_unit": "inch",
                "timezone": tz,
            }
        )
        _merge_payload(_fetch_json(f"https://archive-api.open-meteo.com/v1/archive?{params}"))

    if end_day > archive_end:
        recent_start = max(start_day, archive_end + timedelta(days=1))
        past_days = min(92, max(1, (today - recent_start).days + 1))
        params = urllib.parse.urlencode(
            {
                "latitude": lat,
                "longitude": lon,
                "past_days": past_days,
                "forecast_days": 1,
                "daily": "temperature_2m_max,temperature_2m_min,temperature_2m_mean,precipitation_sum,wind_speed_10m_max",
                "hourly": "surface_pressure,relative_humidity_2m",
                "temperature_unit": "fahrenheit",
                "wind_speed_unit": "mph",
                "precipitation_unit": "inch",
                "timezone": tz,
            }
        )
        _merge_payload(_fetch_json(f"https://api.open-meteo.com/v1/forecast?{params}"))

    # Filter to requested range and compute 24h barometric pressure delta
    ordered_days = sorted(
        d for d in rows.keys() if start_day.isoformat() <= d <= end_day.isoformat()
    )
    prev_press: float | None = None
    filtered: dict[str, dict[str, Any]] = {}
    for d_str in ordered_days:
        rec = dict(rows[d_str])
        p = rec.get("pressure_mean_hpa")
        if p is not None and prev_press is not None:
            rec["pressure_delta_24h_hpa"] = round(p - prev_press, 2)
        else:
            rec["pressure_delta_24h_hpa"] = None
        if p is not None:
            prev_press = p
        filtered[d_str] = rec
    return filtered


def fetch_apple_calendar_load(start_day: date, end_day: date) -> dict[str, dict[str, Any]]:
    """Read daily meeting counts & durations from macOS EventKit via Swift (optional)."""
    if sys.platform != "darwin":
        return {}

    swift_code = r"""
import EventKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else { exit(0) }
let df = DateFormatter()
df.dateFormat = "yyyy-MM-dd"
df.timeZone = TimeZone(identifier: "America/Chicago")
guard let start = df.date(from: args[1]),
      let endBase = df.date(from: args[2]),
      let end = Calendar.current.date(byAdding: .day, value: 1, to: endBase) else { exit(0) }

let store = EKEventStore()
let sem = DispatchSemaphore(value: 0)
var granted = false
if #available(macOS 14.0, *) {
    store.requestFullAccessToEvents { ok, _ in granted = ok; sem.signal() }
} else {
    store.requestAccess(to: .event) { ok, _ in granted = ok; sem.signal() }
}
sem.wait()
guard granted else { print("{}"); exit(0) }

let cal = Calendar(identifier: .gregorian)
let tz = TimeZone(identifier: "America/Chicago")!
var byDay: [String: (count: Int, mins: Int, lateMins: Int, firstHr: Double, lastHr: Double)] = [:]

let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
for ev in store.events(matching: pred) {
    if ev.isAllDay { continue }
    let durMin = Int(round(ev.endDate.timeIntervalSince(ev.startDate) / 60.0))
    if durMin <= 0 || durMin > 480 { continue }
    let dayKey = df.string(from: ev.startDate)
    let compsStart = cal.dateComponents(in: tz, from: ev.startDate)
    let compsEnd = cal.dateComponents(in: tz, from: ev.endDate)
    let startHr = Double(compsStart.hour ?? 0) + Double(compsStart.minute ?? 0) / 60.0
    let endHr = Double(compsEnd.hour ?? 0) + Double(compsEnd.minute ?? 0) / 60.0
    let late = endHr > 17.0 ? Int(round(max(0.0, (endHr - max(startHr, 17.0)) * 60.0))) : 0
    if var cur = byDay[dayKey] {
        cur.count += 1
        cur.mins += durMin
        cur.lateMins += late
        cur.firstHr = min(cur.firstHr, startHr)
        cur.lastHr = max(cur.lastHr, endHr)
        byDay[dayKey] = cur
    } else {
        byDay[dayKey] = (1, durMin, late, startHr, endHr)
    }
}

var out: [String: [String: Any]] = [:]
for (k, v) in byDay {
    out[k] = [
        "meeting_count": v.count,
        "meeting_minutes": v.mins,
        "late_meeting_minutes": v.lateMins,
        "first_meeting_hour": (v.firstHr * 100).rounded() / 100,
        "last_meeting_hour": (v.lastHr * 100).rounded() / 100
    ]
}
let data = try JSONSerialization.data(withJSONObject: out, options: [])
print(String(data: data, encoding: .utf8)!)
"""
    try:
        proc = subprocess.run(
            ["swift", "-", start_day.isoformat(), end_day.isoformat()],
            input=swift_code,
            text=True,
            capture_output=True,
            timeout=25,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout.strip():
            return {}
        return json.loads(proc.stdout.strip())
    except Exception:
        return {}


def _round_opt(val: Any, digits: int) -> float | None:
    if val is None:
        return None
    return round(float(val), digits)


def _sql_val(v: Any) -> str:
    if v is None:
        return "NULL"
    if isinstance(v, (int, float)):
        return str(v)
    return "'" + str(v).replace("'", "''") + "'"


def build_upsert_sql(records: list[dict[str, Any]]) -> str:
    if not records:
        return "-- No records to upsert\n"
    cols = [
        "day",
        "temp_max_f",
        "temp_min_f",
        "temp_mean_f",
        "humidity_mean_pct",
        "precip_in",
        "wind_max_mph",
        "pressure_mean_hpa",
        "pressure_delta_24h_hpa",
        "meeting_count",
        "meeting_minutes",
        "late_meeting_minutes",
        "first_meeting_hour",
        "last_meeting_hour",
        "source",
    ]
    values_sql = []
    for r in records:
        vals = ", ".join(_sql_val(r.get(c)) for c in cols)
        values_sql.append(f"  ({vals})")
    updates = ",\n  ".join(
        f"{c} = COALESCE(EXCLUDED.{c}, log.daily_context.{c})"
        for c in cols
        if c not in ("day", "source")
    )
    return (
        f"INSERT INTO log.daily_context ({', '.join(cols)})\nVALUES\n"
        + ",\n".join(values_sql)
        + "\nON CONFLICT (day) DO UPDATE SET\n  "
        + updates
        + ",\n  updated_at = now();\n"
    )


def main() -> None:
    ap = argparse.ArgumentParser(description="Sync DFW weather & Apple Calendar context.")
    ap.add_argument("--days", type=int, default=180, help="Number of past days to sync (default: 180)")
    ap.add_argument("--lat", type=float, default=DEFAULT_LAT)
    ap.add_argument("--lon", type=float, default=DEFAULT_LON)
    ap.add_argument("--skip-calendar", action="store_true", help="Skip macOS EventKit calendar lookup")
    ap.add_argument("--sql", action="store_true", help="Emit Postgres UPSERT SQL to stdout")
    ap.add_argument("--json", action="store_true", help="Emit merged JSON records to stdout")
    args = ap.parse_args()

    end_day = date.today()
    start_day = end_day - timedelta(days=max(1, args.days - 1))

    weather = fetch_open_meteo_weather(start_day, end_day, lat=args.lat, lon=args.lon)
    cal = {} if args.skip_calendar else fetch_apple_calendar_load(start_day, end_day)

    all_days = sorted(set(weather.keys()) | set(cal.keys()))
    merged: list[dict[str, Any]] = []
    for d_str in all_days:
        rec = {
            "day": d_str,
            "temp_max_f": None,
            "temp_min_f": None,
            "temp_mean_f": None,
            "humidity_mean_pct": None,
            "precip_in": None,
            "wind_max_mph": None,
            "pressure_mean_hpa": None,
            "pressure_delta_24h_hpa": None,
            "meeting_count": None,
            "meeting_minutes": None,
            "late_meeting_minutes": None,
            "first_meeting_hour": None,
            "last_meeting_hour": None,
            "source": "open-meteo+calendar" if d_str in cal else "open-meteo",
        }
        if d_str in weather:
            rec.update(weather[d_str])
        if d_str in cal:
            rec.update(cal[d_str])
        merged.append(rec)

    if args.sql:
        print(build_upsert_sql(merged))
    elif args.json:
        print(json.dumps(merged, indent=2))
    else:
        cal_days = sum(1 for r in merged if r["meeting_count"] is not None)
        print(
            f"Fetched {len(merged)} days ({start_day}..{end_day}): "
            f"weather={len(weather)} days, calendar={cal_days} days."
        )


if __name__ == "__main__":
    main()
