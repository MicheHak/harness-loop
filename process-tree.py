#!/usr/bin/env python3
"""process-tree.py — l'arbre de processus d'un appel d'agent, ou d'un ouvrier.

Un processus lancé en arrière-plan survit à celui qui l'a lancé, et plus rien ne
dit alors d'où il vient. `watch` suit donc l'arbre PENDANT que la racine vit, puis
arrête sur demande ce qu'il en reste, et seulement ce dont la descendance est prouvée.
Jamais un nom, une ligne de commande ni un dossier ; dans le doute il n'arrête pas.

Windows : la racine entre dans un job object avant de rien lancer ; le système y range
toute sa descendance, si brefs que soient les intermédiaires (sauf le Store, cf. Job).
Ailleurs : des photographies. Parent (ou chef de groupe) déjà reconnu, et heure de
naissance qui écarte un PID redonné. Ce qu'un shell né et mort entre deux photographies
a laissé échappe : un simple `&` y suffit.

Usage : process-tree.py watch BASE OWNER ROOT TIMEOUT
          BASE.launch, créé juste avant ROOT, date le lancement. Écrit BASE.ready quand
          la racine est reconnue ; ROOT écrit BASE.go en partant. À l'apparition de
          BASE.stop, arrête ce qui reste et écrit BASE.left (« état<TAB>PID<TAB>nom »,
          état stopped, alive, ou unproven : vu, pas arrêté). OWNER mort ou BASE.launch
          retiré, il part sans rien arrêter.
        process-tree.py inside DIR
          « PID nom » de chaque processus dont le dossier courant est dans DIR.
Sous Windows, OWNER et ROOT sont des PID Windows.
"""
import collections
import os
import signal
import subprocess
import sys
import time

INTERVAL = 2.0   # entre deux photographies
WINDOWS = os.name == "nt"

Row = collections.namedtuple("Row", "parent group birth name")


def output(*command):
    try:
        return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=30, check=False,
                              env=dict(os.environ, LC_ALL="C")).stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return ""


def ancestry(table):
    """Soi-même et ses ancêtres (la boucle, son terminal) : jamais de l'arbre."""
    found, pid = {0, 1}, os.getpid()
    while pid in table and pid not in found:
        found.add(pid)
        pid = table[pid].parent
    return found


def is_root(row, owner, launched, now):
    """Fille d'OWNER, née entre le lancement et maintenant : sinon son PID a été redonné.
    Hors de Windows, PID et parent viennent d'une même lecture, et la naissance n'est pas
    toujours une heure. Deux secondes : la précision d'un système de fichiers FAT."""
    return row.parent == owner and (not WINDOWS or launched - 2 <= row.birth <= now)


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
    return {pid: Row(parent, group, birth, name)
            for pid, (parent, group, birth, name) in table.items()}


class Process:
    def __init__(self, pid, row):
        self.pid, self.name, self.birth = pid, row.name, row.birth

    def alive(self, table):
        return self.pid in table and table[self.pid].birth == self.birth

    def stop(self, force):
        try:
            os.kill(self.pid, signal.SIGKILL if force else signal.SIGTERM)
        except OSError:
            pass


