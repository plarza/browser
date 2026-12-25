#!/usr/bin/env python3
"""Five invented years of browsing, for filming and trying Browser at the size it reaches.

years.py seed <folder>   what the version before this one kept there: 131,072 visits' pages, 128 tabs, icons, downloads
years.py serve [port]    the pages those tabs and that history point at, on this machine
"""
import hashlib, json, pathlib, random, sqlite3, struct, sys, time, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 18230
FIRST = "Harbour Lantern Fern Maple Quiet Orbit Tin Salt North Copper Willow Paper Stone River Amber Field Cloud Marble Violet Ember".split()
LAST = "Tides Post Fable Route Kitchen Notes Works Letters Wind Almanac Garden Press Workshop Journal Library Market Studio Atlas Radio Table".split()
COLOURS = ["#1b6f8a", "#b5451f", "#3d7a45", "#c48a12", "#3a5fc4", "#8a3f77", "#22252b", "#6b7178", "#0f8f7f", "#a3324a", "#5a4fcf", "#7a5a36"]
SITES = [(f"{a} {b}", f"{a}{b}".lower() + ".localhost", COLOURS[(i * 7 + j * 5) % len(COLOURS)]) for j, b in enumerate(LAST) for i, a in enumerate(FIRST)]
OPEN = ["Morning", "A walk along", "Bread that waits for", "Letters from", "The long way to", "Notes on", "Rain by", "How to mend", "Eleven maps of", "What the gulls know about"]
ABOUT = ["the breakwater", "rust and patience", "the old ferry", "winter gardens", "a borrowed boat", "slow ovens", "small engines", "the night market", "quiet rooms", "paper boats", "the last tram", "tide tables"]


def title(n): return f"{OPEN[n % len(OPEN)]} {ABOUT[n // len(OPEN) % len(ABOUT)]}" + (f", part {n // 120 + 1}" if n >= 120 else "")
def slug(n): return title(n).lower().replace(" ", "-").replace(",", "") if n else ""


def icon(colour, letter):
    n = int(colour[1:], 16); col = (n >> 16, n >> 8 & 255, n & 255); k = ord(letter) % 4; rows = b""
    for y in range(96):
        row = b"\0"
        for x in range(96):
            dx, dy = max(20 - x, x - 75, 0), max(20 - y, y - 75, 0); inside = dx * dx + dy * dy <= 400; u, v = x - 47.5, y - 47.5
            mark = [400 < u * u + v * v < 900, abs(u) + abs(v) < 28, abs(v + 10) < 5 and abs(u) < 26 or abs(v - 10) < 5 and abs(u) < 26, u * u + v * v < 560 and u > -6][k]
            row += bytes((255, 255, 255) if mark and inside else col) + (b"\xff" if inside else b"\0")
        rows += row
    part = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", 96, 96, 8, 6, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b"")


