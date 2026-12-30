#!/usr/bin/env python3
"""egress-proxy.py — le mandataire de sortie de la boucle (réglage ALLOWED_HOSTS).

Un proxy HTTP(S) local qui ne laisse passer que les hôtes listés : `CONNECT
hôte:port` pour HTTPS, requêtes en forme absolue pour HTTP. Tout autre hôte
reçoit un 403 qui dit pourquoi, et chaque connexion est consignée (ALLOW / DENY)
dans le journal, que la boucle relit après chaque tour.

Ce n'est PAS une barrière : seuls les outils qui honorent HTTPS_PROXY passent
par ici, et un agent peut s'en passer (socket brute, `unset`, Docker). C'est un
garde-fou contre l'accident, qui laisse une trace. La vraie barrière est un
pare-feu de sortie sur la VM (voir MANUAL.md).

Usage : egress-proxy.py --port-file F --log F --watch DIR hôte [hôte …]
Il s'arrête de lui-même quand DIR (le verrou de la boucle) disparaît ou change de main.
"""
import argparse
import os
import select
import socket
import socketserver
import sys
import threading
import time

LOCK = threading.Lock()


def log(path, verdict, target):
    with LOCK, open(path, "a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')}\t{verdict}\t{target}\n")


def split_target(target, default_port):
    """« hôte:port », « [v6]:port » ou « hôte » → (hôte, port)."""
    if target.startswith("["):
        host, _, rest = target[1:].partition("]")
        port = rest[1:] if rest.startswith(":") else ""
    elif target.count(":") == 1:
        host, _, port = target.partition(":")
    else:
        host, port = target, ""
    return host.lower().rstrip("."), int(port) if port.isdigit() else default_port


def pipe(a, b):
    socks = [a, b]
    while True:
        ready, _, broken = select.select(socks, [], socks, 600)
        if broken or not ready:
            return
        for s in ready:
            data = s.recv(65536)
            if not data:
                return
            (b if s is a else a).sendall(data)


class Handler(socketserver.BaseRequestHandler):
    def refuse(self, host):
        body = (f"harness egress proxy: {host} is not in ALLOWED_HOSTS "
                "(harness/project.sh) - request refused\n").encode()
        self.request.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\n"
                             b"Connection: close\r\nContent-Length: "
                             + str(len(body)).encode() + b"\r\n\r\n" + body)

    def handle(self):
        conn = self.request
        conn.settimeout(30)
        head = b""
        while b"\r\n\r\n" not in head and len(head) < 65536:
            chunk = conn.recv(4096)
            if not chunk:
                return
            head += chunk
        conn.settimeout(None)
        line, _, rest = head.partition(b"\r\n")
        try:
            method, uri, version = line.decode("latin-1").split(" ", 2)
        except ValueError:
            return
        if method.upper() == "CONNECT":
            host, port = split_target(uri, 443)
        elif uri.lower().startswith("http://"):
            authority, slash, path = uri[7:].partition("/")
            host, port = split_target(authority, 80)
            line = f"{method} {slash}{path} {version}".encode("latin-1")
        else:
            return
        if host not in self.server.allowed:
            log(self.server.log_path, "DENY", f"{host}:{port}")
            self.refuse(host)
            return
        log(self.server.log_path, "ALLOW", f"{host}:{port}")
        try:
            upstream = socket.create_connection((host, port), timeout=30)
        except OSError:
            conn.sendall(b"HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n")
            return
        upstream.settimeout(None)
        with upstream:
            if method.upper() == "CONNECT":
                conn.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            else:
                upstream.sendall(line + b"\r\n" + rest)
            pipe(conn, upstream)


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def handle_error(self, request, client_address):
        # Un client ou un hôte qui coupe n'est pas une panne du proxy.
        if not isinstance(sys.exc_info()[1], ConnectionError):
            super().handle_error(request, client_address)


def lock_stamp(watch):
    """La date de DIR/info, écrit une fois par session : elle dit QUI tient le verrou."""
    try:
        return os.stat(os.path.join(watch, "info")).st_mtime_ns
    except OSError:
        return None


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--port-file", required=True)
    p.add_argument("--log", required=True)
    p.add_argument("--watch", required=True)
    p.add_argument("hosts", nargs="+")
    a = p.parse_args()
    born = lock_stamp(a.watch)
    server = Server(("127.0.0.1", 0), Handler)
    server.allowed = {h.lower().strip("[]").rstrip(".") for h in a.hosts}
    server.log_path = a.log
    threading.Thread(target=server.serve_forever, daemon=True).start()
    tmp = a.port_file + ".part"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(f"{server.server_address[1]}\n")
    os.replace(tmp, a.port_file)
    # Orphelin d'une boucle tuée sans ménage : le verrou parti, on part aussi. Une relance
    # peut le reprendre entre deux regards : le verrou d'une autre boucle n'est plus le nôtre.
    while os.path.isdir(a.watch) and lock_stamp(a.watch) in (born, None):
        time.sleep(1)
    sys.exit(0)


if __name__ == "__main__":
    main()