class Photographs:
    """macOS et Linux : l'arbre reconstitué d'une photographie à l'autre."""

    def __init__(self, root, owner, launched):
        now = time.time()
        self.table = table = rows()
        self.spared = ancestry(table)
        if root in self.spared or root not in table or not is_root(table[root], owner, launched, now):
            raise ProcessLookupError(root)
        self.owner = Process(owner, table[owner])
        self.known, self.groups, self.lost = {root: Process(root, table[root])}, set(), set()
        self.blind = False
        self.unproven = []   # (pid, nom) : dans un groupe qui a été des nôtres, sans preuve
        self.look()

    def follow(self):
        self.look()
        return self.owner.alive(self.table)

    def look(self):
        """Une photographie : rattache les nouveaux venus, rend les vivants, parents d'abord."""
        table = rows()
        self.blind = os.getpid() not in table
        if self.blind:   # photographie ratée : elle ne prouve ni une fin, ni une descendance
            return sorted(self.known.values(), key=lambda k: k.birth)
        self.table = table
        self.known = {p: k for p, k in self.known.items() if k.alive(table)}
        foreign = set(self.spared)

        def spread(by_group):
            grew = True
            while grew:
                grew = False
                for pid, row in table.items():
                    if pid in self.known or pid in foreign:
                        continue
                    native = row.parent in self.known
                    if not (native or (by_group and row.group in self.groups)):
                        continue
                    # Né avant son parent : c'est l'orphelin d'un ancien porteur de ce PID.
                    if native and row.birth < self.known[row.parent].birth:
                        foreign.add(pid)
                        continue
                    self.known[pid] = Process(pid, row)
                    grew = True
                self.groups |= {p for p in self.known if table[p].group == p}

        spread(False)
        # Un numéro de groupe reste le nôtre tant qu'un membre connu y vit : après, il a pu être
        # redonné. Avec un chef vivant hors de l'arbre, c'est même certain.
        given = {p for p in table if p not in self.known}
        held = {table[p].group for p in self.known}
        self.lost = (self.lost | self.groups) - held - given
        self.groups = (self.groups & held) - given
        spread(True)
        self.unproven = [(p, row.name) for p, row in table.items()
                         if row.group in self.lost and p not in self.known and p not in foreign]
        return sorted(self.known.values(), key=lambda k: k.birth)

    def stop(self, left, force):
        for process in left:
            process.stop(force)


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

    class Members(ctypes.Structure):
        _fields_ = [("assigned", wintypes.DWORD), ("listed", wintypes.DWORD), ("pids", ctypes.c_size_t * 4096)]

    kernel32.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
    kernel32.OpenProcess.restype = wintypes.HANDLE
    for _name in ("Process32FirstW", "Process32NextW"):
        getattr(kernel32, _name).argtypes = [wintypes.HANDLE, ctypes.POINTER(Entry)]
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    kernel32.CreateJobObjectW.restype = wintypes.HANDLE
    kernel32.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
    kernel32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    kernel32.TerminateJobObject.argtypes = kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
    kernel32.IsProcessInJob.argtypes = [wintypes.HANDLE, wintypes.HANDLE, ctypes.POINTER(wintypes.BOOL)]
    kernel32.QueryInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                                   wintypes.DWORD, ctypes.c_void_p]
    kernel32.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(ctypes.c_ulonglong)] * 4
    kernel32.ReadProcessMemory.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_void_p,
                                           ctypes.c_size_t, ctypes.c_void_p]
    ntdll.NtQueryInformationProcess.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                                wintypes.ULONG, ctypes.c_void_p]
    TERMINATE, READ, QUOTA, QUERY, LIMITED, SYNCHRONIZE = 0x1, 0x10, 0x100, 0x400, 0x1000, 0x100000
    MORE_DATA = 234

    def native_table():
        table, entry = {}, Entry()
        entry.size = ctypes.sizeof(Entry)
        snapshot = kernel32.CreateToolhelp32Snapshot(2, 0)
        more = kernel32.Process32FirstW(snapshot, ctypes.byref(entry))
        while more:
            table[entry.pid] = Row(entry.parent, None, None, entry.name)
            more = kernel32.Process32NextW(snapshot, ctypes.byref(entry))
        kernel32.CloseHandle(snapshot)
        return table

    def opened(pid, access):
        """(poignée, naissance), ou (None, 0). Tenue, Windows ne redonne pas ce PID."""
        handle = kernel32.OpenProcess(LIMITED | SYNCHRONIZE | access, False, pid)
        times = [ctypes.c_ulonglong() for _ in range(4)]
        if handle and kernel32.GetProcessTimes(handle, *map(ctypes.byref, times)):
            return handle, times[0].value / 1e7 - 11644473600   # FILETIME → epoch
        close(handle)
        return None, 0

    def close(handle):
        if handle:
            kernel32.CloseHandle(handle)

    class Job:
        """Windows : un job object, sans limite posée. Il n'autorise pas d'en sortir
        (BREAKAWAY), et la mort du suiveur n'y arrête rien (KILL_ON_JOB_CLOSE).
        Seules y échappent les applications du Microsoft Store (son python3), que Windows range
        ailleurs, et leur descendance : on les suit de parent en enfant, toutes les INTERVAL."""
        blind, unproven = False, ()

        def __init__(self, root, owner, launched):
            now = time.time()
            table = native_table()
            self.spared = ancestry(table)
            handle, birth = opened(root, TERMINATE | QUOTA)
            if (root in self.spared or root not in table or not handle
                    or not is_root(table[root]._replace(birth=birth), owner, launched, now)):
                raise ProcessLookupError(root)
            self.owner = opened(owner, 0)[0]
            self.job = kernel32.CreateJobObjectW(None, None)
            if not self.owner or not kernel32.AssignProcessToJobObject(self.job, handle):
                raise ctypes.WinError(ctypes.get_last_error())
            close(handle)
            self.outside = {}   # pid : (poignée, naissance, nom)

        def follow(self):
            self.look()
            return kernel32.WaitForSingleObject(self.owner, 0) != 0

        def look(self):
            members = Members()
            if (not kernel32.QueryInformationJobObject(self.job, 3, ctypes.byref(members), ctypes.sizeof(members), None)
                    and ctypes.get_last_error() != MORE_DATA):
                raise ctypes.WinError(ctypes.get_last_error())
            now = time.time()
            # Mort AVANT la photographie : ses enfants y sont tous, on le lâchera après.
            ended = [pid for pid, kept in self.outside.items() if kernel32.WaitForSingleObject(kept[0], 0) == 0]
            table = native_table()
            found = {pid: table[pid].name if pid in table else "?" for pid in members.pids[:members.listed]}
            births, ours = {}, wintypes.BOOL()
            for pid in found:
                handle, births[pid] = opened(pid, 0)
                # Mort depuis la liste, son PID peut déjà être à un autre : ses enfants ne prouvent rien.
                if not handle or not kernel32.IsProcessInJob(handle, self.job, ctypes.byref(ours)) or not ours:
                    births[pid] = 0
                close(handle)
            for pid, (_handle, birth, name) in self.outside.items():
                births[pid] = birth
                if pid not in ended:
                    found[pid] = name
            pending = [pid for pid in births if births[pid]]
            for parent in pending:   # s'allonge en route
                for pid, row in table.items():
                    if row.parent != parent or pid in births or pid in self.spared:
                        continue
                    handle, birth = opened(pid, TERMINATE)
                    # Né avant son parent, ou après la photographie : un PID redonné.
                    if handle and births[parent] <= birth <= now:
                        self.outside[pid] = handle, birth, row.name
                        found[pid], births[pid] = row.name, birth
                        pending.append(pid)
                    else:
                        close(handle)
            for pid in ended:
                close(self.outside.pop(pid)[0])
            return [Process(pid, Row(None, None, None, name)) for pid, name in found.items()]

        def stop(self, _left, _force):
            kernel32.TerminateJobObject(self.job, 1)
            for handle, _birth, _name in self.outside.values():
                kernel32.TerminateProcess(handle, 1)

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
        for pid, row in native_table().items():
            yield pid, row.name, current_directory(pid)
