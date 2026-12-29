#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""report.py — le bilan chiffré d'une ou plusieurs campagnes, lu dans logs/.

Pourquoi ce fichier existe : `turns.tsv` (une ligne par tentative, plus des
notes étiquetées) et `audit.tsv` (une ligne par examen) sont la matière d'une
évaluation en ligne — comparer deux campagnes qui ne diffèrent que par le
modèle ou la consigne — mais rien ne les additionnait : le monitor ne montre
que la session en cours.

Usage : python3 harness/report.py <harness|logs> [<harness|logs> …] [--json]

Une colonne par campagne : par dossier, et par ligne CAMPAIGN que loop.sh écrit dans
turns.tsv quand le titre du TODO en ouvre une nouvelle. Une valeur que les journaux ne
portent pas s'affiche « n/a » (null en JSON) — jamais un zéro inventé.
"""
import json
import os
import re
import sys

KV = re.compile(r"(\w+)=(\S+)")


def number(text):
    """Un nombre publié, ou None (« ? », « — », absent)."""
    try:
        return float(text) if text and text[0].isdigit() else None
    except ValueError:
        return None


def read_rows(path):
    """Les lignes TSV d'un fichier, ou None s'il n'existe pas."""
    try:
        with open(path, encoding="utf-8", errors="replace") as stream:
            return [line.rstrip("\r\n").split("\t") for line in stream if line.strip()]
    except OSError:
        return None


def bucket():
    return {"calls": 0, "cost": 0.0, "unpriced": 0, "tokens": 0, "unmeasured": 0}


def add_call(acc, kv):
    acc["calls"] += 1
    cost, tokens = number(kv.get("cost_usd")), number(kv.get("total_tokens"))
    if cost is None:
        acc["unpriced"] += 1
    else:
        acc["cost"] += cost
    if tokens is None:
        acc["unmeasured"] += 1
    else:
        acc["tokens"] += int(tokens)


def summary(acc):
    """Un total n'existe que si au moins un appel l'a publié."""
    return {"calls": acc["calls"],
            "cost_usd": round(acc["cost"], 4) if acc["calls"] > acc["unpriced"] else None,
            "unpriced": acc["unpriced"],
            "tokens": acc["tokens"] if acc["calls"] > acc["unmeasured"] else None,
            "unmeasured": acc["unmeasured"]}


def ratio(a, b):
    return round(a / b, 4) if a is not None and b else None


def seconds(kv):
    """La durée d'une note, ou 0 : `duree=12s`, sinon celle que le CLI publie."""
    return number(kv.get("duree", "").rstrip("s")) or (number(kv.get("duration_ms")) or 0) / 1000


def sealed_title(logs):
    """La campagne que porte le sceau de loop.sh (seal_check), ou None si rien n'est scellé."""
    for row in read_rows(os.path.join(logs, "gel.sha")) or []:
        line = "\t".join(row)
        if line.startswith("campagne="):
            return line[len("campagne="):].strip()
    return None


def todo_title(lines):
    """Le titre entre « » de TODO.md, lu comme campaign_name (loop.sh)."""
    for line in lines[:5]:
        title = re.search(r".*«(.*\S.*)»", line)
        if title:
            return title.group(1).strip()
    return ""


def count_ticked(harness, logs):
    """Tâches cochées dans TODO.md (et TODO-archive.md, où --archive-done les range), ou
    None si TODO.md porte déjà la campagne suivante, que loop.sh n'a pas encore ouverte."""
    found, ticked, sealed = False, 0, sealed_title(logs)
    for name in ("TODO.md", "TODO-archive.md"):
        try:
            with open(os.path.join(harness, name), encoding="utf-8", errors="replace") as stream:
                lines = stream.readlines()
        except OSError:
            continue
        if name == "TODO.md" and sealed is not None and todo_title(lines) != sealed:
            return None
        found = True
        ticked += sum(1 for line in lines if re.match(r"\s*-\s*\[[xX]\]", line))
    return ticked if found else None


