import json
import subprocess
import sys
import unittest
from pathlib import Path

from scripts.log_reports_mcp import calculate, respond


class Tests(unittest.TestCase):
    def setUp(self):
        self.data = {
            "format": "log.daily.v1", "start": "2026-02-01", "end": "2026-02-04",
            "metrics": ["protein", "sleep"],
            "days": {"2026-02-01":{"protein":0}, "2026-02-03":{"protein":20},
                     "2026-02-04":{"protein":40, "sleep":8}},
        }

    def report(self):
        return json.dumps(self.data)

    def test_missing_and_zero(self):
        info = calculate("log_report_summary", {"report":self.report()})["metrics"]
        self.assertEqual(info["protein"]["mean"], 20)
        self.assertEqual(info["protein"]["missing"], 1)
        self.assertEqual(info["sleep"]["mean"], 8)

    def test_compare_and_no_overlap(self):
        args = {"report":self.report(), "days":2}
        self.assertEqual(calculate("log_compare_periods", args)["meanChange"], {"protein":30, "sleep":None})
        with self.assertRaises(ValueError):
            calculate("log_compare_periods", {**args, "days":3})

    def test_reject_extra_data_and_never_echo_notes(self):
        for invalid in [{"notes":"sensitive fixture"}, {"days":{"2026-02-05":{"protein":1}}},
                        {"days":{"2026-02-01":{"weight":1}}}, {"start":"2026-04-31"},
                        {"days":{"2026-02-01":{"sleep":True}}}, {"metrics":["secret"]}]:
            text = json.dumps({**self.data, **invalid})
            msg = {"id":1, "jsonrpc":"2.0", "method":"tools/call",
                   "params":{"name":"log_report_summary", "arguments":{"report":text}}}
            result = respond(msg)["result"]
            self.assertTrue(result["isError"])
            self.assertNotIn("sensitive fixture", json.dumps(result))

    def test_recipe(self):
        r = calculate("log_recipe_portion", {"yield":4,"portion":1.5,
            "ingredients":[{"calories":400,"protein":24},{"calories":200}]})
        self.assertEqual(r["nutrients"]["calories"]["value"],225)
        self.assertIsNone(r["nutrients"]["protein"]["value"])
        with self.assertRaises(ValueError):
            calculate("log_recipe_portion", {"yield":0,"ingredients":[{"protein":2}]})

    def test_wire_protocol(self):
        frames = [
            {"id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}},
            {"method":"notifications/initialized"},
            {"id":2,"method":"tools/list"},
            {"id":3,"method":"tools/call","params":{"name":"log_report_summary","arguments":{"report":self.report()}}},
            {"id":4,"method":"ping"}
        ]
        lines = "".join(json.dumps({"jsonrpc":"2.0", **frame})+"\n" for frame in frames)
        p = Path(__file__).resolve().parents[1] / "scripts" / "log_reports_mcp.py"
        proc = subprocess.run([sys.executable,"-I",str(p)], input=lines, text=True, capture_output=True, check=True)
        replies = [json.loads(row) for row in proc.stdout.splitlines()]
        self.assertEqual([r["id"] for r in replies], [1,2,3,4])
        self.assertEqual(len(replies[1]["result"]["tools"]),3)
        self.assertEqual(json.loads(replies[2]["result"]["content"][0]["text"])["metrics"]["protein"]["mean"],20)
        self.assertFalse(proc.stderr)


if __name__ == "__main__":
    unittest.main()