else:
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


Tree = Job if WINDOWS else Photographs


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
        if not left and not tree.blind and (now >= polite or not tree.unproven):
            return stopped, left
        if now >= hard + timeout:
            if not left:
                raise RuntimeError("the process table cannot be read")
            return stopped, left
        if now >= polite and not tree.blind:
            stopped.update((process.pid, process.name) for process in left)
            tree.stop(left, now >= hard)
        time.sleep(0.1)


def watch(base, owner, root, timeout):
    base = os.path.abspath(base)
    os.chdir(os.path.abspath(os.sep))   # sans quoi il occuperait lui-même le worktree à supprimer
    tree = Tree(root, owner, os.path.getmtime(base + ".launch"))
    open(base + ".ready", "w", encoding="utf-8").close()
    due = time.monotonic() + INTERVAL
    while not os.path.exists(base + ".stop"):
        # .stop est posé avant que .launch soit retiré : relu, il distingue la fin de l'abandon.
        if not os.path.exists(base + ".launch") and not os.path.exists(base + ".stop"):
            return
        if time.monotonic() >= due:
            if not tree.follow():
                return
            due = time.monotonic() + INTERVAL
        time.sleep(0.1)
    if not os.path.exists(base + ".go"):   # la racine n'est jamais partie : rien n'est à elle
        return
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
