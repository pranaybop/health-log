"""Log's read-only MCP tools. Input only, with no credentials or background access.
Run this file with Python 3.10+ over stdio. Never send arbitrary dashboard data.
"""

import json
import math
import statistics
import sys
from datetime import date, timedelta


UNITS = {"calories": "kcal", "protein": "g", "carbs": "g", "fat": "g", "fiber": "g",
         "water": "fl oz", "healthWater": "fl oz", "weight": "lb", "steps": "steps",
         "sleep": "h", "restingHR": "bpm", "hrv": "ms"}
NUTRIENTS = ("calories", "protein", "carbs", "fat", "fiber")
PACKET = {"type": "string", "maxLength": 150000, "description":
          "The complete log.daily.v1 JSON text explicitly shared from Log → Trends → Custom report. Never substitute a database or raw health export."}
VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")


def fields(properties, required):
    return {"type": "object", "properties": properties, "required": required, "additionalProperties": False}


def tool(name, description, schema):
    return {"name": name, "description": description, "inputSchema": schema,
            "annotations": {"readOnlyHint": True, "destructiveHint": False,
                            "idempotentHint": True, "openWorldHint": False}}


TOOLS = [
    tool("log_report_summary",
         "Summarize recorded days, missing days, daily means and range from a report the user shared. No live account access.",
         fields({"report": PACKET}, ["report"])),
    tool("log_compare_periods",
         "Compare the first and last N non-overlapping days of a shared Log report. Exclude missing data. Returns changes in daily averages.",
         fields({"report": PACKET, "days": {"type": "integer", "minimum": 1, "maximum": 182}}, ["report", "days"])),
    tool("log_recipe_portion",
         "Scale a recipe from whole-ingredient amounts and batch yield. Optional portion defaults to 1. Missing nutrients stay unknown. Does not log anything.",
         fields({"ingredients": {"type": "array", "minItems": 1, "maxItems": 30,
                                  "items": fields({k: {"type": "number", "minimum": 0} for k in NUTRIENTS}, [])},
                 "yield": {"type": "number", "exclusiveMinimum": 0},
                 "portion": {"type": "number", "exclusiveMinimum": 0}}, ["ingredients", "yield"]))
]


def require(condition, message="Use the selected daily report from Log."):
    if not condition:
        raise ValueError(message)


def amount(value, minimum=0):
    return type(value) in (float, int) and minimum <= value <= 1_000_000 and math.isfinite(value)


def calendar_day(value):
    require(isinstance(value, str) and len(value) == 10)
    parsed = date.fromisoformat(value)
    require(parsed.isoformat() == value)
    return parsed


def read_report(text):
    require(isinstance(text, str) and len(text) <= 150000)
    report = json.loads(text)
    require(isinstance(report, dict) and set(report) == {"format", "start", "end", "metrics", "days"})
    require(report["format"] == "log.daily.v1")
    start, end = map(calendar_day, (report["start"], report["end"]))
    require(0 <= (end - start).days < 365)
    metrics, dates = report["metrics"], report["days"]
    require(isinstance(metrics, list) and 1 <= len(metrics) <= len(UNITS))
    require(all(type(m) is str and m in UNITS for m in metrics) and len(set(metrics)) == len(metrics))
    require(isinstance(dates, dict) and len(dates) <= 365)
    for key, row in dates.items():
        require(start <= calendar_day(key) <= end)
        require(isinstance(row, dict) and set(row).issubset(metrics))
        require(all(amount(x) for x in row.values()))
    return start, end, metrics, dates


def summary(start, end, metrics, rows):
    count = (end - start).days + 1
    result = {"start": start.isoformat(), "end": end.isoformat(), "metrics": {}}
    for name in metrics:
        values = [row[name] for k, row in rows.items()
                  if result["start"] <= k <= result["end"] and name in row]
        result["metrics"][name] = {
            "unit": UNITS[name], "recorded": len(values), "missing": count - len(values),
            "mean": round(statistics.fmean(values), 3) if values else None,
            "minimum": min(values, default=None), "maximum": max(values, default=None)
        }
    return result


def calculate(name, args):
    schema = next((t["inputSchema"] for t in TOOLS if t["name"] == name), None)
    require(schema and isinstance(args, dict) and set(schema["required"]) <= set(args) <= set(schema["properties"]))
    if name == "log_recipe_portion":
        rows, total, part = args["ingredients"], args["yield"], args.get("portion", 1)
        require(isinstance(rows, list) and 1 <= len(rows) <= 30)
        require(amount(total, .01) and amount(part, .01))
        for row in rows:
            require(isinstance(row, dict) and row and set(row).issubset(NUTRIENTS))
            require(all(amount(x) for x in row.values()))
        return {"servings": part, "batchServings": total, "nutrients": {
            m: {"unit": UNITS[m],
                "value": round(math.fsum(row[m] for row in rows) * part / total, 3)
                if all(m in row for row in rows) else None} for m in NUTRIENTS}}
    start, end, metrics, dates = read_report(args["report"])
    if name == "log_report_summary":
        return summary(start, end, metrics, dates)
    days = args["days"]
    require(type(days) is int and 1 <= days and days * 2 <= (end - start).days + 1)
    span = timedelta(days=days - 1)
    earlier = summary(start, start + span, metrics, dates)
    later = summary(end - span, end, metrics, dates)
    delta = {}
    for key in metrics:
        a, b = earlier["metrics"][key]["mean"], later["metrics"][key]["mean"]
        delta[key] = None if a is None or b is None else round(b - a, 3)
    return {"earlier": earlier, "later": later, "meanChange": delta}


def respond(message):
    if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
        return {"jsonrpc":"2.0", "id":None, "error":{"code":-32600, "message":"Invalid request"}}
    if "id" not in message:
        return None
    result = {"jsonrpc": "2.0", "id": message["id"]}
    method, params = message.get("method"), message.get("params") or {}
    if not isinstance(params, dict):
        return {**result, "error":{"code":-32602,"message":"Invalid parameters"}}
    if method == "initialize":
        v = params.get("protocolVersion")
        body = {"protocolVersion": v if v in VERSIONS else VERSIONS[0],
                "capabilities":{"tools":{"listChanged":False}},
                "serverInfo":{"name":"log-reports", "version":"1.0.0"}}
    elif method == "ping":
        body = {}
    elif method == "tools/list":
        body = {"tools": TOOLS}
    elif method == "tools/call":
        try:
            value = calculate(params.get("name"), params.get("arguments"))
            body = {"content":[{"type":"text", "text":json.dumps(value, allow_nan=False)}]}
        except (ValueError, TypeError, KeyError, OverflowError, RecursionError):
            body = {"isError": True, "content":[{"type":"text","text":
                    "Check report format, dates, selected metrics or recipe amounts. Comparisons require two non-overlapping intervals."}]}
    else:
        return {**result, "error":{"code":-32601,"message":"Method not found"}}
    return {**result, "result":body}


def run():
    for raw in sys.stdin.buffer:
        try:
            if len(raw) > 512000:
                raise ValueError()
            reply = respond(json.loads(raw))
            if reply is not None:
                print(json.dumps(reply, allow_nan=False), flush=True)
        except (ValueError, RecursionError, OverflowError, TypeError):
            print('{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Invalid JSON"}}', flush=True)


if __name__ == "__main__":
    run()