def campaigns(path):
    """Les bilans d'un dossier, de la campagne la plus ancienne à celle en cours."""
    logs = path
    if not any(os.path.isfile(os.path.join(path, f)) for f in ("turns.tsv", "audit.tsv")):
        logs = os.path.join(path, "logs")
    turns = read_rows(os.path.join(logs, "turns.tsv"))
    audits = read_rows(os.path.join(logs, "audit.tsv"))
    if turns is None and audits is None:
        raise SystemExit("report.py: neither turns.tsv nor audit.tsv in {} or {}".format(path, logs))
    cuts = [c for c in turns or [] if len(c) >= 4 and c[2] == "CAMPAIGN"]
    if not cuts:
        return [campaign(path, logs, turns, audits)]
    names = ["".join(cuts[0][4:5])] + [c[3] for c in cuts]
    # Par date, pas par rang : audit.tsv ne porte pas la ligne CAMPAIGN.
    dates = [""] + [c[0] for c in cuts] + ["~"]
    found = []
    for name, since, until in zip(names, dates, dates[1:]):
        part = [c for c in turns if since <= c[0] < until]
        reviews = None if audits is None else [c for c in audits if since <= c[0] < until]
        found.append(campaign("{} « {} »".format(path, name), logs, part, reviews, current=until == "~"))
    return found


UNSTABLE_TASK = "unstable-tests"   # the loop's own fix turn (cf. loop.sh): paid work, not a task of TODO.md