def seed(root):
    root.mkdir(parents=True, exist_ok=True)
    r = random.Random(5); now = time.time(); base = lambda host: f"http://{host}:{PORT}/"
    db = sqlite3.connect(root / "history.db")
    db.executescript("""CREATE TABLE visits(id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL DEFAULT '', bare TEXT NOT NULL, ltitle TEXT NOT NULL DEFAULT '', words TEXT NOT NULL, host TEXT NOT NULL, site TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1, last REAL NOT NULL, frecency REAL NOT NULL);
CREATE TABLE picks(input TEXT NOT NULL, url TEXT NOT NULL, uses REAL NOT NULL, day REAL NOT NULL, PRIMARY KEY(input, url)) WITHOUT ROWID;
CREATE TABLE openings(site TEXT NOT NULL, slot INTEGER NOT NULL, after TEXT NOT NULL, uses REAL NOT NULL, day REAL NOT NULL, PRIMARY KEY(site, slot, after)) WITHOUT ROWID;""")
    rows = []
    for n in range(131072):
        s = n % len(SITES); page = n // len(SITES); name, host, _ = SITES[s]
        last = now - 60 - (n / 131072) ** 1.3 * 5 * 365 * 86400 - r.random() * 3600
        rows.append((base(host) + slug(page), f"{title(page)} · {name}" if page else name, max(1, 9 - page) if s < 24 else 1, last, last / 86400 + (60 - s - page * 6 if s < 24 else 0)))
    db.executemany("INSERT INTO visits(url,title,bare,words,host,site,count,last,frecency) VALUES(?,?,'','','','',?,?,?)", rows); db.commit(); db.close()
    (root / "Favicons").mkdir(exist_ok=True)
    for name, host, colour in SITES:
        (root / "Favicons" / hashlib.sha256(("browser.icon." + host).encode()).hexdigest()).write_bytes(icon(colour, name[0]))
    tabs = [{"url": base(SITES[i % 40][1]) + slug(i // 40 * 9 + i % 7), "title": f"{title(i // 40 * 9 + i % 7)} · {SITES[i % 40][0]}"} for i in range(128)]
    (root / "tabs.json").write_text(json.dumps({"tabs": tabs, "selected": 0}))
    (root / "settings.json").write_text(json.dumps({"searchTemplate": f"http://localhost:{PORT}/search?q=%s", "filterLists": [f"http://localhost:{PORT}/filters.txt"]}))
    (root / "downloads.json").write_text(json.dumps([{"name": f"{title(i)}.pdf", "file": f"file:///x/{i}.pdf", "site": SITES[i][1], "state": "finished", "size": 482133 + i * 9137} for i in range(24)]))


def page(host, path):
    name, _, colour = next((s for s in SITES if s[1] == host), ("Search", host, "#3a5fc4"))
    head = path.strip("/").replace("-", " ").capitalize() or name; k = zlib.crc32((host + path).encode())
    def art(i):
        a, b, c = (COLOURS[(k + i * 5 + j) % len(COLOURS)] for j in (1, 4, 9))
        return f'<svg viewBox="0 0 640 360" preserveAspectRatio="xMidYMid slice"><rect width="640" height="360" fill="{a}"/><circle cx="{120 + (k + i * 97) % 400}" cy="{90 + k % 120}" r="{60 + k % 50}" fill="{b}" opacity=".85"/><path d="M0 {230 + k % 60} Q160 {150 + i * 13 % 90} 320 240 T640 {220 + k % 50} V360 H0Z" fill="{c}" opacity=".9"/></svg>'
    text = lambda i: " ".join(["The boats come in late and the gulls keep the breakwater to themselves.", "Nobody here writes the times down, since everybody was told them once.", "You learn it from the rope, the smell of tar and the second bell.", "It takes most of a winter, and then it takes no time at all."][(i + j) % 4] for j in range(5))
    body = "".join(f"<h2>{title(k % 97 + i)}</h2><p>{text(i)}</p>{art(i) if i % 2 else ''}<p>{text(i + 1)}</p>" for i in range(14))
    links = "".join(f'<li><a href="/{slug(k % 50 + i + 1)}">{title(k % 50 + i + 1)}</a></li>' for i in range(6))
    return f"""<!doctype html><html lang=en><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>{head} · {name}</title><link rel=icon href=/icon.png>
<style>:root{{color-scheme:light dark}}body{{margin:0;font:18px/1.6 Georgia,serif;background:light-dark(#fff,#141414);color:light-dark(#1c1c1c,#e8e8e8)}}header{{background:{colour};color:#fff;padding:20px;font:700 20px system-ui}}main{{max-width:680px;margin:auto;padding:20px}}h1{{font-size:34px;line-height:1.15}}svg{{width:100%;border-radius:12px;display:block}}a{{color:light-dark({colour},#9bc1ff)}}input{{font:18px system-ui;width:100%;box-sizing:border-box;padding:12px}}</style>
<header>{name}</header><main><h1>{head}</h1>{art(0)}<ul>{links}</ul><form action=/found><input name=q placeholder="Search {name}"></form>{body}</main></html>"""


class Pages(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def do_GET(self):
        host = self.headers.get("Host", "localhost").split(":")[0]; path = self.path.split("?")[0]
        if path.endswith("filters.txt"): kind, body = "text/plain", b"||ads.example^\n"
        elif path in ("/icon.png", "/favicon.ico", "/apple-touch-icon.png"):
            s = next((s for s in SITES if s[1] == host), ("Search", host, "#3a5fc4")); kind, body = "image/png", icon(s[2], s[0][0])
        else: kind, body = "text/html; charset=utf-8", page(host, path).encode()
        self.send_response(200); self.send_header("Content-Type", kind); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)


if sys.argv[1] == "seed": seed(pathlib.Path(sys.argv[2]))
else: ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2]) if len(sys.argv) > 2 else PORT), Pages).serve_forever()
