#!/usr/bin/env python3
"""Regression checks with isolated folders and a fake action backend.

Run inside nix develop: python3 tests/check.py
No live wallpaper commands or user folders are changed.
"""
import json
import http.server
import struct
import threading
import zlib
import importlib.util
from unittest.mock import patch
import os
from pathlib import Path
import subprocess
import shutil
import sys
import tempfile
import time

PROJECT = Path(__file__).resolve().parent.parent
BACKEND = PROJECT / "scripts/backend.py"


def wait_for(read, predicate, seconds=10):
    deadline = time.monotonic() + seconds
    last = None
    while time.monotonic() < deadline:
        try:
            last = read()
            if predicate(last):
                return last
        except (subprocess.CalledProcessError, json.JSONDecodeError):
            pass
        time.sleep(0.1)
    raise AssertionError(f"Timed out; last state: {last}")


with tempfile.TemporaryDirectory(prefix="wallpick-test-") as directory:
    root = Path(directory)
    pictures = root / "pictures"
    pictures.mkdir()
    # The real Steam folders and steamcmd login stay out of the checks.
    env = dict(os.environ, WALLPICK_PICTURES_DIR=str(pictures), WALLPICK_STEAM_DIR=str(root / "steam"),
               XDG_DATA_HOME=str(root / "data"), XDG_CONFIG_HOME=str(root / "config"),
               XDG_STATE_HOME=str(root / "state"),
               XDG_CACHE_HOME=str(root / "cache"))

    def scan():
        return json.loads(subprocess.check_output([sys.executable, str(BACKEND), "scan"], env=env))

    assert not scan()["current"]
    assert all(not source["items"] for source in scan()["sources"].values())
    anime = pictures / "random_konachan"
    anime.mkdir()
    image = anime / "test image;literal.jpg"
    image.write_bytes(b"fixture-one")
    marker = pictures / ".current-wallpaper"
    marker.mkdir()
    current = marker / "wallpaper.jpg"
    current.write_bytes(image.read_bytes())
    before = scan()
    assert before["appliedPath"] == str(image)
    old_url = before["current"]["url"]
    os.utime(current, ns=(current.stat().st_atime_ns, current.stat().st_mtime_ns + 1_000_000))
    assert scan()["current"]["url"] != old_url

    gooner = pictures / "random_gooner"
    gooner.mkdir()
    (gooner / "separate.jpg").write_bytes(b"separate")
    current.write_bytes(b"separate")
    data = scan()
    assert data["appliedPath"] == str(gooner / "separate.jpg")
    assert all(item["source"] != "gooner" for item in data["sources"]["recent"]["items"])
    current.write_bytes(image.read_bytes())

    favorite = json.loads(subprocess.check_output(
        [sys.executable, str(BACKEND), "favorite-selected", str(image)], env=env))
    assert Path(favorite["path"]).read_bytes() == image.read_bytes()
    outside = root / "outside.jpg"
    outside.write_bytes(b"outside")
    assert subprocess.run([sys.executable, str(BACKEND), "favorite-selected", str(outside)],
                          env=env, capture_output=True).returncode != 0
    print("PASS: empty folders, current matching, image cache revision, separate source, favorite boundaries")
    sys.path.insert(0, str(BACKEND.parent))
    module_spec = importlib.util.spec_from_file_location("wallpick_backend", BACKEND)
    backend = importlib.util.module_from_spec(module_spec)
    sys.dont_write_bytecode = True
    module_spec.loader.exec_module(backend)
    original_images = backend.images
    original_digest = backend.digest
    def interrupted_digest(path):
        if path == current:
            raise FileNotFoundError("marker replaced during scan")
        return original_digest(path)
    def disappearing_images(folder):
        return original_images(folder) + ([anime / "vanished.jpg"] if folder == anime else [])
    with patch.dict(os.environ, WALLPICK_PICTURES_DIR=str(pictures)), \
         patch.object(backend, "digest", interrupted_digest), \
         patch.object(backend, "images", disappearing_images):
        interrupted = backend.scan()
        assert not interrupted["current"]
        assert len(interrupted["sources"]["anime"]["items"]) == 1
    print("PASS: replaced current marker and disappearing gallery files preserve catalog")

    stub = root / "actions-stub.py"
    stub.write_text(f"#!{sys.executable}\n" + '''import json, os, pathlib, sys, time
root = pathlib.Path(os.environ['WALLPICK_TEST_ROOT'])
if sys.argv[1] == 'shuffle':
    counter = root / 'draws'
    draw = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(draw))
    if draw > 1:
        time.sleep(1)
    if draw == 3:
        raise SystemExit(1)
    print(json.dumps({'source': sys.argv[3], 'page': int(sys.argv[4]), 'more': True,
                      'results': [{'key': f'draw:{draw}', 'id': '1'}]}))
    raise SystemExit(0)
if sys.argv[1] == 'search':
    (root / 'search-argv.json').write_text(json.dumps(sys.argv[1:]))
    source, page = sys.argv[3], int(sys.argv[4])
    if sys.argv[5:] == ['first']:
        time.sleep(1)
    if sys.argv[5:] == ['partial']:
        # A fast board first, everything a second later, then cached previews.
        def lines(ids, **more):
            print(json.dumps({'source': source, 'page': page, 'results': [{'key': i, 'id': i} for i in ids], **more}), flush=True)
        lines('abcd', partial=True)
        time.sleep(1)
        lines('axbycd', more=True)
        time.sleep(1)
        print(json.dumps({'previews': {'x': 'file:///cache/x.jpg'}}), flush=True)
        raise SystemExit(0)
    if sys.argv[5:] in (['sparse'], ['empty']):
        # Filters can leave a page empty although later pages still match.
        hit = sys.argv[5] == 'sparse' and page == 3
        print(json.dumps({'source': source, 'page': page, 'more': not hit,
                          'results': [{'key': f'{source}:hit', 'id': '1'}] if hit else []}))
        raise SystemExit(0)
    # Page 2 repeats one result from page 1, as remote sources sometimes do.
    ids = range((page - 1) * 3, page * 3 + (1 if page == 1 else 0))
    print(json.dumps({'source': source, 'page': page, 'more': page < 2,
                      'results': [{'key': f'{source}:{i}', 'id': str(i)} for i in ids]}))
    raise SystemExit(0)
if sys.argv[1] == 'suggest':
    if sys.argv[4:] == ['slow']:
        time.sleep(1)
    print(json.dumps({'suggestions': [{'name': ' '.join(sys.argv[3:]), 'count': 1, 'replace': 1}]}))
    raise SystemExit(0)
if sys.argv[1] == 'preview':
    (root / 'preview-argv.json').write_text(json.dumps(sys.argv[1:]))
    identifier = sys.argv[4]
    if identifier == 'slow':
        time.sleep(1)
    if identifier == 'bad':
        raise SystemExit(1)
    print(json.dumps({'url': f'file:///cache/danbooru_{identifier}-preview.jpg'}))
    raise SystemExit(0)
(root / 'argv.json').write_text(json.dumps(sys.argv[1:]))
marker = root / 'pictures/.current-wallpaper/wallpaper.jpg'
if (root / 'mode').read_text() == 'fail':
    marker.unlink(missing_ok=True)
    print('simulated network failure', file=sys.stderr)
    raise SystemExit(1)
image = root / 'pictures/random_konachan/new.jpg'
image.write_bytes(b'new-image')
marker.write_bytes(image.read_bytes())
''')
    stub.chmod(0o700)
    (root / "mode").write_text("fail")
    env.update(WALLPICK_TEST_ROOT=str(root),
               QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software")
    runtime = root / "runtime"
    shutil.copytree(PROJECT / "src", runtime / "src")
    shutil.copytree(PROJECT / "scripts", runtime / "scripts")
    shutil.copyfile(stub, runtime / "scripts/actions.py")
    shutil.copyfile(PROJECT / "tests/service.qml", runtime / "src/service-test.qml")
    config = str(runtime / "src/service-test.qml")

    def ipc(function, *arguments):
        return subprocess.check_output(["qs", "-p", config, "ipc", "call", "wallpick-test", function, *arguments],
                                       env=env, text=True, stderr=subprocess.DEVNULL)

    def state():
        return json.loads(ipc("state"))

    with (root / "runtime.log").open("w+") as log:
        process = subprocess.Popen(["qs", "-p", config, "--no-duplicate"], env=env,
                                   stdout=log, stderr=subprocess.STDOUT)
        try:
            wait_for(state, lambda s: not s["scanning"] and bool(s["catalog"]["current"]))
            assert ipc("sliderRegression").strip() == "PASS"
            print("PASS: carousel large-to-small and empty collection changes")
            ipc("randomAnime")
            failed = wait_for(state, lambda s: not s["busy"] and not s["scanning"] and bool(s["error"]))
            assert failed["uncertain"] and failed["catalog"]["current"]
            time.sleep(0.3)
            assert state()["error"], "Refresh must not erase an action error"
            args = json.loads((root / "argv.json").read_text())
            assert args[-2:] == ["tag;literal", "-chibi"], args
            (root / "mode").write_text("success")
            ipc("randomAnime")
            recovered = wait_for(state, lambda s: not s["busy"] and not s["scanning"]
                                 and s["catalog"]["appliedPath"].endswith("new.jpg"))
            assert not recovered["error"] and not recovered["uncertain"]
            assert recovered["undoable"], "A random wallpaper must offer Undo"
            print("PASS: asynchronous failure, persistent error, last-known current, literal argv, recovery")

            for expected in ("Added to favorites", "Already in favorites"):
                ipc("favorite", str(anime / "new.jpg"))
                wait_for(state, lambda s: not s["busy"] and s["message"] == expected)
            assert not state()["undoable"]
            ipc("unfavorite", str(anime / "new.jpg"))
            removed = wait_for(state, lambda s: not s["busy"] and not s["scanning"]
                               and s["message"] == "Removed from favorites")
            flags = {item["name"]: item["favorite"] for item in removed["catalog"]["sources"]["anime"]["items"]}
            assert flags["new.jpg"] is False and flags["test image;literal.jpg"] is True, flags
            assert list((root / "data/Trash/files").iterdir()), "A removed favorite must be recoverable"
            print("PASS: favoriting twice reports the existing favorite, removing one uses the trash")

            ipc("suggest")
            shown = wait_for(lambda: json.loads(ipc("suggestions")), bool)
            assert [entry["name"] for entry in shown] == ["anime kaname -mado"], shown
            ipc("clearSuggestions")
            assert json.loads(ipc("suggestions")) == []
            print("PASS: only the latest text is completed")

            def search_state():
                return json.loads(ipc("searchState"))
            ipc("search")
            found = wait_for(search_state, lambda s: not s["searching"] and s["page"] == 1)
            assert found["keys"] == ["anime:0", "anime:1", "anime:2", "anime:3"] and found["more"], found
            assert not found["busy"], "Search must not occupy the action slot"
            args = json.loads((root / "search-argv.json").read_text())
            assert args == ["search", "--", "anime", "1", "tag;literal", "-chibi"], args
            ipc("searchMore")
            more = wait_for(search_state, lambda s: not s["searching"] and s["page"] == 2)
            assert more["keys"] == [f"anime:{i}" for i in range(6)] and not more["more"], more
            ipc("searchPartial")
            first = wait_for(search_state, lambda s: s["keys"])
            assert first["keys"] == list("abcd") and first["searching"], first
            whole = wait_for(search_state, lambda s: not s["searching"])
            assert whole["keys"] == list("abxycd") and whole["more"] and whole["page"] == 1, whole
            wait_for(lambda: json.loads(ipc("previewState")), lambda s: s["cache"].get("x") == "file:///cache/x.jpg")
            assert search_state()["keys"] == list("abxycd") and not search_state()["error"]
            print("PASS: early results are listed at once and seen cards stay in place")
            ipc("shuffle")
            wait_for(search_state, lambda s: not s["searching"] and s["keys"] == ["draw:1"])
            ipc("shuffle")
            assert search_state()["keys"] == ["draw:1"], "The picture stays until the next draw arrives"
            drawn = wait_for(search_state, lambda s: not s["searching"])
            assert drawn["keys"] == ["draw:2"] and not drawn["busy"], drawn
            ipc("shuffle")
            failed = wait_for(search_state, lambda s: not s["searching"])
            assert failed["error"] and not failed["keys"], failed
            print("PASS: Random draws a new list without applying anything")
            ipc("searchSparse")
            for page in (1, 2):
                empty = wait_for(search_state, lambda s: not s["searching"] and s["page"] == page)
                assert empty["more"] and not empty["keys"], empty
                ipc("searchMore")
            sparse = wait_for(search_state, lambda s: not s["searching"] and s["page"] == 3)
            assert sparse["keys"] == ["anime:hit"] and not sparse["more"], sparse
            ipc("searchEmpty")
            for page in range(1, 6):
                last = wait_for(search_state, lambda s: not s["searching"] and s["page"] == page)
                ipc("searchMore")
            assert not last["more"], "A run of empty pages must end the search"
            print("PASS: empty filtered pages do not end a search, a run of them does")
            ipc("supersede")
            latest = wait_for(search_state, lambda s: not s["searching"] and s["source"] == "general", seconds=15)
            assert latest["keys"] == ["general:0", "general:1", "general:2", "general:3"], latest
            time.sleep(1.2)
            assert search_state()["source"] == "general", "A superseded search must not overwrite the latest"
            ipc("search")
            ipc("clearSearch")
            time.sleep(1.2)
            cleared = search_state()
            assert not cleared["searching"] and not cleared["keys"] and not cleared["source"], cleared
            print("PASS: search lists results beside actions, appends deduplicated pages, supersedes and cancels")

            def preview_state():
                return json.loads(ipc("previewState"))
            ipc("preview", "7")
            cached = wait_for(preview_state, lambda s: not s["running"] and "anime:danbooru_7" in s["cache"])
            assert cached["cache"]["anime:danbooru_7"] == "file:///cache/danbooru_7-preview.jpg", cached
            assert not cached["busy"], "A preview must not occupy the action slot"
            args = json.loads((root / "preview-argv.json").read_text())
            assert args == ["preview", "--", "anime", "7", "https://cdn.donmai.us/sample/7.jpg"], args
            ipc("supersedePreview")
            wait_for(preview_state, lambda s: "anime:danbooru_8" in s["cache"], seconds=15)
            time.sleep(1.2)
            settled = preview_state()
            assert "anime:danbooru_slow" not in settled["cache"] and not settled["failed"], settled
            ipc("preview", "bad")
            failed = wait_for(preview_state, lambda s: not s["running"] and s["failed"])
            assert failed["failed"] == ["anime:danbooru_bad"], failed
            print("PASS: previews Qt cannot load are cached by the backend, superseded and reported on failure")
        except Exception:
            log.flush()
            log.seek(0)
            print(log.read(), file=sys.stderr)
            raise
        finally:
            process.terminate()
            process.wait(timeout=5)

    # Exercise the actual popup's asynchronous Image state, with no live backend.
    # PanelWindow requires a Wayland backend even when testing with software rendering.
    if not os.environ.get("WAYLAND_DISPLAY"):
        print("SKIP: popup image regression requires a Wayland session")
        sys.exit(0)
    env["QT_QPA_PLATFORM"] = "wayland"
    shutil.copyfile(PROJECT / "tests/preview.qml", runtime / "src/preview-test.qml")
    config = str(runtime / "src/preview-test.qml")
    valid = root / "valid.png"
    def png_chunk(kind, data):
        return struct.pack("!I", len(data)) + kind + data + struct.pack("!I", zlib.crc32(kind + data))
    valid.write_bytes(b"\x89PNG\r\n\x1a\n" +
        png_chunk(b"IHDR", struct.pack("!2I5B", 1, 1, 8, 2, 0, 0, 0)) +
        png_chunk(b"IDAT", zlib.compress(b"\x00\x80\x90\xa0")) + png_chunk(b"IEND", b""))
    broken = root / "broken.png"
    broken.write_bytes(b"not an image")

    def preview_ipc(function, *args):
        return subprocess.check_output(["qs", "-p", config, "ipc", "call",
            "wallpick-preview-test", function, *args], env=env, text=True, stderr=subprocess.DEVNULL)

    def preview_state():
        return json.loads(preview_ipc("state"))

    with (root / "preview.log").open("w+") as log:
        process = subprocess.Popen(["qs", "-p", config, "--no-duplicate"], env=env,
                                   stdout=log, stderr=subprocess.STDOUT)
        try:
            wait_for(preview_state, lambda s: True)
            valid_url = valid.as_uri() + "?v=1"
            preview_ipc("select", valid_url)
            wait_for(preview_state, lambda s: s["displayed"] == valid_url)
            preview_ipc("select", broken.as_uri())
            wait_for(preview_state, lambda s: bool(s["error"]))
            preview_ipc("apply")
            assert preview_state()["applications"] == 0
            preview_ipc("select", valid_url)
            wait_for(preview_state, lambda s: s["selected"] == valid_url and s["ready"] and not s["error"])
            preview_ipc("apply")
            assert preview_state()["applications"] == 1
            print("PASS: image revision URL, broken preview blocks Apply, preview recovery")
            preview_ipc("localCollection")
            preview_ipc("randomSource", "favorites")
            wait_for(preview_state, lambda s: s["path"] == "two")
            assert preview_state()["applications"] == 1, "Local random must only select"
            for key in ("anime", "general", "gooner"):
                preview_ipc("randomSource", key)
                drawn = preview_state()
                assert drawn["searched"] == f"random {key}:" and drawn["showing"], drawn
                assert drawn["command"] == "" and drawn["applications"] == 1, "Random must only preview"
            preview_ipc("closeResults")
            assert preview_state()["source"] == "favorites"
            print("PASS: category random selects local images and previews remote ones without applying")
            service_command = preview_state()["command"]
            preview_ipc("searchResults")
            found = preview_state()
            assert found["showing"] and found["source"] == "anime" and found["searched"] == "anime:bleach -chibi", found
            assert found["command"] == service_command, "Search must not run a random fetch"
            assert found["key"] == "anime:1" and found["remote"] and found["path"] == "", found
            applied_before = found["applications"]
            preview_ipc("apply")
            assert preview_state()["resultAction"] == "apply:anime:1"
            preview_ipc("favorite")
            assert preview_state()["resultAction"] == "favorite:anime:1"
            assert preview_state()["applications"] == applied_before, "A remote result must not be applied as a file"
            preview_ipc("selectIndex", "1")
            saved = preview_state()
            assert saved["key"] == "anime:2" and not saved["remote"] and saved["applied"], saved
            assert saved["path"] == "/saved/konachan_2.png", saved
            print("PASS: search lists results without applying; Apply/Favorite download only the chosen result")
            preview_ipc("closeResults")
            closed = preview_state()
            assert not closed["showing"] and closed["source"] == "favorites", closed
            print("PASS: leaving results returns to the previous collection")

            hits = {}
            class Previews(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    hits[self.path] = hits.get(self.path, 0) + 1
                    self.send_response(200)
                    self.send_header("Content-Length", str(valid.stat().st_size))
                    self.end_headers()
                    self.wfile.write(valid.read_bytes())

                def log_message(self, *_):
                    pass
            server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Previews)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            base = f"http://127.0.0.1:{server.server_port}"
            preview_ipc("linkedResults", base)
            wait_for(preview_state, lambda s: s["displayed"] == base + "/1.png")
            wait_for(lambda: dict(hits), lambda h: "/2.png" in h)
            time.sleep(0.3)
            preview_ipc("selectIndex", "1")
            wait_for(preview_state, lambda s: s["displayed"] == base + "/2.png" and s["ready"])
            assert hits == {"/1.png": 1, "/2.png": 1}, f"Prefetched previews were downloaded again: {hits}"
            assert preview_ipc("moreRequests").strip() == "1", "A short page must load the next one by itself"
            server.shutdown()
            print("PASS: neighbour previews are reused, a short result page loads the next")

            preview_ipc("closeResults")
            f, r, slash, period, cyrillic_a, cyrillic_ka = 0x46, 0x52, 0x2F, 0x2E, 0x410, 0x41A
            for key, code, expected in [(f, 41, f), (r, 27, r), (slash, 61, slash), (0x5A, 52, 0x5A),
                                        (0x42F, 52, 0x5A), (cyrillic_a, 41, f),
                                        (cyrillic_ka, 27, r), (period, 61, slash), (period, 60, 0), (0x47, 41, 0)]:
                assert int(preview_ipc("shortcut", str(key), str(code))) == expected, (hex(key), code)

            def menu():
                return json.loads(preview_ipc("menuState"))
            preview_ipc("menuActivate")
            assert menu()["open"] and menu()["mode"] == "randomwall" and menu()["index"] == 1, menu()
            preview_ipc("menuMove", "1")
            preview_ipc("menuActivate")
            assert menu() == {"open": False, "index": 2, "mode": "randomgooner"}, menu()
            for favorite, expected in (("false", "add:/saved/a.png"), ("true", "remove:/saved/a.png")):
                preview_ipc("favoriteState", valid_url, favorite)
                wait_for(preview_state, lambda s: s["path"] == "/saved/a.png" and s["ready"])
                preview_ipc("favorite")
                assert preview_ipc("favoriteAction").strip() == expected
            preview_ipc("nothingSelected")
            preview_ipc("favorite")
            assert preview_ipc("favoriteAction").strip() == "", "Nothing selected, nothing to favorite"
            assert preview_ipc("removeFavorite").strip() == "c", "Removing a favorite must select its neighbour"
            assert preview_ipc("typed", "frieren kaname mado", "kaname_madoka", "2").rstrip("\n") == "frieren kaname_madoka "
            assert preview_ipc("typed", "miku -chi", "chibi", "1").rstrip("\n") == "miku -chibi "
            for source, text, expected in (("anime", "мадока", "Latin"), ("anime", "a b c", "fewer"),
                                           ("anime", "asdf", "spelling"), ("general", "asdf", "other words")):
                assert expected in preview_ipc("hint", source, text), (source, text)
            print("PASS: favorite toggles only a selected image, completions replace words, empty results give a hint")
            print("PASS: shortcuts work on a Russian layout, the source menu works from the keyboard")
        except Exception:
            log.flush()
            log.seek(0)
            print(log.read(), file=sys.stderr)
            raise
        finally:
            process.terminate()
            process.wait(timeout=5)

    # The title's shader exists only during the one-shot entrance. Reopening
    # must create a fresh entrance, while reduced motion skips it entirely.
    shutil.copyfile(PROJECT / "tests/title.qml", runtime / "src/title-test.qml")
    config = str(runtime / "src/title-test.qml")

    def title_ipc(function):
        return subprocess.check_output(["qs", "-p", config, "ipc", "call",
            "wallpick-title-test", function], env=env, text=True, stderr=subprocess.DEVNULL)

    def title_state():
        return json.loads(title_ipc("state"))

    with (root / "title.log").open("w+") as log:
        process = subprocess.Popen(["qs", "-p", config, "--no-duplicate"], env=env,
                                   stdout=log, stderr=subprocess.STDOUT)
        try:
            wait_for(title_state, lambda s: not s["opened"] and not s["animating"])
            title_ipc("open")
            wait_for(title_state, lambda s: s["animating"] and s["entrances"] == 1)
            wait_for(title_state, lambda s: not s["animating"] and s["entrances"] == 1, seconds=3)
            title_ipc("close")
            title_ipc("open")
            wait_for(title_state, lambda s: s["animating"] and s["entrances"] == 2)
            title_ipc("reduced")
            assert not title_state()["animating"]
            title_ipc("close")
            title_ipc("open")
            assert title_state()["entrances"] == 2 and not title_state()["animating"]
            print("PASS: Ink Bleed starts on open, settles static, replays once, and honors reduced motion")
        except Exception:
            log.flush()
            log.seek(0)
            print(log.read(), file=sys.stderr)
            raise
        finally:
            process.terminate()
            process.wait(timeout=5)

    # Closing the popup ends the process, but never a job it has started.
    shell = runtime / "src/shell.qml"
    shell.write_text(shell.read_text().replace("ShellId wallpick", "ShellId wallpick-exit-test"))
    finished = root / "job-finished"
    (runtime / "scripts/actions.py").write_text(
        "import pathlib, sys, time\n"
        "if sys.argv[1] == 'randomanime':\n"
        f"    time.sleep(1); pathlib.Path({str(finished)!r}).touch()\n"
        "print('{}')\n")

    def shell_ipc(function):
        return subprocess.check_output(["qs", "-p", str(shell), "ipc", "call", "wallpick", function],
                                       env=env, text=True, stderr=subprocess.DEVNULL).strip()

    for opens in (True, False):
        finished.unlink(missing_ok=True)
        with (root / "exit.log").open("w+") as log:
            process = subprocess.Popen(["qs", "-p", str(shell), "--no-duplicate"], stdout=log, stderr=log,
                                       env=dict(env, WALLPICK_OPEN="1" if opens else "0"))
            try:
                wait_for(lambda: shell_ipc("status"), lambda s: s == ("open" if opens else "closed"))
                time.sleep(0.5)
                assert process.poll() is None, "A fresh instance must wait for its first request"
                shell_ipc("randomAnime")
                if opens:
                    shell_ipc("close")
                    time.sleep(0.3)
                    assert process.poll() is None and not finished.exists(), "Closing must not cut a job short"
                process.wait(timeout=8)
                assert finished.exists() and process.returncode == 0, process.returncode
            except Exception:
                log.flush()
                log.seek(0)
                print(log.read(), file=sys.stderr)
                raise
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=5)
    print("PASS: the process ends with its popup or job, and never cuts a job short")
