"""Log's read-only MCP tools. Input only, with no credentials or background access.
Run this file with Python 3.10+ over stdio. Never send arbitrary dashboard data.
"""

import json
import math
import re
import statistics
import sys
from datetime import date, timedelta


UNITS = {"calories": "kcal", "protein": "g", "carbs": "g", "fat": "g", "fiber": "g",
         "water": "fl oz", "healthWater": "fl oz", "weight": "lb", "steps": "steps",
         "sleep": "h", "restingHR": "bpm", "hrv": "ms"}
NUTRIENTS = ("calories", "protein", "carbs", "fat", "fiber")
PACKET = {"type": "string", "maxLength": 150000, "description":
          "The complete log.daily.v1 JSON text explicitly shared from Log -> Trends -> Custom report. Never substitute a database or raw health export."}
LABS_PACKET = {"type": "string", "maxLength": 200000, "description":
               "The complete log.labs.v1 JSON text explicitly shared from Log -> Trends -> Labs -> Prepare for OpenBot. Never substitute a database or raw PDF."}
VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")

# Offline deterministic LOINC + UCUM table mirroring LogCore/LabCatalog.swift.
LAB_CATEGORIES = {
    "lipid panel", "lipids", "blood lipids", "comprehensive metabolic panel",
    "basic metabolic panel", "cmp", "bmp", "cbc", "complete blood count",
    "liver panel", "thyroid panel", "iron panel", "血脂",
}

LAB_ANALYTES = [
    {"id": "total_cholesterol", "loinc": "2093-3", "name": "Total Cholesterol", "unit": "mg/dL", "molar": 386.65, "digits": 0,
     "aliases": ["total cholesterol", "cholesterol", "cholesterol total", "tc", "总胆固醇"]},
    {"id": "ldl_c", "loinc": "13457-7", "name": "LDL Cholesterol", "unit": "mg/dL", "molar": 386.65, "digits": 0,
     "aliases": ["ldl", "ldl c", "ldl cholesterol", "low density lipoprotein", "low density lipoprotein cholesterol"]},
    {"id": "hdl_c", "loinc": "2085-9", "name": "HDL Cholesterol", "unit": "mg/dL", "molar": 386.65, "digits": 0,
     "aliases": ["hdl", "hdl c", "hdl cholesterol", "high density lipoprotein"]},
    {"id": "triglycerides", "loinc": "2571-8", "name": "Triglycerides", "unit": "mg/dL", "molar": 885.40, "digits": 0,
     "aliases": ["triglycerides", "triglyceride", "trig", "tg"]},
    {"id": "apob", "loinc": "1884-6", "name": "Apolipoprotein B", "unit": "mg/dL", "molar": None, "digits": 0,
     "refuse": "ApoB is reported by mass; molar conversions are not standardized across assays.",
     "aliases": ["apob", "apo b", "apolipoprotein b"]},
    {"id": "lpa", "loinc": "10835-7", "name": "Lipoprotein (a)", "unit": "nmol/L", "molar": None, "digits": 0,
     "refuse": "Lp(a) mass (mg/dL) and molar (nmol/L) values cannot be converted because apo(a) particle size varies.",
     "aliases": ["lp a", "lpa", "lipoprotein a", "lipoprotein little a"]},
    {"id": "hba1c", "loinc": "4548-4", "name": "Hemoglobin A1c", "unit": "%", "molar": None, "digits": 1,
     "aliases": ["hba1c", "a1c", "hemoglobin a1c", "glycated hemoglobin", "glycosylated hemoglobin"]},
    {"id": "glucose", "loinc": "2345-7", "name": "Glucose", "unit": "mg/dL", "molar": 180.16, "digits": 0,
     "aliases": ["glucose", "fasting glucose", "blood glucose", "fasting blood glucose", "blood sugar"]},
    {"id": "creatinine", "loinc": "2160-0", "name": "Creatinine", "unit": "mg/dL", "molar": 113.12, "digits": 2,
     "aliases": ["creatinine", "serum creatinine", "creat"]},
    {"id": "hemoglobin", "loinc": "718-7", "name": "Hemoglobin", "unit": "g/dL", "molar": 16114.5, "digits": 1,
     "aliases": ["hemoglobin", "haemoglobin", "hgb", "hb", "血红蛋白", "ヘモグロビン"]},
    {"id": "alt", "loinc": "1742-6", "name": "ALT (SGPT)", "unit": "U/L", "molar": None, "digits": 0,
     "aliases": ["alt", "sgpt", "alanine aminotransferase", "alt sgpt"]},
    {"id": "ast", "loinc": "1920-8", "name": "AST (SGOT)", "unit": "U/L", "molar": None, "digits": 0,
     "aliases": ["ast", "sgot", "aspartate aminotransferase", "ast sgot"]},
    {"id": "tsh", "loinc": "3016-3", "name": "TSH", "unit": "mIU/L", "molar": None, "digits": 2,
     "aliases": ["tsh", "thyroid stimulating hormone"]},
    {"id": "testosterone_total", "loinc": "2986-8", "name": "Total Testosterone", "unit": "ng/dL", "molar": 288.43, "digits": 0,
     "aliases": ["testosterone", "total testosterone", "testosterone total"]},
    {"id": "estradiol", "loinc": "2243-4", "name": "Estradiol (E2)", "unit": "pg/mL", "molar": 272.39, "digits": 1,
     "aliases": ["estradiol", "e2", "estradiol ultrasensitive"]},
    {"id": "vitamin_d", "loinc": "1989-3", "name": "Vitamin D, 25-OH", "unit": "ng/mL", "molar": 400.65, "digits": 1,
     "aliases": ["vitamin d", "25 oh vitamin d", "25 hydroxy vitamin d", "vitamin d 25 oh", "calcidiol"]},
    {"id": "vitamin_b12", "loinc": "2132-9", "name": "Vitamin B12", "unit": "pg/mL", "molar": 1355.38, "digits": 0,
     "aliases": ["vitamin b12", "b12", "cobalamin"]},
    {"id": "ferritin", "loinc": "2276-4", "name": "Ferritin", "unit": "ng/mL", "molar": None, "digits": 0,
     "refuse": "Ferritin has no single molar mass because its iron load varies.",
     "aliases": ["ferritin", "serum ferritin"]},
    {"id": "hs_crp", "loinc": "30522-7", "name": "hs-CRP", "unit": "mg/L", "molar": None, "digits": 2,
     "aliases": ["hs crp", "hscrp", "crp", "c reactive protein"]},
]

