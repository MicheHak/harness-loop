#!/usr/bin/env python3
"""process-tree.py — l'arbre de processus d'un appel d'agent, ou d'un ouvrier.

Un processus lancé en arrière-plan survit à celui qui l'a lancé, et plus rien ne
dit alors d'où il vient. `watch` photographie donc l'arbre PENDANT que la racine
vit, puis arrête sur demande ce qu'il en reste. Il n'arrête QUE ce dont la
descendance est prouvée : parent (ou chef de groupe) déjà reconnu comme étant de
l'arbre, et heure de naissance qui écarte un PID redonné. La racine aussi se prouve :
fille d'OWNER, née entre le lancement et la photographie. Jamais un nom, une ligne
de commande ni un dossier. Dans le doute il n'arrête pas : ce qu'un shell mort entre
deux photographies a détaché, hors de tout groupe connu, lui échappe.

Usage : process-tree.py watch BASE OWNER ROOT SHELL_ROOT TIMEOUT
          BASE.launch, créé juste avant ROOT, date le lancement. Écrit BASE.ready quand
          la racine est reconnue ; à l'apparition de BASE.stop, arrête ce qui reste et
          écrit BASE.left (« état<TAB>PID<TAB>nom », état stopped, alive, ou unproven :
          vu, pas arrêté). OWNER mort ou BASE.launch retiré, il part sans rien arrêter.
        process-tree.py inside DIR
          « PID nom » de chaque processus dont le dossier courant est dans DIR.
Sous Windows, OWNER et ROOT sont des PID Windows, SHELL_ROOT le PID MSYS de ROOT.
"""
import collections
import os
import signal
import subprocess
import sys
import time

INTERVAL = 2.0   # entre deux photographies
WINDOWS = os.name == "nt"

# pid : celui du système ; shell, shell_parent, group : ceux de `ps`, les mêmes hors de Windows.
Row = collections.namedtuple("Row", "parent shell shell_parent group birth name")


def output(*command):
    flags = {"creationflags": 0x08000000} if WINDOWS else {}   # sans fenêtre de console
    try:
        return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=30, check=False,
                              env=dict(os.environ, LC_ALL="C"), **flags).stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return ""


if WINDOWS:
    import ctypes
    from ctypes import wintypes

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    ntdll = ctypes.WinDLL("ntdll")

    class Entry(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("usage", wintypes.DWORD), ("pid", wintypes.DWORD),
                    ("heap", ctypes.c_size_t), ("module", wintypes.DWORD), ("threads", wintypes.DWORD),
                    ("parent", wintypes.DWORD), ("priority", wintypes.LONG), ("flags", wintypes.DWORD),
                    ("name", wintypes.WCHAR * 260)]

    kernel32.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
    kernel32.OpenProcess.restype = wintypes.HANDLE
    for _name in ("Process32FirstW", "Process32NextW"):
        getattr(kernel32, _name).argtypes = [wintypes.HANDLE, ctypes.POINTER(Entry)]
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
    kernel32.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(ctypes.c_ulonglong)] * 4
    kernel32.ReadProcessMemory.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_void_p,
                                           ctypes.c_size_t, ctypes.c_void_p]
    ntdll.NtQueryInformationProcess.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                                wintypes.ULONG, ctypes.c_void_p]
    TERMINATE, READ, QUERY, LIMITED, SYNCHRONIZE = 0x1, 0x10, 0x400, 0x1000, 0x100000

    def native_table():
        table, entry = {}, Entry()
        entry.size = ctypes.sizeof(Entry)
        snapshot = kernel32.CreateToolhelp32Snapshot(2, 0)
        more = kernel32.Process32FirstW(snapshot, ctypes.byref(entry))
        while more:
            table[entry.pid] = (entry.parent, entry.name)
            more = kernel32.Process32NextW(snapshot, ctypes.byref(entry))
        kernel32.CloseHandle(snapshot)
        return table

    def rows():
        shells = {}
        for line in output("ps", "-el").splitlines():
            fields = line.split()
            if fields and not fields[0].isdigit():
                fields = fields[1:]   # une lettre d'état peut précéder le PID
            if len(fields) > 3 and all(f.isdigit() for f in fields[:4]):
                shells[int(fields[3])] = tuple(int(f) for f in fields[:3])
        if not shells:
            return {}   # sans `ps`, ni groupe ni parent MSYS : photographie ratée
        return {pid: Row(parent, *shells.get(pid, (None, None, None)), birth=None, name=name)
                for pid, (parent, name) in native_table().items()}

    class Process:
        """Une poignée ouverte : tant qu'on la tient, Windows ne redonne pas ce PID."""

        def __init__(self, pid, row):
            self.pid, self.name = pid, row.name
            self.handle = (kernel32.OpenProcess(LIMITED | SYNCHRONIZE | TERMINATE, False, pid)
                           or kernel32.OpenProcess(LIMITED | SYNCHRONIZE, False, pid))
            times = [ctypes.c_ulonglong() for _ in range(4)]
            if not self.handle or not kernel32.GetProcessTimes(self.handle, *map(ctypes.byref, times)):
                self.close()
                raise ProcessLookupError(pid)
            self.birth = times[0].value / 1e7 - 11644473600   # FILETIME → epoch

        def close(self):
            if self.handle:
                kernel32.CloseHandle(self.handle)
                self.handle = None

        def alive(self, _table=None):
            return kernel32.WaitForSingleObject(self.handle, 0) != 0

        def stop(self, _force):
            kernel32.TerminateProcess(self.handle, 1)

    def current_directory(pid):
        """Le dossier courant d'un processus, lu dans son PEB (64 bits) ; None s'il se refuse."""
        handle = kernel32.OpenProcess(QUERY | READ, False, pid)
        if not handle:
            return None

        def read(address, size):
            data = ctypes.create_string_buffer(size)
            if not kernel32.ReadProcessMemory(handle, address, data, size, None):
                raise OSError
            return data.raw

        try:
            basic = (ctypes.c_size_t * 6)()
            if ntdll.NtQueryInformationProcess(handle, 0, basic, ctypes.sizeof(basic), None) != 0:
                return None
            parameters = int.from_bytes(read(basic[1] + 0x20, 8), "little")
            path = read(parameters + 0x38, 16)
            return read(int.from_bytes(path[8:], "little"),
                        int.from_bytes(path[:2], "little")).decode("utf-16-le")
        except (OSError, UnicodeDecodeError):
            return None
        finally:
            kernel32.CloseHandle(handle)

    def directories():
        for pid, (_parent, name) in native_table().items():
            yield pid, name, current_directory(pid)
