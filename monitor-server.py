#!/usr/bin/env python3
"""Serveur local du monitor : port réservé par bind(0), accès silencieux."""
import argparse
import functools
import json
import os
from pathlib import Path
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer


class MonitorHandler(SimpleHTTPRequestHandler):
    def log_message(self, fmt, *args):
        # Les 200/304/404 attendus du polling ne remplissent pas le disque.
        if len(args) > 1 and str(args[1]).isdigit() and int(args[1]) >= 500:
            super().log_message(fmt, *args)

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def do_GET(self):
        if self.path.split("?", 1)[0] == "/monitor-state.json":
            root = Path(self.directory)
            payload = json.dumps({
                "port": self.server.server_port,
                "locked": (root / ".lock").is_dir(),
                "pausing": (root / ".lock" / "pause").is_file(),
            }).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        super().do_GET()


def serve(directory, port=0):
    root = Path(directory).resolve()
    if not (root / "harness-monitor.html").is_file():
        raise ValueError("harness-monitor.html absent du dossier demandé")
    handler = functools.partial(MonitorHandler, directory=str(root))
    # Le socket reste ouvert entre l'allocation du port et serve_forever.
    with ThreadingHTTPServer(("127.0.0.1", port), handler) as server:
        logs = root / "logs"
        logs.mkdir(exist_ok=True)
        state = logs / "monitor.state"
        own_state = "port={}\npid={}\nurl=http://127.0.0.1:{}/harness-monitor.html\n".format(
            server.server_port, os.getpid(), server.server_port)
        temporary = logs / ("monitor.state.part." + str(os.getpid()))
        temporary.write_text(own_state, encoding="utf-8")
        os.replace(temporary, state)
        print("http://127.0.0.1:{}/harness-monitor.html".format(server.server_port), flush=True)
        try:
            server.serve_forever()
        finally:
            # Un second serveur peut avoir publié son propre port entre-temps.
            try:
                if state.read_text(encoding="utf-8") == own_state:
                    state.unlink()
            except OSError:
                pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", default=str(Path(__file__).resolve().parent))
    parser.add_argument("--port", type=int, default=0, help="0 : port libre attribué par le système")
    args = parser.parse_args()
    try:
        serve(args.directory, args.port)
    except KeyboardInterrupt:
        pass
