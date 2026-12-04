#!/usr/bin/env python3
"""Preset data and preset-file actions for the Headphone EQ panel.

Audio is never touched here: the panel applies presets through backend/peqctl.py.
This reads its state and presets, and does the few things that backend has no command for, under the backend's own lock.

Presets are grouped by headphones in headphones.json, in the backend's state
folder. Each group remembers the loudness and filter layout its presets
share, which is how one that drifts is spotted. The file also holds the names shown
("labels"), unique within their headphones; a preset's own name is only its id.

usage: presets.py <peqctl.py> [read | new NAME | import NAME | copy NAME | rename OLD NEW | save NAME JSON
                               | delete NAME | discard NAME | restore | match
                               | aeq-list | aeq-add NAME PATH SOURCE | aeq-import NAME PATH SOURCE
                               | hp-select NAME | hp-add NAME | hp-rename NEW | hp-remove NAME]
"""
import copy
import importlib.util
import json
import math
import os
import re
import subprocess
import sys
import time
import urllib.request
from collections import Counter
from pathlib import Path
from urllib.parse import quote, unquote, urlparse

POINTS = 97  # log-spaced, 20 Hz to 20 kHz
FREQS = [20 * 1000 ** (i / (POINTS - 1)) for i in range(POINTS)]
MAX_BANDS = 16
NEW_LEVEL = -5.0   # loudness of the first preset for new headphones: room to boost
TOLERANCE = 0.15   # dB; below this, presets count as equally loud
# Every preset carries the same 16 filter slots, in this order, so that switching
# or editing never has to rebuild the audio graph. A slot it has no use for is a
# spare, parked at these settings where it does nothing. Eq.js has the same table.
SPARE = {"low-shelf": (80.0, 0.707), "bell": (1000.0, 1.0), "high-shelf": (10000.0, 0.707),
         "high-pass": (10.0, 0.707), "low-pass": (24000.0, 0.707), "notch": (24000.0, 10.0)}
STARTER = "My headphones"   # until some are added
SHELVES = 2        # slots kept of each shelf; the rest are bells


def out(payload):
    print(json.dumps(payload, separators=(",", ":")))
    raise SystemExit(0)


def fail(code, detail=""):
    out({"ok": False, "error": code, "detail": str(detail)[:300]})


def k_weight_db(freq):
    """ITU-R BS.1770 K-weighting at 48 kHz."""
    z = complex(math.cos(2 * math.pi * freq / 48000), -math.sin(2 * math.pi * freq / 48000))
    shelf = (1.53512485958697 - 2.69169618940638 * z + 1.19839281085285 * z * z) / \
            (1 - 1.69065929318241 * z + 0.73248077421585 * z * z)
    high = (1 - 2 * z + z * z) / (1 - 1.99004745483398 * z + 0.99007225036621 * z * z)
    return 20 * math.log10(max(abs(shelf * high), 1e-9))


K = [k_weight_db(f) for f in FREQS]
K_POWER = sum(10 ** (k / 10) for k in K)


def loudness(peq, state):
    """Loudness change the bands make to pink noise, in dB, preamp excluded."""
    power = sum(10 ** ((peq.response_db(state, f, False) + k) / 10) for f, k in zip(FREQS, K))
    return 10 * math.log10(power / K_POWER)


def level(peq, state):
    return loudness(peq, state) + peq.effective_preamp(state)


def slot(band):
    # The backend builds a switched-off band as a bell.
    return band["type"] if band["enabled"] else "bell"


def is_spare(band):
    if band["type"] in ("bell", "low-shelf", "high-shelf"):
        return band["gain"] == 0
    return band["enabled"] and band["type"] in SPARE and band["frequency"] == SPARE[band["type"]][0]


