#!/usr/bin/env python3
"""Tests locaux, sans accès fournisseur ni dépendance externe."""
import json
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import unittest
from urllib.request import urlopen
from urllib.error import HTTPError


class MonitorServerTest(unittest.TestCase):
    def test_reserved_ports_quiet_logs_and_pause(self):
        script = str(Path(__file__).with_name("monitor-server.py"))
        with tempfile.TemporaryDirectory(prefix="harness-monitor-test-") as temporary:
            root = Path(temporary).resolve()
            projects = [root / "project-a", root / "project-b"]
            for index, project in enumerate(projects):
                project.mkdir()
                (project / "harness-monitor.html").write_text("monitor-" + str(index), encoding="utf-8")
            processes = []
            try:
                urls = []
                for index, project in enumerate(projects):
                    process = subprocess.Popen([sys.executable, script, "--directory", str(project)],
                                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                    processes.append(process)
                    output = queue.Queue()
                    threading.Thread(target=lambda p=process, q=output: q.put(p.stdout.readline()), daemon=True).start()
                    url = output.get(timeout=15).strip()
                    self.assertTrue(url.startswith("http://127.0.0.1:"), url)
                    urls.append(url)
                    self.assertEqual(urlopen(url, timeout=5).read(), ("monitor-" + str(index)).encode())
                self.assertNotEqual(urls[0], urls[1])
                for index, project in enumerate(projects):
                    saved = (project / "logs/monitor.state").read_text()
                    self.assertIn(urls[index], saved)
                    self.assertNotIn(urls[1 - index], saved)
                endpoint = urls[0].replace("harness-monitor.html", "monitor-state.json")
                self.assertFalse(json.load(urlopen(endpoint, timeout=5))["locked"])
                (projects[0] / ".lock").mkdir()
                (projects[0] / ".lock/pause").touch()
                state = json.load(urlopen(endpoint, timeout=5))
                self.assertTrue(state["locked"] and state["pausing"])
                other_endpoint = urls[1].replace("harness-monitor.html", "monitor-state.json")
                other_state = json.load(urlopen(other_endpoint, timeout=5))
                self.assertFalse(other_state["locked"] or other_state["pausing"])
                self.assertNotEqual(state["port"], other_state["port"])
                try:
                    urlopen(urls[0].replace("harness-monitor.html", "absent"), timeout=5)
                    self.fail("une ressource absente doit répondre 404")
                except HTTPError as error:
                    self.assertEqual(error.code, 404)
                    error.close()
            finally:
                for process in processes:
                    process.terminate()
                    _, errors = process.communicate(timeout=10)
                    self.assertEqual(errors, "")


if __name__ == "__main__":
    unittest.main()