MASS_FACTORS = {
    "g/L": 1.0, "g/dL": 10.0, "mg/L": 1e-3, "mg/dL": 1e-2,
    "ug/L": 1e-6, "ng/mL": 1e-6, "ug/dL": 1e-5, "ng/dL": 1e-8, "ng/L": 1e-9, "pg/mL": 1e-9,
}
MOLAR_FACTORS = {"mmol/L": 1e-3, "umol/L": 1e-6, "nmol/L": 1e-9, "pmol/L": 1e-12}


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
                 "portion": {"type": "number", "exclusiveMinimum": 0}}, ["ingredients", "yield"])),
    tool("log_labs_summary",
         "Summarize a shared log.labs.v1 lab packet: latest reading per biomarker, out-of-range flags, change vs previous reading, and exact source report + page citations. No live account access.",
         fields({"labs": LABS_PACKET}, ["labs"])),
    tool("log_labs_standardize",
         "Offline LOINC resolver and UCUM/molar unit converter for a single lab reading (e.g. 'LDL cholesterol', 3.16, 'mmol/L'). Refuses unsafe conversions such as Lp(a) mass-to-molar and keeps broad panel headers unresolved.",
         fields({"name": {"type": "string", "minLength": 1, "maxLength": 120},
                 "value": {"type": "number"},
                 "unit": {"type": "string", "maxLength": 40}}, ["name", "value", "unit"])),
]


def require(condition, message="Use the selected report from Log."):
    if not condition:
        raise ValueError(message)