def share_layout(states):
    """Give every preset the same filter slots. The sound stays the same."""
    if any(slot(b) not in SPARE for s in states for b in s["bands"]):
        return
    real = [[b for b in s["bands"] if not is_spare(b)] for s in states]
    need = {kind: max(sum(slot(b) == kind for b in bands) for bands in real) for kind in SPARE}
    if sum(need.values()) > MAX_BANDS:
        return
    for kind in ("low-shelf", "high-shelf"):
        need[kind] += max(0, min(SHELVES - need[kind], MAX_BANDS - sum(need.values())))
    need["bell"] += MAX_BANDS - sum(need.values())
    for s, own in zip(states, real):
        bands = []
        for kind, count in need.items():
            mine = [b for b in own if slot(b) == kind]
            freq, q = SPARE[kind]
            bands += mine + [{"enabled": True, "type": kind, "frequency": freq, "gain": 0.0, "q": q}
                             for _ in range(count - len(mine))]
        s["bands"] = [{**b, "id": i + 1} for i, b in enumerate(bands)]


def files(peq):
    """name -> path of every readable user preset."""
    found = {}
    for path in peq.PRESET_DIR.glob("*.json"):
        try:
            found[str(json.loads(path.read_text())["name"])[:80]] = path
        except (OSError, KeyError, TypeError, ValueError):
            continue
    return found


def write(peq, path, name, state):
    peq.atomic_json(path, {"name": name, "state": peq.snapshot_payload(state)})


def free_path(peq, name, own=None):
    """The file for a new name; refuses to land on another preset's file."""
    path = peq.PRESET_DIR / peq.safe_preset_filename(name)
    if name in peq.BUILTIN_PRESETS or name == "Custom" or (path.exists() and path != own):
        fail("name-taken", name)
    return path


def groups_path(peq):
    return peq.STATE_DIR / "headphones.json"


def deleted_path(peq):
    return peq.STATE_DIR / "deleted.json"


def group_of(name, **kept):
    return {"name": name, "want": None, "level": None, "layout": None, "last": None, "model": None, "presets": [], **kept}


def load_groups(peq, presets):
    """The headphones, brought in line with the presets that exist: deleted ones
    drop out, unknown ones join the headphones being looked at."""
    try:
        raw = json.loads(groups_path(peq).read_text())
        g = {"current": str(raw["current"]), "labels": dict(raw.get("labels", {})),
             "sources": dict(raw.get("sources", {})), "headphones": [
            group_of(str(h["name"])[:40], want=h.get("want"), level=h.get("level"), layout=h.get("layout"),
                     last=h.get("last"), model=h.get("model"), presets=[str(n) for n in h["presets"]]) for h in raw["headphones"]]}
    except FileNotFoundError:
        raw, g = None, {"current": "", "labels": {}, "sources": {}, "headphones": []}
    except (KeyError, TypeError, ValueError) as exc:
        fail("groups", exc)
    if not g["headphones"]:
        g["headphones"] = [group_of(STARTER)]
    if g["current"] not in [h["name"] for h in g["headphones"]]:
        g["current"] = g["headphones"][0]["name"]
    seen = set()
    for h in g["headphones"]:
        h["presets"] = [n for n in h["presets"] if n in presets and not (n in seen or seen.add(n))]
    here(g)["presets"] += sorted(n for n in presets if n not in seen)
    for h in g["headphones"]:
        if not h["presets"]:
            h.update(want=None, level=None, layout=None)
        elif h["level"] is None or h["layout"] is None:
            first = presets[h["presets"][0]]
            h["want"] = h["level"] = round(level(peq, first), 3)
            h["layout"] = peq.topology_signature(first)
    g["sources"] = {n: p for n, p in g["sources"].items() if n in presets}     # AutoEQ's path for it
    known, g["labels"] = g["labels"], {}
    for h in g["headphones"]:
        for n in h["presets"]:
            # A name that starts with its headphones' needn't say so twice.
            plain = n[len(h["name"]):].strip(" -") if n.lower().startswith(h["name"].lower() + " ") else n
            g["labels"][n] = known.get(n) or free_label(g, h, plain or n)
    if g != raw:
        save_groups(peq, g)
    return g


