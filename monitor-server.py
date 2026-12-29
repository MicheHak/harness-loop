#!/usr/bin/env python3
"""Local monitor server: port reserved by bind(0), quiet access log."""
import argparse
import functools
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from socketserver import TCPServer


PAGE_FILES = ("harness-monitor.html", "assets")
CONTROLS = {"/control/start": "start", "/control/pause": "--pause", "/control/stop": "--stop-now"}
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def find_bash():
    if os.name != "nt":
        return shutil.which("bash")
    # Windows : `bash` tout court peut être celui de WSL, qui ne voit ni les
    # chemins ni les processus du harness. Git Bash se trouve à partir de git.
    for parent in Path(shutil.which("git") or "").parents:
        if (parent / "bin" / "bash.exe").is_file():
            return str(parent / "bin" / "bash.exe")
    return None


def last_message(output):
    lines = [line.strip() for line in output.decode("utf-8", "replace").splitlines() if line.strip()]
    errors = [line for line in lines if line.startswith("❌")]
    return (errors or lines or ["no message from loop.sh"])[-1][:600]


class LoopControl:
    """Start, pause and stop the loop of one harness folder, through loop.sh only."""

    def __init__(self, root):
        self.root = Path(root)
        self.bash = find_bash()
        self.busy = threading.Lock()

    def lock_info(self):
        try:
            return (self.root / ".lock" / "info").read_text(encoding="utf-8", errors="replace")
        except OSError:
            return ""

    def available(self):
        # parallel.sh a son propre arrêt, et pas de pause.
        return bool(self.bash) and (self.root / "loop.sh").is_file() and "mode=parallel" not in self.lock_info()

    def loop(self, option):
        result = subprocess.run([self.bash, "./loop.sh", option], cwd=str(self.root), stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120, creationflags=NO_WINDOW)
        return result.returncode == 0, last_message(result.stdout), result.stdout.decode("utf-8", "replace")

    def start(self, max_cost):
        if (self.root / ".lock").is_dir():
            # Un verrou laissé par une boucle tuée ; seul le moteur sait le dire.
            if "ORPHANED lock" not in self.loop("--status")[2]:
                return False, "The loop is already running."
            cleared, message, _ = self.loop("--stop")
            if not cleared:
                return False, message
        environment = dict(os.environ)
        # Un plafond écrit en dur dans project.sh écrase la variable ; le réglage à
        # chaud, lu avant le premier tour, a le dernier mot.
        live_cap = self.root / "logs" / "MAX_COST"
        if max_cost:
            environment["MAX_COST"] = str(max_cost)
            live_cap.write_text("{}\n".format(max_cost), encoding="utf-8")
        elif live_cap.exists():
            live_cap.unlink()
        output = self.root / "logs" / "monitor-start.out"
        with output.open("wb") as stream:
            # La boucle doit survivre à la fermeture du monitor et de son terminal.
            process = subprocess.Popen([self.bash, "./loop.sh"], cwd=str(self.root), env=environment,
                                       stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT,
                                       start_new_session=os.name != "nt",
                                       creationflags=NO_WINDOW | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0))
        # Sans wait(), une boucle tuée resterait un zombie, donc « vivante » pour le moteur.
        threading.Thread(target=process.wait, daemon=True).start()
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            if process.poll() is not None:
                return process.returncode == 0, last_message(output.read_bytes())
            # Avant son PID, le verrou passerait pour orphelin : une pause serait refusée.
            if "pid=" in self.lock_info():
                return True, ""
            time.sleep(0.1)
        return False, "The loop has not started after 60 s, see logs/monitor-start.out."

    def run(self, action, max_cost=None):
        if not self.busy.acquire(blocking=False):
            return False, "Another action is still in progress."
        try:
            return self.start(max_cost) if action == "start" else self.loop(action)[:2]
        except (OSError, subprocess.SubprocessError) as error:
            return False, str(error)
        finally:
            self.busy.release()


