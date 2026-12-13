# Selected reports in OpenBot

Open Trends → Custom report, choose dates and metrics, then choose View report → Prepare for OpenBot. Review the preview before copying it to a chat of your choice. Copy stays on that device's clipboard for up to five minutes. A report sent to a chat remains in its chat history. No live dashboard, credentials or database access are required.

The local Python 3.10+ server runs over standard input and output. Use `python3 -I -B scripts/log_reports_mcp.py` as the command from the project directory. It does not write files, fetch external data or save diary entries. It accepts the selected report as JSON text in the `report` argument.

| Tool | Example request |
|---|---|
| `log_report_summary` | Summarize the recorded days and flag missing data. |
| `log_compare_periods` | For a 14-day report, compare the first and last 7 days with `days` set to 7. |
| `log_recipe_portion` | Pass the whole ingredient amounts as calories and grams of protein, carbs, fat and fiber, plus batch yield and requested servings. Omitted values stay unknown. |

Run `python3 -m unittest discover -s tests -p 'test_log_reports.py'` from the repository root. The protocol tests run offline with synthetic data.