def amount(value, minimum=0):
    return type(value) in (float, int) and minimum <= value <= 1_000_000 and math.isfinite(value)


def calendar_day(value):
    require(isinstance(value, str) and len(value) == 10)
    parsed = date.fromisoformat(value)
    require(parsed.isoformat() == value)
    return parsed


def normalize_lab_name(raw):
    cleaned = re.sub(r"[^\w%]+", " ", raw.strip().lower(), flags=re.UNICODE)
    return re.sub(r"\s+", " ", cleaned).strip()


def normalize_lab_unit(raw):
    s = raw.strip().replace("µ", "u").replace("μ", "u").replace(" ", "")
    table = {
        "mg/dl": "mg/dL", "g/dl": "g/dL", "g/l": "g/L", "mg/l": "mg/L",
        "ug/dl": "ug/dL", "mcg/dl": "ug/dL", "ug/l": "ug/L", "ng/ml": "ng/mL",
        "ng/dl": "ng/dL", "ng/l": "ng/L", "pg/ml": "pg/mL", "mmol/l": "mmol/L",
        "umol/l": "umol/L", "nmol/l": "nmol/L", "pmol/l": "pmol/L",
        "mmol/mol": "mmol/mol", "u/l": "U/L", "iu/l": "U/L",
        "miu/l": "mIU/L", "uiu/ml": "mIU/L", "%": "%",
    }
    return table.get(s.lower(), s)


def resolve_and_standardize_lab(name, value, raw_unit):
    require(isinstance(name, str) and name.strip() and amount(value, -1e6))
    require(isinstance(raw_unit, str))
    norm = normalize_lab_name(name)
    unit_in = normalize_lab_unit(raw_unit)
    if norm in LAB_CATEGORIES:
        return {"resolved": False, "rejectedAsCategory": True, "rawName": name,
                "value": value, "unit": unit_in, "note": "Broad panel header; not a single biomarker."}
    analyte = None
    # Name normalization removes the hyphen that distinguishes an exact LOINC code.
    code = name.strip()
    for item in LAB_ANALYTES:
        if code == item["loinc"] or norm == normalize_lab_name(item["name"]) or norm in item["aliases"]:
            analyte = item
            break
    if analyte is None:
        return {"resolved": False, "rejectedAsCategory": False, "rawName": name, "value": value, "unit": unit_in}

    target = analyte["unit"]
    digits = analyte["digits"]
    if not unit_in or unit_in == target:
        return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                "value": round(value, digits), "unit": target, "converted": False}
    if analyte["id"] == "hba1c" and unit_in == "mmol/mol" and target == "%":
        return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                "value": round((value / 10.929) + 2.15, digits), "unit": "%", "converted": True,
                "note": f"Converted from IFCC {unit_in}"}
    if unit_in in MASS_FACTORS and target in MASS_FACTORS:
        out = round((value * MASS_FACTORS[unit_in]) / MASS_FACTORS[target], digits)
        return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                "value": out, "unit": target, "converted": True, "note": f"Converted from {unit_in}"}
    if unit_in in MOLAR_FACTORS and target in MOLAR_FACTORS:
        out = round((value * MOLAR_FACTORS[unit_in]) / MOLAR_FACTORS[target], digits)
        return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                "value": out, "unit": target, "converted": True, "note": f"Converted from {unit_in}"}
    if unit_in in MOLAR_FACTORS and target in MASS_FACTORS:
        if analyte["molar"] is None:
            return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                    "value": value, "unit": unit_in, "converted": False,
                    "note": analyte.get("refuse", f"Cannot safely convert {unit_in} to {target}.")}
        out = round(((value * MOLAR_FACTORS[unit_in]) * analyte["molar"]) / MASS_FACTORS[target], digits)
        return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                "value": out, "unit": target, "converted": True, "note": f"Converted from {unit_in}"}
    if unit_in in MASS_FACTORS and target in MOLAR_FACTORS:
        if analyte["molar"] is None:
            return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                    "value": value, "unit": unit_in, "converted": False,
                    "note": analyte.get("refuse", f"Cannot safely convert {unit_in} to {target}.")}
        out = round(((value * MASS_FACTORS[unit_in]) / analyte["molar"]) / MOLAR_FACTORS[target], digits)
        return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
                "value": out, "unit": target, "converted": True, "note": f"Converted from {unit_in}"}
    return {"resolved": True, "name": analyte["name"], "loinc": analyte["loinc"],
            "value": value, "unit": unit_in, "converted": False,
            "note": f"Kept original unit {unit_in} (expected {target})."}


