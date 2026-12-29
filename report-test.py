#!/usr/bin/env python3
"""Test of report.py on an inline campaign: two sessions, a parallel worker's
rows appended (a third session) (same session minute, turn numbers restarting), review rounds up
to the cap, an unavailable review, a flake, a quota wait, unpriced calls."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = str(Path(__file__).with_name("report.py"))

RESULT = "subtype=success is_error=False num_turns=5 duration_ms=1000 cost_usd={} session=s provider={} total_tokens={}"
TURNS = "\n".join([
    # session A: a quota-failed attempt without result line, then the real one
    "2026-01-01 10:00:00\tT1\tessai1\t3s\trc=1\t— task=T1 campaign_session=0101-1000",
    "2026-01-01 10:00:01\tT1\tQUOTA\twaiting 60s (1/12)",
    "2026-01-01 10:01:00\tT1\tessai2\t9s\trc=0\t" + RESULT.format("1.00", "anthropic", 100) + " task=T1 campaign_session=0101-1000",
    "2026-01-01 10:01:10\tT1\tFLAKE\tred on run 1, green on run 2 (turn 1)",
    "2026-01-01 10:01:11\tT1\tVERIFY\tduree=10s verdict=flake runs=2 contexte=turn-1",
    "2026-01-01 10:01:12\tT1\tREVIEW\tmodel=opus " + RESULT.format("0.10", "anthropic", 10),
    "2026-01-01 10:01:13\tT1\tAUDIT\ttask=T1 examen=1/2 retouches=2 verdict=retouches reviewers=claude duree=4s",
    # the fix turn keeps the reviewed task
    "2026-01-01 10:02:00\tT2\tessai1\t9s\trc=0\t" + RESULT.format("2.00", "anthropic", 200) + " task=T1 campaign_session=0101-1000",
    "2026-01-01 10:02:10\tT2\tVERIFY\tduree=5s verdict=vert runs=1 contexte=turn-2",
    "2026-01-01 10:02:11\tT2\tREVIEW\tmodel=opus " + RESULT.format("0.10", "anthropic", 10),
    # session B: turn restarts at 1
    "2026-01-02 09:00:00\tT1\tessai1\t9s\trc=0\t" + RESULT.format("0.50", "anthropic", 50) + " task=T2 campaign_session=0102-0900",
    "2026-01-02 09:00:10\tT1\tTESTS-DROP\ttask=T2 5→3 declared",
    "2026-01-02 09:00:11\tT1\tSANS-TEST\tabc1234 harness: task T2",
    "2026-01-02 09:00:12\tT1\tREVIEW\tmodel=default " + RESULT.format("?", "openai", "?"),
    # a parallel worker's rows, appended: same session minute, same turn number
    "2026-01-02 09:00:00\tT1\tessai1\t9s\trc=0\t" + RESULT.format("0.25", "openai", 25) + " task=T3 campaign_session=0102-0900",
    "2026-01-02 09:00:20\tT1\tREVIEW\tmodel=opus " + RESULT.format("0.05", "anthropic", 5),
    "2026-01-02 09:00:30\tT1\tARRET\t—\trc=130\tstop=avant-verification task=T3 sha=— campaign_session=0102-0900",
]) + "\n"

AUDIT = "\n".join([
    "2026-01-01 10:01:13\tT1\tT1\texamen=1/2\tretouches=2\tverdict=retouches\treviewers=claude\tcost_usd=0.10",
    "2026-01-01 10:02:12\tT2\tT1\texamen=2/2\tretouches=1\tverdict=retouches\treviewers=claude\tcost_usd=0.10",
    "2026-01-02 09:00:13\tT1\tT2\texamen=—\tretouches=—\tverdict=indisponible\treviewers=codex\tcost_usd=?",
    "2026-01-02 09:00:21\tT1\tT3+T4\texamen=1/2\tretouches=0\tverdict=clean\treviewers=claude\tcost_usd=0.05",
]) + "\n"


def run(*args):
    out = subprocess.run([sys.executable, SCRIPT] + list(args), capture_output=True, text=True, encoding="utf-8")
    return out.returncode, out.stdout, out.stderr


class ReportTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="harness-report-test-")
        root = Path(self.tmp.name)
        self.harness = root / "a" / "harness"
        (self.harness / "logs").mkdir(parents=True)
        (self.harness / "logs" / "turns.tsv").write_text(TURNS, encoding="utf-8")
        (self.harness / "logs" / "audit.tsv").write_text(AUDIT, encoding="utf-8")
        (self.harness / "TODO.md").write_text("- [x] **[T1]** one\n- [ ] **[T2]** two\n", encoding="utf-8")
        (self.harness / "TODO-archive.md").write_text("- [x] **[T0]** archived\n", encoding="utf-8")
        # a historical campaign: turns.tsv only, no notes, no audit.tsv
        self.old = root / "b" / "harness"
        (self.old / "logs").mkdir(parents=True)
        (self.old / "logs" / "turns.tsv").write_text(
            "2025-01-01 10:00:00\tT1\tessai1\t9s\trc=0\t" + RESULT.format("0.30", "openai", 30) + "\n", encoding="utf-8")

    def tearDown(self):
        self.tmp.cleanup()

    def test_metrics(self):
        code, out, err = run(str(self.harness), "--json")
        self.assertEqual(code, 0, err)
        m = json.loads(out)[0]
        expected = {
            "sessions": 3, "tasks_worked": 3, "tasks_ticked": 2,
            "attempts": 5, "turns": 4,           # the worker's T1 is not session B's T1
            "unpriced_calls": 2, "flakes": 1, "verify_s": 15, "verify_runs": 3,
            "quota_waits": 1, "quota_wait_s": 60, "declared_test_drops": 1,
            "commits_without_test": 1, "stops_on_request": 1,
            "reviews": 3, "tasks_reviewed": 3, "first_reviews": 2, "first_pass_clean": 1,
            "first_pass_clean_rate": 0.5, "review_rounds_per_task": 1.0, "fixes_per_task": 1.0,
            "unavailable_reviews": 1, "tasks_hit_max_rounds": 1,
        }
        for key, value in expected.items():
            self.assertEqual(m[key], value, key)
        self.assertAlmostEqual(m["attempts_per_task"], 5 / 3, places=3)
        self.assertAlmostEqual(m["turns_per_task"], 4 / 3, places=3)
        self.assertEqual(m["execution"], {"calls": 5, "cost_usd": 3.75, "unpriced": 1, "tokens": 375, "unmeasured": 1})
        self.assertEqual(m["review"], {"calls": 4, "cost_usd": 0.25, "unpriced": 1, "tokens": 25, "unmeasured": 1})
        self.assertAlmostEqual(m["execution_per_task"]["cost_usd"], 1.25, places=3)
        self.assertEqual(sorted(m["by_provider"]), ["?", "anthropic", "openai"])
        self.assertEqual(m["by_provider"]["anthropic"]["cost_usd"], 3.5)
        self.assertEqual(m["by_review_model"]["opus (anthropic)"]["calls"], 3)
        self.assertIsNone(m["by_review_model"]["default (openai)"]["cost_usd"])   # never a made-up 0
        # notes inherit the task of the nearest attempt row above them
        self.assertEqual(m["tasks"]["T1"]["turns"], 2)
        self.assertEqual(m["tasks"]["T1"]["review"]["calls"], 2)
        self.assertEqual(m["tasks"]["T3"]["review"]["cost_usd"], 0.05)
        self.assertIsNone(m["tasks"]["T2"]["review"]["cost_usd"])

    def test_where_the_time_goes(self):
        m = json.loads(run(str(self.harness), "--json")[1])[0]
        # The parallel worker's rows count; an AUDIT row covers its REVIEW calls, a REVIEW
        # row without one (review unavailable) counts for itself.
        self.assertEqual((m["agent_s"], m["verify_s"], m["review_s"]), (39, 15, 7))
        self.assertEqual(m["time_share"], {"agent": 0.6393, "verify": 0.2459, "review": 0.1148})
        text = run(str(self.harness))[1].splitlines()
        for label, cell in (("agent time", "39 s, 64%"), ("verify time", "15 s, 25% (3 runs)"), ("review time", "7 s, 11%")):
            row = next(line for line in text if line.startswith(label))
            self.assertTrue(row.endswith(cell), row)
        # an engine that timed no verification: a share would be invented
        old = json.loads(run(str(self.old), "--json")[1])[0]
        self.assertEqual((old["agent_s"], old["review_s"], old["time_share"]), (9, None, None))

    def test_unstable_test_turn_is_not_a_task(self):
        with open(str(self.harness / "logs" / "turns.tsv"), "a", encoding="utf-8") as stream:
            stream.write("2026-01-03 08:01:00\tT1\tessai1\t9s\trc=0\t" + RESULT.format("0.40", "anthropic", 40)
                         + " task=unstable-tests campaign_session=0103-0800\n")
        with open(str(self.harness / "logs" / "audit.tsv"), "a", encoding="utf-8") as stream:
            for task in ("unstable-tests", "?"):
                stream.write("2026-01-03 08:02:00\tT1\t" + task + "\texamen=1/2\tretouches=0\tverdict=clean\treviewers=claude\tcost_usd=0.05\n")
        m = json.loads(run(str(self.harness), "--json")[1])[0]
        self.assertEqual((m["sessions"], m["tasks_worked"], m["tasks_reviewed"]), (4, 3, 3))
        self.assertEqual((m["reviews"], m["execution"]["cost_usd"]), (5, 4.15))   # its cost still counts
        self.assertIn("unstable-tests", m["tasks"])

    def test_logs_dir_and_history(self):
        _, by_harness, _ = run(str(self.harness), "--json")
        _, by_logs, _ = run(str(self.harness / "logs"), "--json")
        a, b = json.loads(by_harness)[0], json.loads(by_logs)[0]
        a.pop("campaign"), b.pop("campaign")
        self.assertEqual(a, b)
        old = json.loads(run(str(self.old), "--json")[1])[0]
        for key in ("verify_s", "reviews", "first_pass_clean_rate", "tasks_ticked"):
            self.assertIsNone(old[key], key)
        self.assertIsNone(old["review"]["cost_usd"])

    def test_second_campaign_in_the_same_project(self):
        with open(str(self.harness / "logs" / "turns.tsv"), "a", encoding="utf-8") as stream:
            stream.write("2026-02-01 08:00:00\tT0\tCAMPAIGN\tv2\tv1\n"
                         "2026-02-01 08:01:00\tT1\tessai1\t9s\trc=0\t" + RESULT.format("0.40", "anthropic", 40)
                         + " task=T1 campaign_session=0201-0800\n")
        with open(str(self.harness / "logs" / "audit.tsv"), "a", encoding="utf-8") as stream:
            stream.write("2026-02-01 08:02:00\tT1\tT1\texamen=1/2\tretouches=0\tverdict=clean\treviewers=claude\tcost_usd=0.05\n")
        code, out, err = run(str(self.harness), "--json")
        self.assertEqual(code, 0, err)
        first, second = json.loads(out)
        self.assertTrue(first["campaign"].endswith("« v1 »") and second["campaign"].endswith("« v2 »"))
        self.assertEqual((first["attempts"], first["reviews"], first["tasks_ticked"]), (5, 3, None))
        self.assertEqual((second["attempts"], second["turns"], second["tasks_reviewed"]), (1, 1, 1))
        self.assertEqual((second["execution"]["cost_usd"], second["first_pass_clean_rate"]), (0.4, 1.0))
        self.assertEqual(second["tasks_ticked"], 2)

    def test_todo_rewritten_for_the_next_campaign(self):
        seal = self.harness / "logs" / "gel.sha"
        todo = self.harness / "TODO.md"
        seal.write_text("sha=0\ncampagne=v1\nfichiers=SPEC.md\ndepuis=2026-01-01 10:00:00\n", encoding="utf-8")
        todo.write_text("# TODO — « v1 »\n- [x] **[T1]** one\n", encoding="utf-8")
        self.assertEqual(json.loads(run(str(self.harness), "--json")[1])[0]["tasks_ticked"], 2)
        # v1 is over, the user has written v2, loop.sh has not started it yet
        todo.write_text("# TODO — « v2 »\n- [ ] **[T1]** other\n", encoding="utf-8")
        self.assertIsNone(json.loads(run(str(self.harness), "--json")[1])[0]["tasks_ticked"])
        row = next(line for line in run(str(self.harness))[1].splitlines() if line.startswith("tasks ticked"))
        self.assertTrue(row.endswith("n/a"), row)
        # nothing recorded to compare with: the count stays
        seal.unlink()
        self.assertEqual(json.loads(run(str(self.harness), "--json")[1])[0]["tasks_ticked"], 1)

    def test_side_by_side_text(self):
        code, out, err = run(str(self.harness), str(self.old))
        self.assertEqual(code, 0, err)
        row = next(line for line in out.splitlines() if line.startswith("first-pass CLEAN rate"))
        self.assertIn("50% (1/2)", row)
        self.assertTrue(row.rstrip().endswith("n/a"), row)
        self.assertIn(str(self.old), out)
        self.assertNotEqual(run(os.path.join(self.tmp.name, "missing"))[0], 0)


if __name__ == "__main__":
    unittest.main()