else:
    def rows():
        table = {}
        if os.path.exists("/proc/self/stat"):
            tick = os.sysconf("SC_CLK_TCK")
            for pid in filter(str.isdigit, os.listdir("/proc")):
                try:
                    with open(f"/proc/{pid}/stat", encoding="utf-8", errors="replace") as f:
                        head, _, tail = f.read().rpartition(")")
                except OSError:
                    continue
                fields = tail.split()
                if fields[0] not in "ZX":   # un zombie est mort
                    table[int(pid)] = (int(fields[1]), int(fields[2]), int(fields[19]) / tick, head.partition("(")[2])
        else:
            for line in output("ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat=",
                               "-o", "lstart=", "-o", "ucomm=").splitlines():
                f = line.split(None, 9)
                if len(f) == 10 and f[3][0] != "Z":
                    born = time.mktime(time.strptime(" ".join(f[4:9]), "%a %b %d %H:%M:%S %Y"))
                    table[int(f[0])] = (int(f[1]), int(f[2]), born, f[9].strip())
        return {pid: Row(parent, pid, parent, group, birth, name)
                for pid, (parent, group, birth, name) in table.items()}

    class Process:
        def __init__(self, pid, row):
            self.pid, self.name, self.birth = pid, row.name, row.birth

        def close(self):
            pass

        def alive(self, table):
            return self.pid in table and table[self.pid].birth == self.birth

        def stop(self, force):
            try:
                os.kill(self.pid, signal.SIGKILL if force else signal.SIGTERM)
            except OSError:
                pass

    def directories():
        if os.path.isdir("/proc/self"):
            for pid in filter(str.isdigit, os.listdir("/proc")):
                try:
                    yield int(pid), open(f"/proc/{pid}/comm", encoding="utf-8").read().strip(), os.readlink(f"/proc/{pid}/cwd")
                except OSError:
                    continue
            return
        pid = name = None
        for line in output("lsof", "-a", "-d", "cwd", "-F", "pcn").splitlines():
            if line[0] == "p":
                pid = int(line[1:])
            elif line[0] == "c":
                name = line[1:]
            elif line[0] == "n":
                yield pid, name, line[1:]