def campaign(path, logs, turns, audits, current=True):
    execution, review = bucket(), bucket()
    by_provider, by_review_model, per_task = {}, {}, {}
    turn_keys = set()
    attempts = stops = flakes = quota_waits = quota_s = drops = sans_test = 0
    verify_notes = verify_s = verify_runs = 0
    agent_s = review_s = calls_s = 0
    reviewed_once = False
    session = task = None
    for c in turns or []:
        if len(c) >= 6 and c[4].startswith("rc=") and c[2] != "ARRET":
            kv = dict(KV.findall(c[5]))
            session, task = kv.get("campaign_session"), kv.get("task")
            attempts += 1
            agent_s += int(number(c[3].rstrip("s")) or 0)
            review_s, calls_s = review_s + calls_s, 0
            # `turn` repart de 0 à chaque session, et deux ouvriers parallèles
            # peuvent partager la même session (à la minute) : la tâche départage.
            turn_keys.add((session, c[1], task))
            add_call(execution, kv)
            add_call(by_provider.setdefault(kv.get("provider", "?"), bucket()), kv)
            if task:
                entry = per_task.setdefault(task, {"turns": set(), "execution": bucket(), "review": bucket()})
                entry["turns"].add((session, c[1]))
                add_call(entry["execution"], kv)
            continue
        if len(c) < 4:
            continue
        # Les notes ne portent ni session ni tâche : elles héritent de celles de
        # la ligne de tentative la plus proche AU-DESSUS dans le même fichier.
        tag, text = c[2].strip(), "\t".join(c[3:])
        if tag == "REVIEW":
            kv = dict(KV.findall(text))
            add_call(review, kv)
            reviewed_once = True
            calls_s += seconds(kv)
            key = "{} ({})".format(kv.get("model", "?"), kv.get("provider", "?"))
            add_call(by_review_model.setdefault(key, bucket()), kv)
            if task in per_task:
                add_call(per_task[task]["review"], kv)
        elif tag == "AUDIT":
            # L'examen entier, attentes comprises : il remplace ses appels REVIEW. Ceux qu'aucun
            # AUDIT ne suit (examen indisponible) comptent pour eux-mêmes.
            reviewed_once = True
            review_s, calls_s = review_s + (seconds(dict(KV.findall(text))) or calls_s), 0
        elif tag == "VERIFY":
            kv = dict(KV.findall(text))
            verify_notes += 1
            verify_s += int(number(kv.get("duree", "").rstrip("s")) or 0)
            verify_runs += int(number(kv.get("runs")) or 0)
        elif tag == "QUOTA":
            quota_waits += 1
            wait = re.search(r"waiting (\d+)s", text)
            quota_s += int(wait.group(1)) if wait else 0
        elif tag == "FLAKE":
            flakes += 1
        elif tag == "ARRET":
            stops += 1
        elif tag == "TESTS-DROP":
            drops += 1
        elif tag == "SANS-TEST":
            sans_test += 1

    review_s = int(review_s + calls_s)
    spent_s = agent_s + verify_s + review_s
    tasks = len(set(per_task) - {UNSTABLE_TASK})
    # Un numéro de tour qui sert deux tâches dans la même minute : deux ouvriers, donc deux sessions.
    same_turn = {}
    for key in turn_keys:
        same_turn.setdefault(key[:2], set()).add(key[2])
    workers = {}
    for (session, _), names in same_turn.items():
        workers[session] = max(workers.get(session, 0), len(names))
    m = {"campaign": path, "logs": logs,
         "sessions": sum(workers.values()) if turns is not None else None,
         "tasks_worked": tasks, "tasks_ticked": count_ticked(os.path.dirname(os.path.abspath(logs)), logs) if current else None,
         "attempts": attempts, "turns": len(turn_keys),
         "attempts_per_task": ratio(attempts, tasks), "turns_per_task": ratio(len(turn_keys), tasks),
         "execution": summary(execution), "review": summary(review),
         "stops_on_request": stops, "flakes": flakes,
         "verify_s": verify_s if verify_notes else None, "verify_runs": verify_runs if verify_notes else None,
         "agent_s": agent_s if attempts else None, "review_s": review_s if reviewed_once else None,
         # Sans vérification mesurée (moteur ancien), une part serait inventée.
         "time_share": {"agent": ratio(agent_s, spent_s), "verify": ratio(verify_s, spent_s),
                        "review": ratio(review_s, spent_s)} if verify_notes else None,
         "quota_waits": quota_waits, "quota_wait_s": quota_s,
         "declared_test_drops": drops, "commits_without_test": sans_test,
         "by_provider": {k: summary(v) for k, v in sorted(by_provider.items())},
         "by_review_model": {k: summary(v) for k, v in sorted(by_review_model.items())},
         "tasks": {k: {"turns": len(v["turns"]), "execution": summary(v["execution"]),
                       "review": summary(v["review"])} for k, v in sorted(per_task.items())}}
    for role in ("execution", "review"):
        m[role + "_per_task"] = dict(m[role], **{k: ratio(m[role][k], tasks) for k in ("calls", "cost_usd", "tokens")})
    m["unpriced_calls"] = execution["unpriced"] + review["unpriced"]

    # Les examens : audit.tsv, une ligne par verdict (un double examen = une ligne).
    if audits is None:
        m.update(dict.fromkeys(("reviews", "tasks_reviewed", "first_pass_clean_rate", "first_pass_clean",
                                "first_reviews", "review_rounds_per_task", "fixes_per_task",
                                "unavailable_reviews", "tasks_hit_max_rounds")))
        return m
    rows = [dict(KV.findall("\t".join(c[3:])), task=c[2]) for c in audits if len(c) >= 4]
    done = [r for r in rows if r.get("verdict") in ("clean", "retouches")]
    first = [r for r in done if r.get("examen", "").startswith("1/")]
    # « T1+T2 » : un examen groupé couvre plusieurs tâches.
    reviewed = len({t for r in done for t in r["task"].split("+")} - {UNSTABLE_TASK, "?"})
    fixes = sum(int(r["retouches"]) for r in done if r.get("retouches", "").isdigit())

    def last_round(examen):
        n, _, cap = examen.partition("/")
        return n.isdigit() and cap.isdigit() and int(n) >= int(cap)

    m.update({"reviews": len(done), "tasks_reviewed": reviewed,
              "first_pass_clean": sum(1 for r in first if r["verdict"] == "clean"),
              "first_reviews": len(first),
              "review_rounds_per_task": ratio(len(done), reviewed), "fixes_per_task": ratio(fixes, reviewed),
              "unavailable_reviews": sum(1 for r in rows if r.get("verdict") == "indisponible"),
              "tasks_hit_max_rounds": sum(1 for r in done if r["verdict"] == "retouches"
                                          and last_round(r.get("examen", "")))})
    m["first_pass_clean_rate"] = ratio(m["first_pass_clean"], len(first))
    return m


def show(value, fmt="{}"):
    return "n/a" if value is None else fmt.format(value)


def amount(value, missing, fmt, word):
    text = show(value, fmt)
    return text + " (+{} {})".format(missing, word) if missing and value is not None else text


def usd(part):
    return amount(part["cost_usd"], part["unpriced"], "{:.2f} $", "unpriced")


def tok(part):
    return amount(part["tokens"], part["unmeasured"], "{:.0f}", "unmeasured")


def calls(part):
    if part is None:
        return "0 calls"
    return "{} calls, cost {}, tokens {}".format(part["calls"], usd(part), tok(part))