class MonitorServer(ThreadingHTTPServer):
    # Windows laisse deux serveurs prendre le même port avec SO_REUSEADDR : le
    # second affichait son URL et la page restait celle du premier.
    allow_reuse_address = os.name != "nt"
    # La page ouvre une dizaine de connexions d'un coup ; la file par défaut est de 5.
    request_queue_size = 64

    def server_bind(self):
        # HTTPServer cherche en plus le nom DNS de l'hôte (getfqdn) : plus de 15 s
        # d'attente au démarrage sur certains Mac, pour un nom qui ne sert pas ici.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client_address):
        # Un onglet fermé en pleine requête n'est pas une panne (#71).
        if not isinstance(sys.exc_info()[1], ConnectionError):
            super().handle_error(request, client_address)


class MonitorHandler(SimpleHTTPRequestHandler):
    # --watch : dossier d'où viennent la page et ses logos, quand les données
    # sont celles d'une autre installation.
    page_root = None
    # Absent, le serveur ne fait que lire : ni bouton, ni commande.
    control = None

    def setup(self):
        super().setup()
        # Windows : au-delà de 64 Ko, un envoi mis en tampon se fige une fois
        # sur trois pendant une vingtaine de secondes, et la page avec. Sans
        # tampon : aucun sur 1 600.
        if os.name == "nt":
            self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 0)

    def translate_path(self, path):
        translated = super().translate_path(path)
        if self.page_root:
            relative = Path(translated).relative_to(self.directory)
            if relative.parts[:1] in ((name,) for name in PAGE_FILES):
                return str(self.page_root / relative)
        return translated

    def send_head(self):
        self.range_remaining = None
        requested = self.headers.get("Range", "")
        # A single byte range is enough for append-only logs. Other forms
        # keep the standard full-response behavior (including directories).
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested)
        path = Path(self.translate_path(self.path))
        if not match or not path.is_file():
            return super().send_head()
        try:
            stream = path.open("rb")
        except OSError:
            return super().send_head()
        size = os.fstat(stream.fileno()).st_size
        start = int(match[1])
        end = min(int(match[2]), size - 1) if match[2] else size - 1
        if start >= size or end < start:
            stream.close()
            self.send_response(416)
            self.send_header("Content-Range", "bytes */{}".format(size))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return None
        stream.seek(start)
        self.range_remaining = end - start + 1
        self.send_response(206)
        self.send_header("Content-Type", self.guess_type(str(path)))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Range", "bytes {}-{}/{}".format(start, end, size))
        self.send_header("Content-Length", str(self.range_remaining))
        self.end_headers()
        return stream

    def copyfile(self, source, outputfile):
        if self.range_remaining is None:
            return super().copyfile(source, outputfile)
        remaining = self.range_remaining
        while remaining:
            block = source.read(min(65536, remaining))
            if not block:
                break
            outputfile.write(block)
            remaining -= len(block)

    def log_message(self, fmt, *args):
        # Les 200/304/404 attendus du polling ne remplissent pas le disque.
        if len(args) > 1 and str(args[1]).isdigit() and int(args[1]) >= 500:
            super().log_message(fmt, *args)

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        super().end_headers()

    def refused(self):
        # A foreign Host means a page from elsewhere reached us (DNS rebinding);
        # a link resolving outside the root would serve any file on the disk.
        port = self.server.server_port
        if self.headers.get("Host", "") not in ("127.0.0.1:%d" % port, "localhost:%d" % port):
            self.send_error(403)
            return True
        roots = [Path(self.directory).resolve()]
        if self.page_root:
            roots += [self.page_root / name for name in PAGE_FILES]
        target = Path(self.translate_path(self.path)).resolve()
        if not any(target == root or root in target.parents for root in roots):
            self.send_error(404)
            return True
        return False

    def do_HEAD(self):
        if not self.refused():
            super().do_HEAD()

    def do_GET(self):
        if self.refused():
            return
        if self.path.split("?", 1)[0] == "/monitor-state.json":
            root = Path(self.directory)
            payload = json.dumps({
                "port": self.server.server_port,
                "locked": (root / ".lock").is_dir(),
                "pausing": (root / ".lock" / "pause").is_file(),
                "controls": bool(self.control and self.control.available()),
            })
            self.send_json(200, payload)
            return
        super().do_GET()

    def send_json(self, status, payload):
        body = payload.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.refused():
            return
        # Un autre site ouvert dans le navigateur peut poster ici ; il ne peut
        # pas mentir sur son Origin.
        if self.headers.get("Origin") != "http://" + self.headers["Host"]:
            self.send_error(403)
            return
        action = CONTROLS.get(self.path)
        if not action or not self.control or not self.control.available():
            self.send_error(404)
            return
        try:
            body = json.loads(self.rfile.read(min(int(self.headers.get("Content-Length") or 0), 1000)) or b"{}")
            max_cost = body.get("max_cost")
            if max_cost is not None and not (type(max_cost) in (int, float) and 0 < max_cost < 1e6):
                raise ValueError
        except (ValueError, AttributeError):
            self.send_error(400)
            return
        done, message = self.control.run(action, max_cost)
        self.send_json(200 if done else 409, json.dumps({"message": message}))


