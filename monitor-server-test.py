#!/usr/bin/env python3
"""Tests locaux, sans accès fournisseur ni dépendance externe."""
import io
import json
import os
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr
from pathlib import Path
import queue
import runpy
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
from urllib.request import Request, urlopen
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
                log = projects[0] / "logs/large.jsonl"
                log.write_bytes(b"a" * 10000)
                log_url = urls[0].replace("harness-monitor.html", "logs/large.jsonl")
                with urlopen(Request(log_url, headers={"Range": "bytes=9900-"}), timeout=5) as response:
                    self.assertEqual(response.status, 206)
                    self.assertEqual(response.headers["Content-Range"], "bytes 9900-9999/10000")
                    self.assertEqual(response.read(), b"a" * 100)
                with log.open("ab") as stream:
                    stream.write(b"new")
                with urlopen(Request(log_url, headers={"Range": "bytes=10000-"}), timeout=5) as response:
                    self.assertEqual(response.read(), b"new")
                for content, offset in [(b"short", 10003), (b"", 0)]:
                    log.write_bytes(content)
                    with self.assertRaises(HTTPError) as caught:
                        urlopen(Request(log_url, headers={"Range": "bytes={}-".format(offset)}), timeout=5)
                    self.assertEqual(caught.exception.code, 416)
                    self.assertEqual(caught.exception.headers["Content-Range"], "bytes */{}".format(len(content)))
                    caught.exception.close()
                log.write_bytes(b"0123456789")
                with urlopen(Request(log_url, headers={"Range": "bytes=2-4"}), timeout=5) as response:
                    self.assertEqual(response.read(), b"234")
                with urlopen(Request(log_url, headers={"Range": "bytes=2-4"}, method="HEAD"), timeout=5) as response:
                    self.assertEqual(response.status, 206)
                    self.assertEqual(response.headers["Content-Length"], "3")
                    self.assertEqual(response.read(), b"")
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
                # Arrêté proprement, le serveur ne laisse pas de port mort derrière
                # lui (#30). Windows : terminate() est un TerminateProcess, sans signal.
                if os.name != "nt":
                    for project in projects:
                        self.assertFalse((project / "logs/monitor.state").exists())

    def test_watch_uses_own_page_and_writes_nothing(self):
        script = Path(__file__).with_name("monitor-server.py")
        with tempfile.TemporaryDirectory(prefix="harness-monitor-test-") as temporary:
            project = Path(temporary).resolve() / "campaign"
            (project / "logs").mkdir(parents=True)
            (project / "harness-monitor.html").write_text("old page", encoding="utf-8")
            (project / "TODO.md").write_text("- [ ] A1", encoding="utf-8")
            (project / "loop.sh").write_text("campaign engine", encoding="utf-8")
            (project / "logs/monitor.state").write_text("port=1\n", encoding="utf-8")
            before = {str(path): path.stat().st_mtime_ns for path in project.rglob("*")}
            process = subprocess.Popen([sys.executable, str(script), "--watch", str(project)],
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                output = queue.Queue()
                threading.Thread(target=lambda: output.put(process.stdout.readline()), daemon=True).start()
                url = output.get(timeout=15).strip()
                base = url.replace("harness-monitor.html", "")
                self.assertEqual(urlopen(url, timeout=5).read(), script.with_name("harness-monitor.html").read_bytes())
                self.assertIn(b"<svg", urlopen(base + "assets/claude.svg", timeout=5).read())
                self.assertEqual(urlopen(base + "TODO.md", timeout=5).read(), b"- [ ] A1")
                self.assertFalse(json.load(urlopen(base + "monitor-state.json", timeout=5))["locked"])
                self.assertEqual(urlopen(base + "loop.sh", timeout=5).read(), b"campaign engine")
                for escape in ("monitor-server.py", "assets/%2e%2e/monitor-server.py"):
                    with self.assertRaises(HTTPError) as caught:
                        urlopen(base + escape, timeout=5)
                    self.assertEqual(caught.exception.code, 404, escape)
                    caught.exception.close()
            finally:
                process.terminate()
                process.communicate(timeout=10)
            after = {str(path): path.stat().st_mtime_ns for path in project.rglob("*")}
            self.assertEqual(before, after)

    def test_watch_refuses_what_is_not_a_harness_folder(self):
        script = str(Path(__file__).with_name("monitor-server.py"))
        with tempfile.TemporaryDirectory(prefix="harness-monitor-test-") as temporary:
            (Path(temporary) / "TODO.md").write_text("a project", encoding="utf-8")
            for folder in (temporary, ""):
                result = subprocess.run([sys.executable, script, "--watch", folder],
                                        capture_output=True, text=True, timeout=15)
                self.assertNotEqual(result.returncode, 0, repr(folder))
                self.assertIn("--watch needs a harness folder", result.stderr)

    def test_large_files_never_stall(self):
        # Sous Windows, un envoi de plus de 64 Ko se figeait une fois sur trois.
        script = Path(__file__).with_name("monitor-server.py")
        with tempfile.TemporaryDirectory(prefix="harness-monitor-test-") as temporary:
            (Path(temporary) / "TODO.md").write_bytes(b"x" * 131072)
            (Path(temporary) / "loop.sh").touch()
            process = subprocess.Popen([sys.executable, str(script), "--watch", temporary],
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                output = queue.Queue()
                threading.Thread(target=lambda: output.put(process.stdout.readline()), daemon=True).start()
                url = output.get(timeout=15).strip().replace("harness-monitor.html", "TODO.md")
                with ThreadPoolExecutor(8) as pool:
                    sizes = list(pool.map(lambda _: len(urlopen(url, timeout=10).read()), range(80)))
                self.assertEqual(sizes, [131072] * 80)
            finally:
                process.terminate()
                process.communicate(timeout=10)

    def test_dropped_connection_is_quiet_but_errors_are_not(self):
        server_class = runpy.run_path(str(Path(__file__).with_name("monitor-server.py")))["MonitorServer"]
        dropped, failed = threading.Event(), threading.Event()

        def handler(connection, *_):
            try:
                connection.settimeout(10)
                connection.recv(1)
            except ConnectionError:
                dropped.set()
                raise
            failed.set()
            raise ValueError("a real error")

        errors = io.StringIO()
        with redirect_stderr(errors), server_class(("127.0.0.1", 0), handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            for seen, reset in ((dropped, True), (failed, False)):
                client = socket.create_connection(server.server_address, timeout=5)
                if reset:  # SO_LINGER à zéro : fermer envoie un RST, comme un client tué.
                    client.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("hh" if os.name == "nt" else "ii", 1, 0))
                else:
                    client.sendall(b"x")
                client.close()
                self.assertTrue(seen.wait(10))
            # Le fil de la requête écrit sa trace après `seen`, et rien ne l'attend.
            deadline = time.monotonic() + 10
            while "a real error" not in errors.getvalue() and time.monotonic() < deadline:
                time.sleep(0.05)
            server.shutdown()
        self.assertNotIn("ConnectionResetError", errors.getvalue())
        self.assertIn("a real error", errors.getvalue())

    def test_start_makes_no_dns_lookup(self):
        server_class = runpy.run_path(str(Path(__file__).with_name("monitor-server.py")))["MonitorServer"]
        with mock.patch("socket.getfqdn", side_effect=AssertionError("DNS lookup")):
            server_class(("127.0.0.1", 0), None).server_close()

    def test_port_in_use_is_refused(self):
        server_class = runpy.run_path(str(Path(__file__).with_name("monitor-server.py")))["MonitorServer"]
        with server_class(("127.0.0.1", 0), None) as first:
            with self.assertRaises(OSError):
                server_class(("127.0.0.1", first.server_port), None)

    # Un faux loop.sh : ce qui est vérifié ici, c'est ce que le serveur lui demande,
    # et à qui il obéit. Le vrai moteur est joué par selftest.sh.
    FAKE_LOOP = """cd "$(dirname "$0")"
echo "$1 MAX_COST=${MAX_COST:-}" >> calls
case "$1" in
  --status) cat status ;;
  --stop) rm -r .lock ;;
  --pause) touch .lock/pause; echo "pause requested" ;;
  --stop-now) rm -r .lock ;;
  "") [ ! -f broken ] || { echo "❌ project.sh missing"; exit 1; }; mkdir .lock; echo pid=1 > .lock/info ;;
esac
"""

    def test_controls_call_the_loop_and_obey_only_the_page(self):
        script = str(Path(__file__).with_name("monitor-server.py"))
        with tempfile.TemporaryDirectory(prefix="harness-monitor-test-") as temporary:
            root = Path(temporary).resolve()
            (root / "loop.sh").write_text(self.FAKE_LOOP, encoding="utf-8", newline="\n")
            for name in ("harness-monitor.html", "TODO.md"):
                (root / name).touch()
            processes = []

            def open_server(*options):
                process = subprocess.Popen([sys.executable, script, *options],
                                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                processes.append(process)
                output = queue.Queue()
                threading.Thread(target=lambda: output.put(process.stdout.readline()), daemon=True).start()
                return output.get(timeout=15).strip().replace("/harness-monitor.html", "")

            def post(server, action, body=b"", **headers):
                request = Request(server + "/control/" + action, data=body, method="POST",
                                  headers={"Origin": server, **headers})
                try:
                    with urlopen(request, timeout=60) as response:
                        return response.status, json.load(response)["message"]
                except HTTPError as error:
                    with error:
                        return error.code, json.load(error)["message"] if error.code == 409 else ""

            def calls():
                path = root / "calls"
                lines = path.read_text().splitlines() if path.exists() else []
                path.unlink(missing_ok=True)
                return lines

            try:
                server, watcher = open_server("--directory", str(root)), open_server("--watch", str(root))
                self.assertTrue(json.load(urlopen(server + "/monitor-state.json", timeout=5))["controls"])
                self.assertFalse(json.load(urlopen(watcher + "/monitor-state.json", timeout=5))["controls"])
                self.assertEqual(post(watcher, "start")[0], 404)
                self.assertEqual(post(server, "start", Origin="http://evil.example")[0], 403)
                self.assertEqual(post(server, "start", Host="evil.example")[0], 403)
                self.assertEqual(post(server, "rescue")[0], 404)
                for body in (b"[]", b"{", b'{"max_cost": "1"}', b'{"max_cost": 0}', b'{"max_cost": true}', b'{"max_cost": NaN}'):
                    self.assertEqual(post(server, "start", body)[0], 400, body)
                self.assertEqual(calls(), [])

                self.assertEqual(post(server, "start", b'{"max_cost": 7.5}')[0], 200)
                self.assertEqual(calls(), [" MAX_COST=7.5"])
                self.assertEqual((root / "logs/MAX_COST").read_text(), "7.5\n")
                (root / "status").write_text("loop ALIVE: PID 1")
                self.assertEqual(post(server, "start"), (409, "The loop is already running."))
                self.assertEqual(post(server, "pause"), (200, "pause requested"))
                self.assertEqual(post(server, "stop")[0], 200)
                self.assertEqual([line.split()[0] for line in calls()], ["--status", "--pause", "--stop-now"])

                # Une boucle tuée laisse son verrou : le moteur le lève, puis on relance.
                (root / ".lock").mkdir()
                (root / "status").write_text("ORPHANED lock: PID 1 not found")
                self.assertEqual(post(server, "start")[0], 200)
                self.assertEqual([line.split()[0] for line in calls()], ["--status", "--stop", "MAX_COST="])
                self.assertFalse((root / "logs/MAX_COST").exists())
                shutil.rmtree(root / ".lock")
                (root / "broken").touch()
                self.assertEqual(post(server, "start"), (409, "❌ project.sh missing"))

                (root / ".lock").mkdir()
                (root / ".lock/info").write_text("mode=parallel\n")
                self.assertEqual(post(server, "pause")[0], 404)
            finally:
                for process in processes:
                    process.terminate()
                    process.communicate(timeout=10)

    def test_foreign_host_and_escaping_link_are_refused(self):
        script = str(Path(__file__).with_name("monitor-server.py"))
        with tempfile.TemporaryDirectory(prefix="harness-monitor-test-") as temporary:
            root = Path(temporary).resolve()
            project = root / "project"
            (project / "logs").mkdir(parents=True)
            (project / "harness-monitor.html").write_text("monitor", encoding="utf-8")
            secret = root / "secret.txt"
            secret.write_text("credentials", encoding="utf-8")
            try:
                (project / "logs" / "link.txt").symlink_to(secret)
            except OSError:
                self.skipTest("symlinks unavailable on this machine")
            process = subprocess.Popen([sys.executable, script, "--directory", str(project)],
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                output = queue.Queue()
                threading.Thread(target=lambda: output.put(process.stdout.readline()), daemon=True).start()
                url = output.get(timeout=15).strip()
                port = url.split(":")[2].split("/")[0]
                with urlopen(url, timeout=5) as response:
                    self.assertEqual(response.headers["X-Content-Type-Options"], "nosniff")
                for target, headers, code in [
                    (url, {"Host": "evil.example:" + port}, 403),
                    (url.replace("harness-monitor.html", "logs/link.txt"), {}, 404),
                ]:
                    with self.assertRaises(HTTPError) as caught:
                        urlopen(Request(target, headers=headers), timeout=5)
                    self.assertEqual(caught.exception.code, code, target)
                    caught.exception.close()
            finally:
                process.terminate()
                process.communicate(timeout=10)


if __name__ == "__main__":
    unittest.main()