def span(m, key):
    """« 17 min 42 s, 36% » : le temps cumulé d'un poste et sa part."""
    s = m[key + "_s"]
    if s is None:
        return "n/a"
    text = ("{} s".format(s) if s < 60 else "{} min {} s".format(s // 60, s % 60) if s < 3600
            else "{} h {} min".format(s // 3600, s % 3600 // 60))
    share = (m["time_share"] or {}).get(key)
    return text if share is None else "{}, {:.0%}".format(text, share)


ROWS = [
    ("sessions", lambda m: show(m["sessions"])),
    ("tasks worked (task= on attempt rows)", lambda m: show(m["tasks_worked"])),
    ("tasks reviewed", lambda m: show(m["tasks_reviewed"])),
    ("tasks ticked (TODO.md + archive)", lambda m: show(m["tasks_ticked"])),
    ("attempts", lambda m: show(m["attempts"])),
    ("turns", lambda m: show(m["turns"])),
    ("attempts per task", lambda m: show(m["attempts_per_task"], "{:.2f}")),
    ("turns per task", lambda m: show(m["turns_per_task"], "{:.2f}")),
    ("cost, execution", lambda m: usd(m["execution"])),
    ("cost, review", lambda m: usd(m["review"])),
    ("cost per task, execution", lambda m: usd(m["execution_per_task"])),
    ("cost per task, review", lambda m: usd(m["review_per_task"])),
    ("tokens, execution", lambda m: tok(m["execution"])),
    ("tokens, review", lambda m: tok(m["review"])),
    ("tokens per task, execution", lambda m: tok(m["execution_per_task"])),
    ("tokens per task, review", lambda m: tok(m["review_per_task"])),
    ("unpriced calls", lambda m: show(m["unpriced_calls"])),
    ("reviews with a verdict", lambda m: show(m["reviews"])),
    ("first-pass CLEAN rate", lambda m: "n/a" if m["first_pass_clean_rate"] is None else "{:.0%} ({}/{})".format(
        m["first_pass_clean_rate"], m["first_pass_clean"], m["first_reviews"])),
    ("review rounds per reviewed task", lambda m: show(m["review_rounds_per_task"], "{:.2f}")),
    ("fixes per reviewed task", lambda m: show(m["fixes_per_task"], "{:.2f}")),
    ("unavailable reviews", lambda m: show(m["unavailable_reviews"])),
    ("tasks that hit AUDIT_MAX_ROUNDS", lambda m: show(m["tasks_hit_max_rounds"])),
    ("flakes", lambda m: show(m["flakes"])),
    ("agent time", lambda m: span(m, "agent")),
    ("verify time", lambda m: span(m, "verify") + ("" if m["verify_s"] is None else " ({} runs)".format(m["verify_runs"]))),
    ("review time", lambda m: span(m, "review")),
    ("quota waits", lambda m: "{} ({} s)".format(m["quota_waits"], m["quota_wait_s"])),
    ("declared test drops", lambda m: show(m["declared_test_drops"])),
    ("commits without test (SANS-TEST)", lambda m: show(m["commits_without_test"])),
    ("stops on request (ARRET)", lambda m: show(m["stops_on_request"])),
]


def render(metrics):
    rows = [("", [m["campaign"] for m in metrics])]
    rows += [(label, [cell(m) for m in metrics]) for label, cell in ROWS]
    # Le modèle d'exécution n'est pas écrit dans turns.tsv : seul le fournisseur l'est.
    for group, title in (("by_provider", "execution, provider "), ("by_review_model", "review, model ")):
        for key in sorted({k for m in metrics for k in m[group]}):
            rows.append((title + key, [calls(m[group].get(key)) for m in metrics]))
    label_w = max(len(label) for label, _ in rows)
    widths = [max(len(cells[i]) for _, cells in rows) for i in range(len(metrics))]
    lines = ["harness-loop campaign report"]
    for label, cells in rows:
        lines.append("  ".join([label.ljust(label_w)] + [c.ljust(w) for c, w in zip(cells, widths)]).rstrip())
    return "\n".join(lines)


def main(argv):
    as_json = "--json" in argv
    paths = [a for a in argv if a != "--json"]
    if not paths or any(p.startswith("-") for p in paths):
        print("usage: report.py <harness-or-logs-dir> [<dir> ...] [--json]", file=sys.stderr)
        return 2
    metrics = [m for p in paths for m in campaigns(p)]
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except AttributeError:  # python < 3.7 : on fait sans
        pass
    print(json.dumps(metrics, indent=2) if as_json else render(metrics))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