def free_label(g, group, base):
    """The name, or the name with a number, that no other preset of these headphones has."""
    taken = {g["labels"][n].lower() for n in group["presets"] if n in g["labels"]}
    label, n = base, 2
    while label.lower() in taken:
        label, n = f"{base} {n}", n + 1
    return label


def save_groups(peq, g):
    peq.atomic_json(groups_path(peq), g)


def here(g):
    return next(h for h in g["headphones"] if h["name"] == g["current"])


def unused_starter(peq, g):
    """Whether all there is is the starter headphones, never touched."""
    first, presets = g["headphones"][0], peq.user_presets()
    return len(g["headphones"]) == 1 and first["name"] == STARTER and len(first["presets"]) == 1 \
        and all(b["type"] in peq.GAIN_TYPES and not b["gain"] for b in presets[first["presets"][0]]["bands"])


def add_headphones(peq, g, name):
    """New headphones, with a flat preset to compare others with. Returns its id.
    They take the place of the starter ones if those were never used."""
    first, spare = g["headphones"][0], unused_starter(peq, g)
    g["current"] = name
    if spare:
        first["name"] = name
        return first["presets"][0]
    g["headphones"].append(group_of(name))
    return add(peq, g, "Flat")


def headphones(peq, action, name=""):
    name = " ".join(name.split())[:40]
    play = ""
    with peq.locked_state_directory() as fd:
        g = load_groups(peq, peq.user_presets())
        names = [h["name"] for h in g["headphones"]]
        if action == "hp-select":
            if name in names:
                g["current"] = name
                # Their last preset plays, unless one of theirs already does.
                mine = here(g)["presets"]
                if mine and peq.load_state(fd)["preset"] not in mine:
                    play = here(g)["last"] if here(g)["last"] in mine else mine[0]
        elif name and name != (g["current"] if action == "hp-rename" else ""):
            if name in names:
                fail("name-taken", name)
            if action == "hp-rename":
                here(g)["name"] = g["current"] = name
            else:
                play = add_headphones(peq, g, name)
        save_groups(peq, g)
    out({"ok": True, "apply": play, "selected": bool(play) and action == "hp-select"})


def remove_headphones(peq, name):
    """Remove headphones and their presets, set aside for restore."""
    with peq.locked_state_directory() as fd:
        presets, have = peq.user_presets(), files(peq)
        g = load_groups(peq, presets)
        group = next((h for h in g["headphones"] if h["name"] == name), None)
        if group is None:
            fail("missing", name)
        state, at = peq.load_state(fd), g["headphones"].index(group)
        peq.atomic_json(deleted_path(peq), {
            "group": group, "at": at, "playing": state["preset"],
            "presets": [{"name": n, "label": g["labels"][n], "source": g["sources"].get(n),
                         "state": peq.snapshot_payload(presets[n])} for n in group["presets"]]})
        for n in group["presets"]:
            have[n].unlink()
        g["headphones"].remove(group)
        if not g["headphones"]:
            g["headphones"].append(group_of(STARTER))
            g["current"] = STARTER
            add(peq, g, "Flat")
        elif g["current"] == name:
            g["current"] = g["headphones"][max(0, at - 1)]["name"]
        save_groups(peq, g)
        mine, play = here(g)["presets"], ""
        if state["preset"] not in mine:
            play = here(g)["last"] if here(g)["last"] in mine else mine[0] if mine else ""
        if state["preset"] in group["presets"]:
            state["preset"] = "Custom"
            peq.save_state(state, fd)
    out({"ok": True, "apply": play, "deleted": name})