class Tree:
    def __init__(self, root, shell_root, owner, launched):
        now = time.time()
        self.table = table = rows()
        # Ni soi-même ni un ancêtre (la boucle, son terminal), quoi que dise une photographie.
        self.spared, pid = {0, 1}, os.getpid()
        while pid in table and pid not in self.spared:
            self.spared.add(pid)
            pid = table[pid].parent
        if root in self.spared or root not in table or table[root].shell != shell_root or table[root].parent != owner:
            raise ProcessLookupError(root)
        process = Process(root, table[root])
        # Hors de Windows, parent et PID viennent d'une même lecture, et la naissance n'est
        # pas toujours une heure. Deux secondes : la précision d'un système de fichiers FAT.
        if WINDOWS and not launched - 2 <= process.birth <= now:
            process.close()
            raise ProcessLookupError(root)
        self.known, self.groups, self.lost = {root: process}, set(), set()
        self.newborn = self.blind = False
        self.unproven = []   # (pid, nom) : dans un groupe qui a été des nôtres, sans preuve

    def look(self):
        """Une photographie : rattache les nouveaux venus, rend les vivants, parents d'abord."""
        now = time.time()
        # Mort AVANT la photographie : ses enfants y sont tous, on le lâchera après.
        ended = [p for p in self.known if WINDOWS and not self.known[p].alive()]
        table = rows()
        self.blind = os.getpid() not in table
        if self.blind:   # photographie ratée : elle ne prouve ni une fin, ni une descendance
            return sorted((k for k in self.known.values() if k.alive(self.table)), key=lambda k: k.birth)
        if not WINDOWS:
            self.known = {p: k for p, k in self.known.items() if k.alive(table)}
        self.newborn, foreign = False, set(self.spared)

        def spread(by_group):
            grew = True
            while grew:
                grew = False
                shells = {table[p].shell for p in self.known if p in table} - {None}
                for pid, row in table.items():
                    if pid in self.known or pid in foreign:
                        continue
                    native = row.parent in self.known
                    if not (native or row.shell_parent in shells or (by_group and row.group in self.groups)):
                        continue
                    try:
                        process = Process(pid, row)
                    except ProcessLookupError:
                        foreign.add(pid)
                        continue
                    # Né après le début de la photographie : le PID a pu changer de main entre les
                    # deux. Né avant son parent : c'est l'orphelin d'un ancien porteur de ce PID.
                    if WINDOWS and process.birth > now:
                        self.newborn = True
                    elif not (native and process.birth < self.known[row.parent].birth):
                        self.known[pid] = process
                        grew = True
                        continue
                    process.close()
                    foreign.add(pid)
                self.groups |= {row.group for p, row in table.items() if p in self.known and row.group == row.shell} - {None}

        spread(False)
        # Un numéro de groupe reste le nôtre tant qu'un membre connu y vit : après, il a pu être
        # redonné. Avec un chef vivant hors de l'arbre, c'est même certain.
        given = {row.shell for p, row in table.items() if p not in self.known}
        held = {table[p].group for p in self.known if p in table and p not in ended}
        self.lost = (self.lost | self.groups) - held - given
        self.groups = (self.groups & held) - given
        spread(True)
        self.unproven = [(p, row.name) for p, row in table.items()
                         if row.group in self.lost and p not in self.known and p not in foreign]
        for pid in ended:
            self.known.pop(pid).close()
        self.table = table
        return sorted((k for k in self.known.values() if k.alive(table)), key=lambda k: k.birth)


def sweep(tree, timeout):
    """Arrête ce qui reste ; rend {pid: nom} arrêtés et la liste de ce qui vit encore.
    Lève RuntimeError si la fin ne peut pas être constatée."""
    stopped = {}
    # Une seconde pour finir seul : un CLI qui sort ferme ses serveurs juste après lui.
    polite = time.monotonic() + 1
    hard = polite + 2
    while True:
        left = tree.look()
        now = time.monotonic()
        unsure = tree.newborn or tree.blind
        if not left and not unsure and (now >= polite or not tree.unproven):
            return stopped, left
        if now >= hard + timeout:
            if not left:
                raise RuntimeError("the process table cannot be read")
            return stopped, left
        if now >= polite and not tree.blind:
            for process in left:
                stopped[process.pid] = process.name
                process.stop(now >= hard)
        time.sleep(0.1)


def watch(base, owner, root, shell_root, timeout):
    base = os.path.abspath(base)
    os.chdir(os.path.abspath(os.sep))   # sans quoi il occuperait lui-même le worktree à supprimer
    tree = Tree(root, shell_root, owner, os.path.getmtime(base + ".launch"))
    leader = Process(owner, tree.table[owner])
    tree.look()
    open(base + ".ready", "w", encoding="utf-8").close()
    due = time.monotonic() + INTERVAL
    while not os.path.exists(base + ".stop"):
        if not os.path.exists(base + ".launch"):
            return
        if time.monotonic() >= due:
            tree.look()
            if not leader.alive(tree.table):
                return
            due = time.monotonic() + INTERVAL
        time.sleep(0.1)
    stopped, left = sweep(tree, timeout)
    alive = {p.pid for p in left}
    with open(base + ".part", "w", encoding="utf-8", newline="\n") as f:
        for process in left:
            f.write(f"alive\t{process.pid}\t{process.name}\n")
        for pid, name in stopped.items():
            if pid not in alive:
                f.write(f"stopped\t{pid}\t{name}\n")
        for pid, name in tree.unproven:
            f.write(f"unproven\t{pid}\t{name}\n")
    os.replace(base + ".part", base + ".left")


def inside(directory):
    def key(path):
        return os.path.normcase(os.path.realpath(path)).rstrip(os.sep) + os.sep
    top, seen = key(directory), False
    for pid, name, path in directories():
        if pid == os.getpid():
            seen = True
        elif path and key(path).startswith(top):
            print(pid, name)
    if not seen:
        sys.exit("the process table cannot be read")


if __name__ == "__main__":
    signal.signal(signal.SIGINT, signal.SIG_IGN)   # Ctrl-C vise la boucle, qui demandera le ménage
    if sys.argv[1] == "watch":
        watch(sys.argv[2], *map(int, sys.argv[3:]))
    else:
        inside(sys.argv[2])
