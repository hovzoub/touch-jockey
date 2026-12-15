#!/bin/bash
# Guesses genres from the audio of the library's tracks, for Touch Jockey to show where a
# file's genre tag is missing or vague (see GenreSuggestions.swift).
#
#   scripts/genres/tj-genres.sh [--remote] [--limit N] [--force]
#
# Needs Docker. Builds the tj-essentia image (Essentia + TensorFlow) the first time, downloads
# the model (about 20 MB, Discogs-EffNet by the MTG at UPF, CC BY-NC-SA 4.0) into
# ~/Library/Caches/TouchJockey/essentia-models, then classifies each track whose file is on
# this Mac, about 2–8 s a track. Results are merged into
# ~/Library/Application Support/TouchJockey/genre-suggestions.json, saved every 10 tracks, so
# Ctrl-C loses little and a rerun goes on where it stopped: tracks already there with the same
# size and date are skipped (--force does them again). --limit N does at most N tracks.
# --remote also does the tracks that are only on the music server (Settings → Library → Music
# server): each file is copied over SSH into ~/Library/Caches/TouchJockey/genre-fetch, three
# at a time and a few ahead of the model, and deleted once it's classified. Nothing on the server is changed, and
# the app's own mirror folder isn't touched.
# Only the raw Discogs labels are stored; the app maps them to its genre names.
# Touch Jockey picks the file up at its next scan (Rescan in Settings, or a relaunch).
# Remove the image with: docker rmi tj-essentia
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
IMAGE=tj-essentia
MODELS="$HOME/Library/Caches/TouchJockey/essentia-models"
BASE=https://essentia.upf.edu/models

