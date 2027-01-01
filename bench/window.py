#!/usr/bin/env python3
"""Two builds of Browser against each other, turn about: what a person waits for, and what it costs while nothing happens.

  bench/window.py <before.app> <after.app> <results.json> [--runs 5] [--pages 20000]

Both get the same invented files of the older version: a history, 100 open tabs of a page served here, settings. The newer
one brings them over in a launch of its own first, untimed. Every launch goes through the focus guard and has its own folder.
"""
import argparse, ctypes, http.server, json, os, pathlib, random, shutil, sqlite3, statistics as st, subprocess, sys, tempfile, threading, time
ap = argparse.ArgumentParser(); ap.add_argument("before"); ap.add_argument("after"); ap.add_argument("out")
ap.add_argument("--runs", type=int, default=5); ap.add_argument("--pages", type=int, default=20000); a = ap.parse_args()
here = pathlib.Path(__file__).resolve().parent; quiet = pathlib.Path.home() / "aza/std/Gallery/scripts/quiet/quiet.sh"
work = pathlib.Path(tempfile.mkdtemp(prefix="browser-window-", dir=here.parent / "build"))

class Site(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *x): super().__init__(*x, directory=str(here / "site"))
    def do_GET(self):
        if "/filters" in self.path: self.send_response(200); self.end_headers(); self.wfile.write(b"||ads.example^\n"); return
        super().do_GET()
    def log_message(self, *x): pass
site = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site); threading.Thread(target=site.serve_forever, daemon=True).start()
base = f"http://localhost:{site.server_port}"

def seed(folder):
    folder.mkdir(parents=True); db = sqlite3.connect(folder / "history.db"); today = time.time() / 86400; r = random.Random(7)
    db.executescript("""CREATE TABLE visits(id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL DEFAULT '', bare TEXT NOT NULL, ltitle TEXT NOT NULL DEFAULT '', words TEXT NOT NULL,
      host TEXT NOT NULL, site TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, last REAL NOT NULL, frecency REAL NOT NULL);
      CREATE INDEX visits_last ON visits(last); CREATE INDEX visits_host ON visits(host); CREATE INDEX visits_site ON visits(site); CREATE INDEX visits_frecency ON visits(frecency);
      CREATE TABLE picks(input TEXT NOT NULL, url TEXT NOT NULL, uses REAL NOT NULL, day REAL NOT NULL, PRIMARY KEY(input, url)) WITHOUT ROWID;
      CREATE TABLE openings(site TEXT NOT NULL, slot INTEGER NOT NULL, after TEXT NOT NULL, uses REAL NOT NULL, day REAL NOT NULL, PRIMARY KEY(site, slot, after)) WITHOUT ROWID;""")
    spaced = lambda s: "".join(c if c.isalnum() else " " for c in s)
    for i in range(a.pages):
        site_ = f"site{i % 997}.example"; bare = f"{site_}/section/{i % 31}/article-{i}"; title = f"Article {i} about subject {i % 113} and its {i % 17} parts"; day = today - r.random() * 400
        db.execute("INSERT INTO visits(url,title,bare,ltitle,words,host,site,count,last,frecency) VALUES(?,?,?,?,?,?,?,?,?,?)",
                   (f"https://{bare}", title, bare, title.lower(), " " + spaced(bare) + " " + spaced(title.lower()), site_, site_, 1 + i % 9, day * 86400, day + r.random() * 60))
    db.commit(); db.close()
    (folder / "tabs.json").write_text(json.dumps({"tabs": [{"url": f"{base}/page.html?tab={n}", "title": f"Page {n}"} for n in range(100)], "selected": 0}))
    (folder / "settings.json").write_text(json.dumps({"filterLists": [f"{base}/filters.txt"], "searchTemplate": f"{base}/?q=%s"}))