def serve(directory, port=0):
    root = Path(directory).resolve()
    if not (root / "harness-monitor.html").is_file():
        raise ValueError("harness-monitor.html is missing from the requested folder")

    class ControlHandler(MonitorHandler):
        control = LoopControl(root)

    handler = functools.partial(ControlHandler, directory=str(root))
    # Le socket reste ouvert entre l'allocation du port et serve_forever.
    with MonitorServer(("127.0.0.1", port), handler) as server:
        logs = root / "logs"
        logs.mkdir(exist_ok=True)
        state = logs / "monitor.state"
        own_state = "port={}\npid={}\nurl=http://127.0.0.1:{}/harness-monitor.html\n".format(
            server.server_port, os.getpid(), server.server_port)
        temporary = logs / ("monitor.state.part." + str(os.getpid()))
        temporary.write_text(own_state, encoding="utf-8")
        os.replace(temporary, state)
        print("http://127.0.0.1:{}/harness-monitor.html".format(server.server_port), flush=True)
        # Un arrêt par signal (kill, terminal fermé) passe par `finally` : sans
        # quoi monitor.state gardait un port mort (#30).
        # shortcut: un kill -9 ou un TerminateProcess Windows ne s'attrape pas ;
        # l'état reste alors périmé jusqu'au prochain lancement, qui le réécrit.
        for name in ("SIGTERM", "SIGHUP", "SIGBREAK"):
            if hasattr(signal, name):
                signal.signal(getattr(signal, name), lambda *_: sys.exit(0))
        try:
            server.serve_forever()
        finally:
            # Un second serveur peut avoir publié son propre port entre-temps.
            try:
                if state.read_text(encoding="utf-8") == own_state:
                    state.unlink()
            except OSError:
                pass


def watch(directory, port=0):
    """Show another harness folder with this folder's page. Writes nothing there."""
    root = Path(directory).resolve()
    # Tout le dossier est servi : un dossier de projet ne doit pas passer pour
    # un harness. Vide, --watch viserait le dossier courant.
    if not directory or not all((root / name).is_file() for name in ("TODO.md", "loop.sh")):
        raise ValueError("--watch needs a harness folder (TODO.md and loop.sh not found)")

    class WatchHandler(MonitorHandler):
        page_root = Path(__file__).resolve().parent

    handler = functools.partial(WatchHandler, directory=str(root))
    with MonitorServer(("127.0.0.1", port), handler) as server:
        print("http://127.0.0.1:{}/harness-monitor.html".format(server.server_port), flush=True)
        server.serve_forever()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", default=str(Path(__file__).resolve().parent))
    parser.add_argument("--port", type=int, default=0, help="0: free port assigned by the system")
    parser.add_argument("--watch", metavar="FOLDER",
                        help="read another harness folder with this page, without writing anything to it")
    args = parser.parse_args()
    try:
        if args.watch is not None:
            watch(args.watch, args.port)
        else:
            serve(args.directory, args.port)
    except KeyboardInterrupt:
        pass