def restore_headphones(peq, gone):
    g = load_groups(peq, peq.user_presets())
    group, names = {**group_of(""), **gone["group"], "presets": []}, {}
    if gone["presets"] and unused_starter(peq, g):      # it only stood in for these
        files(peq)[g["headphones"].pop()["presets"][0]].unlink()
    taken, base, n = [h["name"] for h in g["headphones"]], group["name"], 2
    while group["name"] in taken:
        group["name"], n = f"{base[:36]} {n}", n + 1
    for p in gone["presets"]:
        name = names[p["name"]] = free_id(peq, p["name"])
        write(peq, free_path(peq, name), name, peq.sanitize_state(p["state"]))
        group["presets"].append(name)
        g["labels"][name] = p["label"]
        if p["source"]:
            g["sources"][name] = p["source"]
    group["last"] = names.get(group["last"])
    g["headphones"].insert(gone["at"], group)
    g["current"] = group["name"]
    save_groups(peq, g)
    return names.get(gone["playing"]) or group["last"] or next(iter(group["presets"]), "")


def rename(peq, name, label):
    label = " ".join(label.split())[:60]
    with peq.locked_state_directory():
        g = load_groups(peq, peq.user_presets())
        if name not in g["labels"]:
            fail("missing", name)
        if label and label != g["labels"][name]:
            group = next(h for h in g["headphones"] if name in h["presets"])
            if any(g["labels"][n].lower() == label.lower() for n in group["presets"] if n != name):
                fail("name-taken", label)
            g["labels"][name] = label
            save_groups(peq, g)
    out({"ok": True, "apply": ""})


def free_id(peq, start):
    """The stored name, or the name with a number, that no other preset has."""
    have, name, n = files(peq), start, 2
    while name in have or name in peq.BUILTIN_PRESETS or (peq.PRESET_DIR / peq.safe_preset_filename(name)).exists():
        name, n = f"{start} {n}", n + 1
    return name


def add(peq, g, base, state=None):
    """Put a preset among the current headphones' and return its id. Without a
    state it's flat. Either way it's as loud as their others."""
    group = here(g)
    label = free_label(g, group, " ".join(base.split())[:50])
    name = free_id(peq, f"{group['name']} {label}"[:70].strip())
    if state is None:
        state = peq.default_state()
    if group["want"] is None:
        group["want"] = group["level"] = NEW_LEVEL
    write(peq, free_path(peq, name), name, state)
    group["presets"].append(name)
    g["labels"][name] = label
    balance(peq, group, peq.user_presets(), files(peq))
    return name


def new(peq, base, source=None):
    with peq.locked_state_directory():
        presets = peq.user_presets()
        g = load_groups(peq, presets)
        if source is not None and source not in presets:
            fail("missing", source)
        name = add(peq, g, g["labels"][source] if source else base, copy.deepcopy(presets[source]) if source else None)
        save_groups(peq, g)
    out({"ok": True, "apply": "", "created": name})


def clipboard():
    """(text, file name) of what was copied: AutoEQ's text, or the file itself."""
    def paste(*args):
        return subprocess.run(["wl-paste", *args], capture_output=True, text=True, timeout=5, errors="replace").stdout
    text, path = "", None
    if "text/uri-list" in paste("--list-types").split():
        path = Path(unquote(urlparse(paste("-t", "text/uri-list").splitlines()[0].strip()).path))
    else:
        text = paste("--no-newline")
        if text.strip().startswith(("/", "~")) and "\n" not in text.strip():
            path = Path(text.strip()).expanduser()
    if path and path.is_file() and path.stat().st_size < 1_000_000:
        return path.read_text(errors="replace"), path.stem
    return text[:1_000_000], ""


def import_autoeq(peq, base):
    try:
        text, stem = clipboard()
        state = peq.parse_autoeq(text)
    except (peq.PeqError, OSError, IndexError, subprocess.SubprocessError):
        fail("clipboard")
    stem = stem.replace("ParametricEQ", "").strip(" -_")
    with peq.locked_state_directory():
        g = load_groups(peq, peq.user_presets())
        name = add(peq, g, stem or base, state)
        save_groups(peq, g)
    out({"ok": True, "apply": "", "created": name})


