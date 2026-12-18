import importlib.util
import json
import pathlib
import unittest


def load_server():
    path = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "log-reports-mcp" / "server.py"
    spec = importlib.util.spec_from_file_location("log_reports_server", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class LogReportsMcpTests(unittest.TestCase):
    def setUp(self):
        self.srv = load_server()

    def test_lists_all_five_read_only_tools(self):
        resp = self.srv.respond({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
        names = [t["name"] for t in resp["result"]["tools"]]
        self.assertEqual(
            names,
            ["log_report_summary", "log_compare_periods", "log_recipe_portion", "log_labs_summary", "log_labs_standardize"],
        )

    def test_standardizes_ldl_hba1c_and_refuses_lpa_and_categories(self):
        ldl = self.srv.calculate("log_labs_standardize", {"name": "LDL cholesterol", "value": 3.16, "unit": "mmol/L"})
        self.assertEqual(ldl["loinc"], "13457-7")
        self.assertEqual(ldl["unit"], "mg/dL")
        self.assertTrue(ldl["converted"])
        self.assertAlmostEqual(ldl["value"], 122, delta=1)

        a1c = self.srv.calculate("log_labs_standardize", {"name": "HbA1c", "value": 42, "unit": "mmol/mol"})
        self.assertEqual(a1c["loinc"], "4548-4")
        self.assertAlmostEqual(a1c["value"], 6.0, delta=0.1)

        lpa = self.srv.calculate("log_labs_standardize", {"name": "Lipoprotein (a)", "value": 30, "unit": "mg/dL"})
        self.assertFalse(lpa["converted"])
        self.assertEqual(lpa["unit"], "mg/dL")
        self.assertIn("apo(a)", lpa["note"])

        cat = self.srv.calculate("log_labs_standardize", {"name": "Lipid Panel", "value": 1, "unit": ""})
        self.assertFalse(cat["resolved"])
        self.assertTrue(cat["rejectedAsCategory"])

    def test_standardizes_catalog_loinc_codes_like_names(self):
        for item in self.srv.LAB_ANALYTES:
            with self.subTest(loinc=item["loinc"]):
                args = {"value": 1, "unit": item["unit"]}
                by_name = self.srv.calculate("log_labs_standardize", {**args, "name": item["name"]})
                self.assertEqual(by_name["loinc"], item["loinc"])
                for code in (item["loinc"], f" {item['loinc']} "):
                    by_code = self.srv.calculate("log_labs_standardize", {**args, "name": code})
                    self.assertEqual(by_code, by_name)

    def test_rejects_malformed_or_unknown_loinc_codes(self):
        for name in ("13457.7", "13457 7", "134577", "13457-0"):
            with self.subTest(name=name):
                result = self.srv.calculate("log_labs_standardize", {"name": name, "value": 1, "unit": "mg/dL"})
                self.assertFalse(result["resolved"])

    def test_summarizes_labs_packet_with_deltas_and_page_citations(self):
        packet = {
            "format": "log.labs.v1",
            "exportedOn": "2026-12-15",
            "readings": [
                {"name": "LDL Cholesterol", "loinc": "13457-7", "panel": "Lipids", "day": "2026-03-14",
                 "value": 122, "unit": "mg/dL", "status": "high", "source": "Quest Diagnostics", "page": 1},
                {"name": "LDL Cholesterol", "loinc": "13457-7", "panel": "Lipids", "day": "2026-09-18",
                 "value": 92, "unit": "mg/dL", "status": "normal", "source": "LabCorp", "page": 1},
                {"name": "Vitamin D, 25-OH", "loinc": "1989-3", "panel": "Vitamins & Iron", "day": "2026-09-18",
                 "value": 24.5, "unit": "ng/mL", "status": "low", "source": "LabCorp", "page": 2},
            ],
        }
        out = self.srv.calculate("log_labs_summary", {"labs": json.dumps(packet)})
        self.assertEqual(out["biomarkerCount"], 2)
        self.assertEqual(out["outOfRangeCount"], 1)
        ldl = next(b for b in out["biomarkers"] if b["loinc"] == "13457-7")
        self.assertEqual(ldl["deltaVsPrevious"], -30)
        self.assertEqual(ldl["citation"], "LabCorp p.1")
        vitd = out["outOfRange"][0]
        self.assertEqual(vitd["citation"], "LabCorp p.2")


if __name__ == "__main__":
    unittest.main()