def summarize_labs_packet(text):
    require(isinstance(text, str) and len(text) <= 200000, "Labs packet is too large.")
    packet = json.loads(text)
    require(isinstance(packet, dict) and packet.get("format") == "log.labs.v1",
            "Expected a log.labs.v1 JSON packet from Log -> Trends -> Labs -> Prepare for OpenBot.")
    readings = packet.get("readings")
    require(isinstance(readings, list) and len(readings) <= 500, "Invalid readings list.")

    grouped = {}
    for row in readings:
        require(isinstance(row, dict) and isinstance(row.get("name"), str) and amount(row.get("value"), -1e6))
        day = calendar_day(row.get("day")).isoformat()
        key = (row.get("loinc") or normalize_lab_name(row["name"]), str(row.get("unit") or ""))
        grouped.setdefault(key, []).append({**row, "day": day})

    biomarkers = []
    flagged = []
    for rows in grouped.values():
        rows.sort(key=lambda r: r["day"])
        latest = rows[-1]
        prev = rows[-2] if len(rows) >= 2 else None
        delta = round(latest["value"] - prev["value"], 3) if prev is not None else None
        citation = f"{latest.get('source', 'Manual entry')} p.{latest['page']}" if latest.get("page") else str(latest.get("source", "Manual entry"))
        entry = {
            "name": latest["name"],
            "loinc": latest.get("loinc"),
            "panel": latest.get("panel"),
            "latestDay": latest["day"],
            "value": latest["value"],
            "unit": latest.get("unit", ""),
            "status": latest.get("status", "unknown"),
            "deltaVsPrevious": delta,
            "readingsCount": len(rows),
            "citation": citation,
        }
        biomarkers.append(entry)
        if entry["status"] in ("high", "low"):
            flagged.append(entry)

    biomarkers.sort(key=lambda b: (b["status"] not in ("high", "low"), b["name"]))
    return {
        "format": "log.labs.v1",
        "exportedOn": packet.get("exportedOn"),
        "biomarkerCount": len(biomarkers),
        "outOfRangeCount": len(flagged),
        "outOfRange": flagged,
        "biomarkers": biomarkers,
    }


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
    if name == "log_labs_summary":
        return summarize_labs_packet(args["labs"])
    if name == "log_labs_standardize":
        return resolve_and_standardize_lab(args["name"], args["value"], args["unit"])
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
        return {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "Invalid request"}}
    if "id" not in message:
        return None
    result = {"jsonrpc": "2.0", "id": message["id"]}
    method, params = message.get("method"), message.get("params") or {}
    if not isinstance(params, dict):
        return {**result, "error": {"code": -32602, "message": "Invalid parameters"}}
    if method == "initialize":
        v = params.get("protocolVersion")
        body = {"protocolVersion": v if v in VERSIONS else VERSIONS[0],
                "capabilities": {"tools": {"listChanged": False}},
                "serverInfo": {"name": "log-reports", "version": "1.1.0"}}
    elif method == "ping":
        body = {}
    elif method == "tools/list":
        body = {"tools": TOOLS}
    elif method == "tools/call":
        try:
            value = calculate(params.get("name"), params.get("arguments"))
            body = {"content": [{"type": "text", "text": json.dumps(value, allow_nan=False)}]}
        except (ValueError, TypeError, KeyError, OverflowError, RecursionError):
            body = {"isError": True, "content": [{"type": "text", "text":
                    "Check report/labs packet format, dates, units, or recipe amounts."}]}
    else:
        return {**result, "error": {"code": -32601, "message": "Method not found"}}
    return {**result, "result": body}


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