# AutoEQ's list of profiles: each headphone's recommended one first, then those
# made from other people's measurements. It's searched here, so what's typed
# stays on this computer; only the list and the profiles picked are downloaded.
AUTOEQ = "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/"
AUTOEQ_ENTRY = re.compile(r"^- \[([^\]<>]{1,100})\]\(\./([^\s<>?#]{1,300})\)(?: by ([^\n<>]{1,80}))?\s*$", re.M)
AUTOEQ_DAYS = 30


def download(path, limit):
    request = urllib.request.Request(AUTOEQ + path, headers={"User-Agent": "eq-presets"})
    try:
        with urllib.request.urlopen(request, timeout=10) as reply:
            data = reply.read(limit + 1)
        if len(data) > limit:
            raise ValueError("too large")
        return data.decode("utf-8")
    except (OSError, ValueError) as exc:
        fail("offline", exc)


def autoeq_list(peq):
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "omarchy-eq-presets" / "profiles.json"
    try:
        if time.time() - cache.stat().st_mtime < AUTOEQ_DAYS * 86400:
            out({"ok": True, "autoeq": json.loads(cache.read_text())})
    except (OSError, ValueError):
        pass
    found = AUTOEQ_ENTRY.findall(download("INDEX.md", 3_000_000))[:20000]
    if not found:
        fail("offline", "empty list")
    # Who measured it; and on what, when they did so more than once.
    times = Counter((name, by.split(" on ")[0]) for name, _, by in found)
    found = [(name, path, by.replace(" on ", ", ") if times[name, by.split(" on ")[0]] > 1 else by.split(" on ")[0])
             for name, path, by in found]
    cache.parent.mkdir(parents=True, exist_ok=True)
    peq.atomic_json(cache, found)
    out({"ok": True, "autoeq": found})


def autoeq_take(peq, name, path, source, new_headphones):
    """Add a headphone's AutoEQ preset, to the current headphones or to new ones."""
    listed, model, path = path, name, unquote(path)
    if ".." in path.split("/") or path.startswith("/"):
        fail("missing", name)
    text = download(quote(f"{path}/{path.rsplit('/', 1)[-1]} ParametricEQ.txt"), 50_000)
    state = peq.parse_autoeq(text)
    with peq.locked_state_directory() as fd:
        g = load_groups(peq, peq.user_presets())
        before = peq.load_state(fd)["preset"]
        if new_headphones:
            name = " ".join(name.split())
            if len(name) > 40:      # drop the details: "(2020, worn earpads)"
                name = name.split(" (")[0][:40].strip()
            if name in [h["name"] for h in g["headphones"]]:
                fail("name-taken", name)
            before = add_headphones(peq, g, name)
            here(g)["model"] = model
        play = add(peq, g, f"AutoEQ ({source})" if source else "AutoEQ", state)
        g["sources"][play] = listed
        save_groups(peq, g)
    out({"ok": True, "apply": play, "compare": before})


def balance(peq, group, presets, have):
    """Same loudness and layout for every preset of these headphones: the loudness
    they've been set to, or as close as leaves none of them clipping. Returns the
    names that changed."""
    mine = {n: presets[n] for n in group["presets"]}
    if not mine:
        return []
    before = copy.deepcopy(mine)
    share_layout(list(mine.values()))
    loud = {n: loudness(peq, s) for n, s in mine.items()}
    room = min(loud[n] - max(0.0, peq.estimated_peak_db(s, False)) for n, s in mine.items())
    target = min(group["want"], room)
    for name, s in mine.items():
        s["auto_preamp"] = False
        s["preamp_db"] = max(-30.0, math.floor((target - loud[name]) * 100) / 100)
        if s != before[name]:
            write(peq, have[name], name, s)
    group["level"] = round(target, 3)
    group["layout"] = peq.topology_signature(next(iter(mine.values())))
    return [n for n in mine if mine[n] != before[n]]