command -v docker >/dev/null || { echo "Docker isn't installed." >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker isn't running: start Docker Desktop first." >&2; exit 1; }

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "Building the $IMAGE image (once, a few minutes)…"
  docker build -t "$IMAGE" "$HERE"
fi

mkdir -p "$MODELS"
for f in feature-extractors/discogs-effnet/discogs-effnet-bs64-1.pb \
         classification-heads/genre_discogs400/genre_discogs400-discogs-effnet-1.pb \
         classification-heads/genre_discogs400/genre_discogs400-discogs-effnet-1.json; do
  name="$(basename "$f")"
  if [ ! -s "$MODELS/$name" ]; then
    echo "Downloading $name…"
    curl -fsSL "$BASE/$f" -o "$MODELS/$name.part"
    mv "$MODELS/$name.part" "$MODELS/$name"
  fi
done

exec python3 - "$IMAGE" "$MODELS" "$HERE" "$@" <<'PY'
import json, os, subprocess, sys, tempfile, threading, time

image, models, here, *args = sys.argv[1:]
limit, force, remote = None, False, False
i = 0
while i < len(args):
    if args[i] == "--limit":
        limit = int(args[i + 1]); i += 2
    elif args[i] == "--force":
        force = True; i += 1
    elif args[i] == "--remote":
        remote = True; i += 1
    else:
        sys.exit(f"Unknown option {args[i]}. Use --remote, --limit N or --force.")

def setting(key):
    r = subprocess.run(["defaults", "read", "dev.touchjockey.app", key], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None

host = root = mirror = None
if remote:
    host, root, mirror = setting("remoteSourceHost"), setting("remoteSourceRoot"), setting("remoteSourceMirror")
    if not (host and root and mirror):
        sys.exit("--remote: no music server is set up in Touch Jockey (Settings → Library → Music server).")

support = os.path.expanduser("~/Library/Application Support/TouchJockey")
library = os.path.join(support, "library-v2.json")
out_path = os.path.join(support, "genre-suggestions.json")

tracks = json.load(open(library))
try:
    results = json.load(open(out_path))
except (OSError, ValueError):
    results = {}

todo, local, server_only = [], 0, 0
for t in tracks:
    path, size, modified = t.get("path"), t.get("size"), t.get("modified")
    if not path or size is None or modified is None:
        continue
    if os.path.isfile(path):
        local += 1; where = "local"
    elif remote and t.get("onRemote") and path.startswith(mirror.rstrip("/") + "/"):
        server_only += 1; where = "server"
    else:
        continue
    old = results.get(path)
    if not force and old and old.get("size") == size and old.get("modified") == modified:
        continue
    todo.append((path, size, modified, where))
if limit is not None:
    todo = todo[:limit]
print(f"{local} tracks on this Mac" + (f", {server_only} only on {host}" if remote else "") +
      f"; {len(todo)} to classify.", flush=True)
if not todo:
    sys.exit(0)

def save():
    fd, tmp = tempfile.mkstemp(dir=support, prefix=".genre-suggestions.", suffix=".json")
    with os.fdopen(fd, "w") as f:
        json.dump(results, f, ensure_ascii=False, sort_keys=True)
    os.replace(tmp, out_path)

# Mount the tracks' folders read-only, each at /m + its path on this Mac.
parents = sorted({os.path.dirname(p) for p, _, _, w in todo if w == "local"})
mounts = []
for d in parents:
    if not any(d == m or d.startswith(m + "/") for m in mounts):
        mounts.append(d)
if len(mounts) > 40:
    mounts = [os.path.commonpath(mounts)]
volumes = []
for m in mounts:
    volumes += ["-v", f"{m}:/m{m}:ro"]
# Server files are copied here first, a few at a time, and deleted once classified.
fetch_dir = os.path.expanduser("~/Library/Caches/TouchJockey/genre-fetch")
if any(w == "server" for *_, w in todo):
    os.makedirs(fetch_dir, exist_ok=True)
    for f in os.listdir(fetch_dir):  # left over from a run that was killed
        os.remove(os.path.join(fetch_dir, f))
    volumes += ["-v", f"{fetch_dir}:/f:ro"]
ahead = threading.Semaphore(5)  # copies on disk at once
write_lock = threading.Lock()
fetched = {}  # library path -> temp copy
fetch_failed = []

def fetch(path, size, n):
    """Copies one server file into fetch_dir (no change on the server); its temp path, or None."""
    import shlex, unicodedata
    rel = unicodedata.normalize("NFC", os.path.relpath(path, mirror))
    dest = os.path.join(fetch_dir, f"{n}{os.path.splitext(path)[1].lower()}")
    remote_path = root.rstrip("/") + "/" + rel
    for attempt in range(3):
        with open(dest + ".part", "wb") as out:
            # One connection per copy: through a tunnel, parallel connections are much faster
            # than one shared one.
            r = subprocess.run(["ssh", "-o", "BatchMode=yes", host, "cat -- " + shlex.quote(remote_path)],
                               stdout=out, stderr=subprocess.PIPE, timeout=max(120, size / 200_000))
        if r.returncode == 0 and os.path.getsize(dest + ".part") == size:
            os.replace(dest + ".part", dest)
            return dest
        time.sleep(2 * (attempt + 1))
    try: os.remove(dest + ".part")
    except OSError: pass
    return None

name = f"tj-genres-{os.getpid()}"
cmd = ["docker", "run", "--rm", "-i", "--name", name, "--platform", "linux/amd64", "-e", "TF_CPP_MIN_LOG_LEVEL=3",
       "-v", f"{models}:/models:ro", "-v", f"{here}:/app:ro", *volumes, image, "python", "-u", "/app/classify.py"]
proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8",
                        start_new_session=True)  # Ctrl-C reaches this script only; it stops the container.
stamps = {p: (s, m) for p, s, m, _ in todo}
expected = len(todo)
def send(line):
    with write_lock:
        proc.stdin.write(line); proc.stdin.flush()

def feed():  # in threads, so a long list can't block on a full pipe, and copies run ahead
    import queue
    global expected
    jobs = queue.Queue()
    try:
        for n, (p, size, _, where) in enumerate(todo):
            if where == "local":
                send(f"/m{p}\t{p}\n")
            else:
                jobs.put((n, p, size))
        def worker():
            global expected
            while True:
                try:
                    n, p, size = jobs.get_nowait()
                except queue.Empty:
                    return
                ahead.acquire()
                try:
                    dest = fetch(p, size, n)
                except subprocess.TimeoutExpired:
                    dest = None
                if dest is None:
                    with write_lock:
                        fetch_failed.append(p); expected -= 1
                    ahead.release()
                    print(f"  couldn't copy {os.path.basename(p)} from {host}", flush=True)
                    continue
                fetched[p] = dest
                send(f"/f/{os.path.basename(dest)}\t{p}\n")
        workers = [threading.Thread(target=worker, daemon=True) for _ in range(3)]
        for w in workers: w.start()
        for w in workers: w.join()
        proc.stdin.close()
    except (BrokenPipeError, ValueError):
        pass
threading.Thread(target=feed, daemon=True).start()

def drop_copy(path):
    dest = fetched.pop(path, None)
    if dest:
        try: os.remove(dest)
        except OSError: pass
        ahead.release()

import signal
def stop(*_):
    raise KeyboardInterrupt
signal.signal(signal.SIGTERM, stop)  # a plain kill stops as cleanly as Ctrl-C

started, done, failed, unsaved = time.time(), 0, 0, 0
try:
    for line in proc.stdout:
        if not line.startswith("TJ\t"):
            continue
        r = json.loads(line[3:])
        drop_copy(r["path"])
        done += 1
        label = os.path.basename(r["path"])
        if "error" in r:
            failed += 1
            print(f"[{done}/{expected}] {label}: couldn't read it ({r['error']})", flush=True)
            continue
        size, modified = stamps[r["path"]]
        results[r["path"]] = {"size": size, "modified": modified, "styles": r["styles"]}
        best = r["styles"][0]
        print(f"[{done}/{expected}] {label}: {best[0]} {best[1]:.2f} ({r['seconds']} s)", flush=True)
        unsaved += 1
        if unsaved >= 10:
            save(); unsaved = 0
    proc.wait()
except KeyboardInterrupt:
    print("\nStopping…", flush=True)
    subprocess.run(["docker", "kill", name], capture_output=True)
finally:
    if unsaved:
        save()
    for p in list(fetched):
        drop_copy(p)
mins = (time.time() - started) / 60
print(f"Classified {done - failed} tracks ({failed} unreadable, {len(fetch_failed)} not copied) in {mins:.1f} min. "
      f"Saved to {out_path}.")
print("Touch Jockey shows the guesses after its next scan (Settings → Rescan, or relaunch).")
PY