lib = ctypes.CDLL(None); lib.responsibility_get_pid_responsible_for_pid.restype = ctypes.c_int
class Usage(ctypes.Structure): _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in "user system pkg_wk int_wk pageins wired resident footprint start exit cu cs cp ci cpg ce diskr diskw d m e l lm fp b1 b2 b3 b4 b5 b6 b7 b8 b9 b10".split()]
class Base(ctypes.Structure): _fields_ = [("n", ctypes.c_uint32), ("d", ctypes.c_uint32)]
tb = Base(); lib.mach_timebase_info(ctypes.byref(tb))
def usage(root):
    pids = (ctypes.c_int * 16384)(); n = lib.proc_listallpids(pids, ctypes.sizeof(pids)); cpu, mem, count, own = {}, 0, 0, 0
    for p in pids[:n]:
        if p != root and lib.responsibility_get_pid_responsible_for_pid(p) != root: continue
        u = Usage()
        if lib.proc_pid_rusage(p, 4, ctypes.byref(u)) == 0:
            cpu[p] = (u.user + u.system) * tb.n / tb.d / 1e6; mem += u.footprint; count += 1
            if p == root: own = u.footprint
    return cpu, mem / 2**20, count, own / 2**20

def launch(app, folder, timed=True):
    exe = pathlib.Path(app) / "Contents/MacOS/Browser"; log = work / "times.txt"; log.unlink(missing_ok=True)
    args = " ".join(f"'{x}'" for x in ["-browserStore", folder, "-browserBenchWindow", log])
    # In a session of its own, so its web processes answer to it and not to this terminal.
    p = subprocess.Popen(["bash", "-c", f"source {quiet}; quiet '{app}'; QUIET_MEASURE=1 DYLD_INSERT_LIBRARIES=$QUIET exec '{exe}' {args} >/dev/null 2>&1"], start_new_session=True)
    check = subprocess.run(["bash", "-c", f"source {quiet}; sleep 0.3; quiet_check {p.pid}"], capture_output=True, text=True)
    if check.returncode: sys.exit(check.stdout + check.stderr)
    end = time.time() + 150
    while not log.exists() and p.poll() is None and time.time() < end: time.sleep(.1)
    if not log.exists(): p.kill(); sys.exit(f"{app}: no answer")
    time.sleep(1); c0, *_ = usage(p.pid); t0 = time.time(); time.sleep(16); c1, mem, n, own = usage(p.pid); s = time.time() - t0
    p.wait(timeout=60); out = {}
    for line in log.read_text().split("\n"):
        if line: k, v = line.split(); out.setdefault(k, []).append(float(v))
    out.pop("idle"); out = {k: v for k, v in out.items()}
    out |= {"idle_cpu_pct": [sum(c1[p_] - c0.get(p_, 0) for p_ in c1) / s / 10], "memory_mb": [mem], "own_memory_mb": [own], "processes": [n]}
    return out

sets = {}
for name, app in (("before", a.before), ("after", a.after)):
    warm = work / f"warm-{name}"; seed(warm); launch(app, warm); sets[name] = (app, warm)
runs, load = {"before": [], "after": []}, [os.getloadavg()[0]]
for n in range(a.runs):
    for name in (("before", "after") if n % 2 == 0 else ("after", "before")):
        app, warm = sets[name]; folder = work / "run"; shutil.rmtree(folder, ignore_errors=True); subprocess.run(["cp", "-Rc", warm, folder], check=True)
        runs[name].append(launch(app, folder)); load.append(round(os.getloadavg()[0], 1))
result = {"when": time.strftime("%Y-%m-%d %H:%M"), "runs": a.runs, "pages": a.pages, "tabs": 100, "load": load}
for name in runs:
    result[name] = {}
    for k in sorted({k for r in runs[name] for k in r}):
        v = sorted(x for r in runs[name] for x in r.get(k, []))
        result[name][k] = {"median": round(st.median(v), 2), "p95": round(v[min(len(v) - 1, int(len(v) * .95))], 2), "min": round(v[0], 2), "max": round(v[-1], 2), "n": len(v)}
json.dump(result, open(a.out, "w"), indent=1); shutil.rmtree(work)
for k in result["after"]: print(f"{k:16} {result['before'].get(k, {}).get('median')} -> {result['after'][k]['median']}")
print("load", load)