def match(peq):
    with peq.locked_state_directory() as fd:
        active, presets = peq.load_state(fd)["preset"], peq.user_presets()
        g = load_groups(peq, presets)
        changed = balance(peq, here(g), presets, files(peq))
        save_groups(peq, g)
    out({"ok": True, "apply": active if active in changed else ""})


def save(peq, name, edit):
    """Keep an edit: the bands it was given, never whatever happens to be playing.
    The preset may move to other headphones, and is levelled with theirs."""
    edit = json.loads(edit)
    with peq.locked_state_directory():
        presets, have = peq.user_presets(), files(peq)
        if name not in presets:
            fail("missing", name)
        g = load_groups(peq, presets)
        presets[name] = peq.sanitize_state({**presets[name], "bands": edit["bands"]})
        write(peq, have[name], name, presets[name])
        group = next((h for h in g["headphones"] if h["name"] == edit.get("headphones")), here(g))
        if name not in group["presets"]:
            for h in g["headphones"]:
                if name in h["presets"]:
                    h["presets"].remove(name)
                    balance(peq, h, presets, have)
            g["labels"][name] = free_label(g, group, g["labels"][name])
            group["presets"].append(name)
        if group["want"] is None:
            group["want"] = round(level(peq, presets[name]), 3)
        balance(peq, group, presets, have)
        g["current"] = group["name"]
        save_groups(peq, g)
    out({"ok": True, "apply": name})


def delete(peq, name, keep):
    """Remove a preset; `keep` sets it aside for restore."""
    with peq.locked_state_directory() as fd:
        presets, have = peq.user_presets(), files(peq)
        if name not in presets:
            fail("missing", name)
        g = load_groups(peq, presets)
        group = next(h for h in g["headphones"] if name in h["presets"])
        if keep:
            peq.atomic_json(deleted_path(peq), {"name": name, "label": g["labels"][name], "headphones": group["name"],
                                                "state": peq.snapshot_payload(presets[name])})
        have[name].unlink()
        group["presets"].remove(name)
        balance(peq, group, presets, have)      # the others may have been held down by it
        save_groups(peq, g)
        state, play = peq.load_state(fd), ""
        if state["preset"] in (name, "Custom") and keep:
            play = group["presets"][0] if group["presets"] else ""
            state["preset"] = "Custom"
            peq.save_state(state, fd)
    out({"ok": True, "apply": play, "deleted": g["labels"][name] if keep else ""})


def restore(peq):
    with peq.locked_state_directory():
        try:
            gone = json.loads(deleted_path(peq).read_text())
        except (OSError, ValueError):
            fail("missing", "")
        if "group" in gone:
            play = restore_headphones(peq, gone)
            deleted_path(peq).unlink()
            out({"ok": True, "apply": play})
        name, presets = gone["name"], peq.user_presets()
        g = load_groups(peq, presets)
        write(peq, free_path(peq, name), name, peq.sanitize_state(gone["state"]))
        group = next((h for h in g["headphones"] if h["name"] == gone["headphones"]), here(g))
        g["labels"][name] = free_label(g, group, gone.get("label") or name)
        group["presets"].append(name)
        if group["want"] is not None:
            balance(peq, group, peq.user_presets(), files(peq))
        g["current"] = group["name"]
        save_groups(peq, g)
        deleted_path(peq).unlink()
    out({"ok": True, "apply": name})


def read(peq, backend):
    # Through the backend itself, so its locking and validation apply.
    try:
        run = subprocess.run([sys.executable, "-I", str(backend), "status"],
                             capture_output=True, text=True, timeout=10)
        state = json.loads(run.stdout)
    except (subprocess.SubprocessError, ValueError) as exc:
        fail("status", exc)

    def entry(name, s, user):
        return {"name": name, "label": g["labels"].get(name, name), "user": user, "bands": s["bands"],
                "curve": [round(peq.response_db(s, f, False), 2) for f in FREQS],
                "preamp": round(peq.effective_preamp(s), 2)}

    with peq.locked_state_directory() as fd:
        user = peq.user_presets()
        first_run = not user and not groups_path(peq).exists()
        g = load_groups(peq, user)
        if first_run:       # start on a flat preset, as new headphones do
            name = add(peq, g, "Flat")
            save_groups(peq, g)
            playing = peq.load_state(fd)
            playing.update({k: v for k, v in peq.user_presets()[name].items() if k in ("bands", "preamp_db", "auto_preamp")}, preset=name)
            peq.save_state(playing, fd)
    if first_run:
        return read(peq, backend)
    with peq.locked_state_directory():
        for h in g["headphones"]:
            if state.get("preset") in h["presets"] and h["last"] != state["preset"]:
                h["last"] = state["preset"]
                save_groups(peq, g)

    def mine(name, s, group):
        off = level(peq, s) - group["level"]
        return {**entry(name, s, True), "headphones": group["name"], "autoeq": g["sources"].get(name, ""),
                "off": round(off, 1) if abs(off) > TOLERANCE else 0,
                "gap": peq.topology_signature(s) != group["layout"]}

    current = entry("", peq.sanitize_state(state), False)
    out({
        "ok": True,
        "enabled": bool(state.get("enabled")),
        "preset": str(state.get("preset", ""))[:80],
        "preamp": current["preamp"],
        "peak": round(float(state.get("estimated_peak_db", 0)), 1),
        "clipping": bool(state.get("headroom_warning")),
        "live": bool((state.get("runtime") or {}).get("node_present")),
        "curve": current["curve"],
        "headphones": [h["name"] for h in g["headphones"]],
        "current": g["current"],
        "models": {h["name"]: h["model"] or "" for h in g["headphones"]},
        "levels": {h["name"]: h["level"] for h in g["headphones"]},
        "presets": [mine(n, user[n], h) for h in g["headphones"] for n in sorted(h["presets"], key=lambda n: g["labels"][n].lower())],
    })


def main():
    args = sys.argv[1:]
    backend = Path(args[0]) if args else Path()
    if not backend.is_file():
        fail("no-backend", backend)
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("peqctl", backend)
    peq = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(peq)
    action = args[1:] or ["read"]
    try:
        if action[0] == "rename" and len(action) == 3:
            rename(peq, action[1], action[2])
        elif action[0] == "new" and len(action) == 2:
            new(peq, action[1])
        elif action[0] == "import" and len(action) == 2:
            import_autoeq(peq, action[1])
        elif action[0] == "copy" and len(action) == 2:
            new(peq, action[1], action[1])
        elif action[0] == "save" and len(action) == 3:
            save(peq, action[1], action[2])
        elif action[0] in ("delete", "discard") and len(action) == 2:
            delete(peq, action[1], action[0] == "delete")
        elif action == ["aeq-list"]:
            autoeq_list(peq)
        elif action[0] in ("aeq-add", "aeq-import") and len(action) == 4:
            autoeq_take(peq, *action[1:], action[0] == "aeq-add")
        elif action == ["restore"]:
            restore(peq)
        elif action[0] in ("hp-select", "hp-add", "hp-rename") and len(action) == 2:
            headphones(peq, *action)
        elif action[0] == "hp-remove" and len(action) == 2:
            remove_headphones(peq, action[1])
        elif action == ["match"]:
            match(peq)
        elif action == ["read"]:
            read(peq, backend)
        fail("usage")
    except (peq.PeqError, OSError, KeyError, TypeError, ValueError) as exc:
        fail("action", exc)


if __name__ == "__main__":
    main()
