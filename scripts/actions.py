#!/usr/bin/env python3
"""Standalone wallpaper actions using the existing Pictures directory layout.

This module never evaluates a shell command. The GUI starts it as a subprocess so
network, image validation, and wallpaper changes cannot block the QML thread.
"""

import argparse
from concurrent.futures import Future, ThreadPoolExecutor, as_completed
from contextlib import contextmanager
from difflib import SequenceMatcher
import fcntl
from itertools import chain, zip_longest
import json
import os
import re
from pathlib import Path
import secrets
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import quote, urlsplit
import warnings

from PIL import Image, UnidentifiedImageError

import backend
import scenepkg
import webcache
import workshop


MAX_IMAGE_BYTES = 100 * 1024 * 1024
MAX_IMAGE_PIXELS = 80_000_000
IMAGE_EXTENSION = {"PNG": "png", "JPEG": "jpg"}
MANAGED_MARKERS = ("wallpaper.png", "wallpaper.jpg", "wallpaper.jpeg")
SEARCH_LIMIT = 24
DANBOORU_SEARCH_LIMIT = 60
NOISE_TAGS = frozenset({"crossover", "comic", "4koma", "webcomic", "parody", "meme"})
WORKSHOP_RANDOM_ATTEMPTS = 5
DANBOORU = "danbooru.donmai.us"
# Image boards a search can draw from. "files" is the host family that serves
# their images; "prefix" names saved results, so a result that was already
# downloaded is reused and the UI can recognise it in the local catalog.
# "landscape" drops portrait art, which most boards other than Konachan are
# full of and which makes a poor desktop wallpaper.
BOORUS = {
    "konachan.net": {"kind": "moebooru", "label": "Konachan", "prefix": "konachan", "files": "konachan.net"},
    "konachan.com": {"kind": "moebooru", "label": "Konachan", "prefix": "konachan", "files": "konachan.com"},
    "yande.re": {"kind": "moebooru", "label": "yande.re", "prefix": "yandere", "files": "yande.re",
                 "landscape": True},
    # Danbooru's image CDN refuses Qt's network requests, so its previews are
    # fetched by curl into a local cache ("proxy") and shown from there.
    DANBOORU: {"kind": "danbooru", "label": "Danbooru", "prefix": "danbooru", "files": "donmai.us",
               "landscape": True, "proxy": True},
}
# Enough for about 16 result pages, so cards already in the gallery keep theirs.
PREVIEW_CACHE_KEEP = 1200
PREVIEW_PRECACHE_COUNT = 12
MAX_PREVIEW_BYTES = 8 * 1024 * 1024
# The boards each searchable source lists, with that board's rating filter.
SEARCH_BOORUS = {
    "anime": (("konachan.net", "safe"), ("yande.re", "safe"), (DANBOORU, "g")),
    "gooner": (("konachan.com", "questionable"),),
}
# Boards whose tag lists complete what is being typed; yande.re adds little to these.
SUGGEST_BOORUS = {"anime": ("konachan.net", DANBOORU), "gooner": ("konachan.com",)}
SUGGEST_LIMIT = 7
# How long remote answers are reused: tags hardly change, listings do.
TAGS_FRESH = 3 * 24 * 3600
LISTING_FRESH = 15 * 60
MAX_LOOKUPS = 8
SEARCH_SOURCES = ("anime", "general", "gooner", "workshop")
WORKSHOP_HOST = "steamcommunity.com"
WORKSHOP_FILES = "steamusercontent.com"
WORKSHOP_PER_PAGE = 30
# Steam's image CDN scales previews; a GIF preview comes back as one JPEG frame.
WORKSHOP_THUMB = "?imw=512&imh=512&ima=fit&impolicy=Letterbox&imcolor=%23000000&letterbox=false"
WORKSHOP_PREVIEW = "?imw=1280&imh=1280&ima=fit&impolicy=Letterbox&imcolor=%23000000&letterbox=false"
# Random picks among this many pages of the most popular matching wallpapers.
WORKSHOP_RANDOM_PAGES = 10
STEAMCMD_TIMEOUT = 540
STEAM_LOGIN_HINT = "run “wallpick steam-login” in a terminal"
LANDSCAPE_RATIO = 1.3
# Prefixes that make "name:value" a search filter rather than part of a tag
# such as "re:zero" or "nier:automata".
METATAGS = frozenset({
    "age", "approver", "child", "commenter", "date", "deleted", "embedded", "fav", "favcount", "favgroup",
    "filesize", "filetype", "height", "holds", "id", "is", "has", "limit", "md5", "mpixels", "noter", "order",
    "ordfav", "ordpool", "parent", "pending", "pixiv", "pixiv_id", "pool", "rating", "ratio", "score", "search",
    "source", "status", "sub", "tagcount", "unlocked", "user", "vote", "width",
})
# Consecutive words are tried as one tag first ("jujutsu kaisen"), up to this many.
MAX_PHRASE_WORDS = 3
TAG_LOOKUP_LIMIT = 100
# order:score uses one of the two tags an anonymous search may have.
DANBOORU_FREE_TAGS = 1
# Filters that do not count towards that limit. A typed rating is left out on
# purpose: it must not loosen the source's own rating.
DANBOORU_FREE_METATAGS = frozenset({
    "age", "date", "favcount", "filesize", "filetype", "height", "id", "is", "mpixels", "ratio", "score",
    "tagcount", "width",
})


class ActionError(Exception):
    """A recoverable action failure suitable for presentation in the UI."""


class NoticeError(ActionError):
    """A failure only the user can fix (such as signing in to Steam). The UI
    shows its message as is; the command exits with status 3."""


class UnusableWorkshopItemError(NoticeError):
    """A Workshop item has no full-size landscape picture to extract."""


def run_process(argv: list[str], timeout: int, *, capture: bool = True) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(
            argv,
            check=False,
            timeout=timeout,
            stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
    except subprocess.TimeoutExpired as error:
        raise ActionError(f"Timed out while running {Path(argv[0]).name}") from error
    except OSError as error:
        raise ActionError(f"Could not start {Path(argv[0]).name}: {error}") from error


def require_command(name: str) -> str:
    path = shutil.which(name)
    if not path:
        raise ActionError(f"Required command is unavailable: {name}")
    return path


def validate_image(path: Path, *, minimum: tuple[int, int] | None = None) -> tuple[str, tuple[int, int]]:
    try:
        if not path.is_file():
            raise ActionError(f"Image does not exist: {path}")
        size = path.stat().st_size
        if size <= 0 or size > MAX_IMAGE_BYTES:
            raise ActionError("Image is empty or exceeds the 100 MiB limit")
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            with Image.open(path) as image:
                image_format = image.format
                dimensions = image.size
                if dimensions[0] * dimensions[1] > MAX_IMAGE_PIXELS:
                    raise ActionError("Image dimensions exceed the 80 megapixel limit")
                image.verify()
            # verify() checks metadata but a truncated JPEG can still fail to decode.
            with Image.open(path) as image:
                image.load()
    except (UnidentifiedImageError, OSError, ValueError,
            Image.DecompressionBombError, Image.DecompressionBombWarning) as error:
        raise ActionError(f"Invalid image: {path.name}: {error}") from error
    if image_format not in IMAGE_EXTENSION:
        raise ActionError("Only PNG and JPEG wallpapers are supported")
    if minimum and (dimensions[0] < minimum[0] or dimensions[1] < minimum[1]):
        raise ActionError(
            f"Wallpaper is {dimensions[0]}×{dimensions[1]}; minimum is {minimum[0]}×{minimum[1]}"
        )
    return IMAGE_EXTENSION[image_format], dimensions


def min_dimensions() -> tuple[int, int]:
    values = []
    for name, default in (("WALLPICK_MIN_WIDTH", 1920), ("WALLPICK_MIN_HEIGHT", 1080)):
        raw = os.environ.get(name, str(default))
        try:
            value = int(raw)
        except ValueError as error:
            raise ActionError(f"{name} must be a positive integer") from error
        if not 1 <= value <= 32768:
            raise ActionError(f"{name} must be between 1 and 32768")
        values.append(value)
    return values[0], values[1]


def action_lock_path() -> Path:
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if runtime and Path(runtime).is_dir():
        return Path(runtime) / "wallpick-actions.lock"
    cache = Path(os.environ.get("XDG_CACHE_HOME", "~/.cache")).expanduser() / "wallpick"
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    return cache / "actions.lock"


@contextmanager
def action_lock():
    path = action_lock_path()
    fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ActionError("Another wallpaper action is already running") from error
        yield
    finally:
        os.close(fd)


def daemon_ready(awww: str) -> bool:
    result = run_process([awww, "query"], 3)
    return result.returncode == 0


def ensure_daemon(awww: str) -> None:
    if daemon_ready(awww):
        return
    daemon = require_command("awww-daemon")
    try:
        subprocess.Popen(
            [daemon],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError as error:
        raise ActionError(f"Could not start awww-daemon: {error}") from error
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline:
        time.sleep(0.15)
        if daemon_ready(awww):
            return
    raise ActionError("awww-daemon did not become ready")


def copy_current_marker(source: Path, extension: str) -> Path:
    directory = backend.pictures_dir() / ".current-wallpaper"
    directory.mkdir(parents=True, exist_ok=True)
    target = directory / f"wallpaper.{extension}"
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(prefix=".wallpick-", suffix=".tmp", dir=directory, delete=False) as output:
            temporary = Path(output.name)
            with source.open("rb") as image:
                shutil.copyfileobj(image, output, 1024 * 1024)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, target)
        temporary = None
        # Remove only the alternate names maintained by this application.
        for name in MANAGED_MARKERS:
            other = directory / name
            if other != target:
                other.unlink(missing_ok=True)
        return target
    finally:
        if temporary:
            temporary.unlink(missing_ok=True)


def previous_dir() -> Path:
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state")
    return state / "wallpick" / "previous"


def remember_previous(replacement: Path) -> None:
    """Keep a copy of the wallpaper about to be replaced, for undo. Copies are
    named by content and two are kept: awww may still be showing the other."""
    try:
        marker = current_marker()
        contents = backend.digest(marker)
        if contents == backend.digest(replacement):
            return
        directory = previous_dir()
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        target = directory / f"{contents}{marker.suffix}"
        if not target.is_file():
            partial = directory / f".{contents}.part"
            try:
                shutil.copyfile(marker, partial)
                os.replace(partial, target)
            finally:
                partial.unlink(missing_ok=True)
        now = time.time_ns()
        os.utime(target, ns=(now, now))
        for old in backend.images(directory)[2:]:
            old.unlink(missing_ok=True)
    except ActionError:
        return  # Nothing was applied before.
    except OSError as error:
        print(f"wallpick: could not keep the previous wallpaper: {error}", file=sys.stderr)


def undo() -> dict:
    """Apply the wallpaper used before the current one. Doing it twice returns."""
    try:
        current = backend.digest(current_marker())
    except ActionError:
        current = ""
    saved = next((path for path in backend.images(previous_dir()) if path.stem != current), None)
    if not saved:
        raise NoticeError("There is no earlier wallpaper to go back to")
    # The gallery's own file is preferred, as it outlives the saved copy.
    original = next((path for source in backend.FOLDERS for path in backend.copies(saved, source)), saved)
    return apply(original)


def pywal_enabled() -> bool:
    setting = os.environ.get("WALLPICK_PYWAL", "auto")
    if setting in ("0", "1"):
        return setting == "1"
    # Follow an existing pywal setup, as the original wallset did, without
    # introducing pywal on desktops that do not already use it.
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    return (cache / "wal" / "colors.json").is_file()


def optional_pywal(path: Path) -> None:
    if not pywal_enabled():
        return
    command = shutil.which("wal")
    if not command:
        print("wallpick: pywal was requested but 'wal' is unavailable", file=sys.stderr)
        return
    try:
        result = run_process([command, "-ni", str(path)], 30)
        if result.returncode:
            print("wallpick: pywal could not update the palette", file=sys.stderr)
            return
    except ActionError as error:
        print(f"wallpick: {error}", file=sys.stderr)
        return
    reload_waybar()


def reload_waybar() -> None:
    # Waybar reads the pywal CSS only when it starts. Restart it as wallset did,
    # but only when it runs as an active systemd user service.
    command = shutil.which("systemctl")
    if not command:
        return
    try:
        if run_process([command, "--user", "is-active", "--quiet", "waybar.service"], 5).returncode:
            return
        run_process([command, "--user", "--no-block", "restart", "waybar.service"], 5)
    except ActionError as error:
        print(f"wallpick: {error}", file=sys.stderr)


def apply(path: Path, *, minimum: tuple[int, int] | None = None) -> dict:
    path = path.expanduser().resolve(strict=True)
    extension, dimensions = validate_image(path, minimum=minimum)
    awww = require_command("awww")
    ensure_daemon(awww)
    result = run_process(
        [awww, "img", str(path), "--transition-type", "grow", "--transition-step", "30", "--transition-fps", "60"],
        25,
    )
    if result.returncode:
        detail = result.stderr.decode("utf-8", "replace").strip()
        raise ActionError(f"awww could not apply the wallpaper{': ' + detail if detail else ''}")
    remember_previous(path)
    marker = copy_current_marker(path, extension)
    optional_pywal(path)
    return {"path": str(path), "current": str(marker), "width": dimensions[0], "height": dimensions[1]}


def current_marker() -> Path:
    directory = backend.pictures_dir() / ".current-wallpaper"
    candidates = []
    for name in MANAGED_MARKERS:
        path = directory / name
        if path.is_file():
            candidates.append(path)
    if not candidates:
        raise ActionError("No current wallpaper is recorded")
    return max(candidates, key=lambda path: path.stat().st_mtime_ns)


def favorite_current() -> dict:
    source = current_marker()
    extension, _ = validate_image(source)
    saved = backend.saved_favorite(source)
    if saved:
        return {"path": str(saved), "name": saved.name, "existing": True}
    directory = backend.pictures_dir() / backend.FOLDERS["favorites"]
    directory.mkdir(parents=True, exist_ok=True)
    stamp = int(time.time())
    for index in range(1000):
        suffix = f"_{index}" if index else ""
        destination = directory / f"favorite_{stamp}{suffix}.{extension}"
        try:
            with destination.open("xb") as output, source.open("rb") as image:
                shutil.copyfileobj(image, output, 1024 * 1024)
            return {"path": str(destination), "name": destination.name}
        except FileExistsError:
            continue
        except OSError:
            destination.unlink(missing_ok=True)
            raise
    raise ActionError("Could not create a unique favorite filename")


def https_url(url: str, allowed_host: str) -> str:
    if not isinstance(url, str):
        raise ActionError("Wallpaper service returned no image URL")
    try:
        parsed = urlsplit(url)
        host = (parsed.hostname or "").lower()
        port = parsed.port
    except ValueError as error:
        raise ActionError("Wallpaper service returned an invalid image URL") from error
    if parsed.scheme != "https" or parsed.username or parsed.password or port not in (None, 443):
        raise ActionError("Remote image URL must use HTTPS")
    if host != allowed_host and not host.endswith("." + allowed_host):
        raise ActionError("Remote image URL uses an unexpected host")
    return url


def curl_base() -> list[str]:
    return [
        require_command("curl"), "--fail", "--silent", "--show-error", "--location",
        "--proto", "=https", "--proto-redir", "=https", "--max-redirs", "3",
        "--connect-timeout", "8",
    ]


def preview_cache_dir() -> Path:
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "wallpick" / "previews"
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    return cache


def prune_preview_cache(directory: Path) -> None:
    try:
        files = sorted((path for path in directory.iterdir() if path.is_file()),
                       key=lambda path: path.stat().st_mtime_ns, reverse=True)
        for path in files[PREVIEW_CACHE_KEEP:]:
            path.unlink(missing_ok=True)
    except OSError:
        pass


def decodes(path: Path) -> bool:
    try:
        with Image.open(path) as image:
            image.load()
        return True
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        return False


def cache_previews(wanted: dict[Path, str]) -> set[Path]:
    """Download remote previews to local paths in one curl run; returns the
    paths that are present afterwards. A failed preview is simply missing.

    A newer search or selection stops this process mid-download, so files are
    fetched under temporary names and only renamed once they are complete."""
    missing = {path: url for path, url in wanted.items() if not (path.is_file() and path.stat().st_size)}
    if missing:
        argv = curl_base() + ["--parallel", "--parallel-max", "8", "--remove-on-error",
                              "--max-time", "40", "--max-filesize", str(MAX_PREVIEW_BYTES)]
        token = secrets.token_hex(8)
        partial = {path: path.with_name(f".{path.name}.{token}.part") for path in missing}
        for path, url in missing.items():
            argv += ["--output", str(partial[path]), url]
        try:
            finished = True
            try:
                # curl itself removes the files of failed transfers.
                run_process(argv, 45)
            except ActionError as error:
                finished = False
                print(f"wallpick: {error}", file=sys.stderr)
            for path, part in partial.items():
                if part.is_file() and part.stat().st_size and (finished or decodes(part)):
                    os.replace(part, path)
        finally:
            for part in partial.values():
                part.unlink(missing_ok=True)
    present = set()
    for path in wanted:
        try:
            if path.is_file() and path.stat().st_size:
                os.utime(path)
                present.add(path)
        except OSError:
            continue
    return present


def fetch_text(url: str, *, data: str | None = None) -> str:
    argv = curl_base() + ["--max-time", "25", "--max-filesize", "16777216"]
    if data is not None:
        argv += ["--data", data]
    result = run_process(argv + [url], 30)
    if result.returncode:
        raise ActionError("Wallpaper search failed; check the network or query")
    return result.stdout.decode("utf-8", "replace")


def fetch_json(url: str) -> object:
    result = run_process(curl_base() + ["--max-time", "25", "--max-filesize", "5242880", url], 30)
    if result.returncode:
        raise ActionError("Wallpaper search failed; check the network or query")
    try:
        return json.loads(result.stdout)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ActionError("Wallpaper service returned invalid data") from error


class SharedLookup:
    """Remembers a lookup's answers and lets one be started before it is
    needed: a later call waits for the request already on its way."""

    slots = threading.BoundedSemaphore(MAX_LOOKUPS)

    def __init__(self, function):
        self.function = function
        self.answers = {}
        self.lock = threading.Lock()

    def start(self, *args) -> Future:
        with self.lock:
            answer = self.answers.get(args)
            if answer is None:
                answer = self.answers[args] = Future()
                # Daemon threads: an unused early lookup must not delay exit.
                threading.Thread(target=self.run, args=(answer, args), daemon=True).start()
        return answer

    def run(self, answer: Future, args: tuple) -> None:
        try:
            with self.slots:
                answer.set_result(self.function(*args))
        except BaseException as error:
            with self.lock:
                self.answers.pop(args, None)
            answer.set_exception(error)

    def __call__(self, *args):
        return self.start(*args).result()

    def cache_clear(self) -> None:
        with self.lock:
            self.answers.clear()


@SharedLookup
def tag_lookup(site: str, pattern: str) -> tuple[tuple[str, int, bool], ...]:
    """Tags on the board matching the pattern as (name, post count, is an
    artist), most used first."""
    danbooru = BOORUS[site]["kind"] == "danbooru"
    if danbooru:
        # Brackets are percent-encoded so curl does not treat them as a glob.
        url = (f"https://{site}/tags.json?limit={TAG_LOOKUP_LIMIT}&only=name,post_count,category&search%5Border%5D=count"
               f"&search%5Bname_or_alias_matches%5D={quote(pattern, safe='')}")
    else:
        url = f"https://{site}/tag.json?limit={TAG_LOOKUP_LIMIT}&order=count&name={quote(pattern, safe='')}"
    data = webcache.cached(url, TAGS_FRESH, lambda: fetch_json(url))
    if not isinstance(data, list):
        raise ActionError(f"{BOORUS[site]['label']} tag search returned invalid data")
    count, kind = ("post_count", "category") if danbooru else ("count", "type")
    return tuple((entry["name"], entry[count], entry.get(kind) == 1) for entry in data
                 if isinstance(entry, dict) and isinstance(entry.get("name"), str)
                 and isinstance(entry.get(count), int) and entry[count] > 0)


@SharedLookup
def danbooru_alias_lookup(pattern: str) -> tuple[tuple[str, str], ...]:
    """Active Danbooru aliases matching antecedent pattern as (antecedent, consequent)."""
    url = (f"https://{DANBOORU}/tag_aliases.json?limit=25&search%5Bstatus%5D=active"
           f"&search%5Bantecedent_name_matches%5D={quote(pattern, safe='')}")
    data = webcache.cached(url, TAGS_FRESH, lambda: fetch_json(url))
    if not isinstance(data, list):
        return ()
    return tuple((entry["antecedent_name"], entry["consequent_name"]) for entry in data
                 if isinstance(entry, dict) and isinstance(entry.get("antecedent_name"), str)
                 and isinstance(entry.get("consequent_name"), str))


def contains_pattern(site: str, text: str) -> str:
    # Moebooru matches a plain name anywhere in a tag; Danbooru needs wildcards.
    return f"*{text}*" if BOORUS[site]["kind"] == "danbooru" else text


def exact_word_shape(words: list[str]) -> re.Pattern:
    # Each word matches a complete token boundary ("rem_(re:zero)", "yoko_littner")
    # rather than a prefix of a longer word ("remilia_scarlet", "yokozuwari").
    return re.compile(
        r"(?:^|[^a-zA-Z0-9])"
        + r"[^a-zA-Z0-9]+".join(re.escape(word) for word in words)
        + r"(?:$|[^a-zA-Z0-9])"
    )


def word_shape(words: list[str]) -> re.Pattern:
    # Each word must begin one of the tag's consecutive parts, separated by
    # underscores or punctuation ("steins;gate", "fate/stay_night", "k-on!"),
    # so "emilia" is not "remilia_scarlet" and "dark forest" is not
    # "dark_elven_forest_ranger".
    return re.compile(
        r"(?:^|[^a-zA-Z0-9])" + r"[^a-zA-Z0-9]+".join(re.escape(word) + r"[a-zA-Z0-9]*" for word in words)
    )


def tag_tokens(name: str) -> list[str]:
    return [token for token in re.split(r"[^a-z0-9]+", name.lower()) if token]


def token_similar(word: str, token: str) -> bool:
    if token.startswith(word):
        return True
    if len(word) < 3 or abs(len(word) - len(token)) > max(2, len(word) // 2):
        return False
    return SequenceMatcher(None, word, token).ratio() >= 0.78


def fuzzy_match(word: str, name: str) -> bool:
    """True when a typo/punctuation-free word genuinely resembles a tag or its tokens."""
    clean = re.sub(r"[^a-z0-9]", "", word.lower())
    if not clean:
        return False
    tokens = tag_tokens(name)
    for token in tokens:
        if token_similar(clean, token):
            return True
    # Joined consecutive tokens handle omitted punctuation ("rezero" -> "re:zero",
    # "gurrenlagan" -> "gurren_lagann").
    for start in range(len(tokens)):
        joined = ""
        for end in range(start, min(len(tokens), start + 3)):
            joined += tokens[end]
            if end > start and token_similar(clean, joined):
                return True
    return False


def tag_covers_words(name: str, words: list[str]) -> bool:
    """True when a multi-word tag's tokens cover all typed words in order
    (allowing minor typos like "guren lagan" -> "tengen_toppa_gurren_lagann")."""
    tokens = tag_tokens(name)
    if len(tokens) < len(words):
        return False
    for start in range(len(tokens) - len(words) + 1):
        if all(token_similar(word, tokens[start + offset]) for offset, word in enumerate(words)):
            return True
    return False


def qualifier_affinity(name: str, context: list[str]) -> float:
    """Boost or gently penalise a parenthetical qualifier like _(re:zero) or
    _(darling_in_the_franxx) against other resolved tags in the same query."""
    if not context:
        return 1.0
    match = re.search(r"_\(([^()]+)\)$", name)
    if not match:
        return 1.0
    qual_tokens = set(tag_tokens(match.group(1)))
    if not qual_tokens:
        return 1.0
    for other in context:
        other_tokens = tag_tokens(other)
        other_set = set(other_tokens)
        acronym = "".join(token[0] for token in other_tokens)
        if qual_tokens & other_set or (len(acronym) >= 3 and acronym in qual_tokens):
            return 5.0
    return 0.5


def best_tag(matches, exact: str, shape: re.Pattern | None,
             exact_shape: re.Pattern | None = None,
             context: list[str] | None = None) -> tuple[str, int] | None:
    # Artist names are only taken when typed exactly: a search for "kaisen"
    # means Jujutsu Kaisen, not the artist kaisen_chuui.
    usable = [(name, count) for name, count, artist in matches
              if name == exact or (not artist and (shape is None or shape.search(name)))]
    if not usable:
        return None
    def score(match: tuple[str, int]) -> float:
        name, count = match
        if name == exact:
            weight = 50.0 if exact_shape else 5.0
        elif exact_shape and exact_shape.search(name):
            weight = 10.0
        else:
            weight = 1.0
        return count * weight * qualifier_affinity(name, context or [])
    return max(usable, key=score)


def resolve_tag(site: str, word: str, context: list[str] | None = None) -> tuple[str, int] | None:
    """The board's tag for one typed word, or None when nothing fits."""
    matches = tag_lookup(site, contains_pattern(site, word))
    # Short words on Danbooru ("rem", "rei") can fill the 100-tag wildcard page
    # with unrelated substrings ("trembling", "unworn_headwear"); also query
    # exact and prefix-delimited forms when the page is full.
    if BOORUS[site]["kind"] == "danbooru" and len(matches) >= TAG_LOOKUP_LIMIT:
        matches = matches + tag_lookup(site, f"{word}_*") + tag_lookup(site, word)
    found = best_tag(matches, word, word_shape([word]), exact_word_shape([word]), context)
    if not found and BOORUS[site]["kind"] == "moebooru":
        # A letter-by-letter wildcard forgives typos ("rezero"), but every
        # candidate must still resemble the word rather than scattering its
        # letters across an unrelated tag.
        fuzzy = [entry for entry in tag_lookup(site, "*" + "*".join(word) + "*")
                 if entry[0] == word or fuzzy_match(word, entry[0])]
        found = best_tag(fuzzy, word, None, exact_word_shape([word]), context)
    return found


def resolve_alias_phrase(site: str, words: list[str]) -> tuple[str, int] | None:
    """Resolve English anime/game titles via Danbooru aliases (e.g. "attack on
    titan" -> "shingeki_no_kyojin", "demon slayer" -> "kimetsu_no_yaiba") and
    verify that the canonical tag exists on the target board."""
    joined = "_".join(words)
    shape = word_shape(words)
    exact_shape = exact_word_shape(words)
    try:
        aliases = danbooru_alias_lookup(joined)
        if not aliases:
            aliases = danbooru_alias_lookup("*" + "*".join(words) + "*")
    except ActionError:
        return None
    consequents = []
    for antecedent, consequent in aliases:
        if antecedent == joined or exact_shape.search(antecedent) or shape.search(antecedent):
            if consequent not in consequents:
                consequents.append(consequent)
    candidates = []
    for consequent in consequents[:5]:
        try:
            lookup = tag_lookup(site, consequent)
        except ActionError:
            continue
        for name, count, artist in lookup:
            if name == consequent and not artist:
                candidates.append((name, count))
    return max(candidates, key=lambda item: item[1]) if candidates else None


def resolve_phrase(site: str, words: list[str]) -> tuple[str, int] | None:
    """One tag spelled by consecutive words, such as "jujutsu kaisen",
    "gojo satoru", or "steins gate" (steins;gate)."""
    joined = "_".join(words)
    shape = word_shape(words)
    exact_shape = exact_word_shape(words)
    wildcard = tag_lookup(site, "*" + "*".join(words) + "*")
    matches = wildcard
    # Broad wildcards (e.g. "*k*on*") can fill the 100-tag API page with
    # unrelated tags; also check the underscore-joined form in that case.
    if len(wildcard) >= TAG_LOOKUP_LIMIT:
        matches = wildcard + tag_lookup(site, contains_pattern(site, joined))
    found = best_tag(matches, joined, shape, exact_shape)
    if found and (found[0] == joined or tag_tokens(found[0]) == words):
        return found
    alias = resolve_alias_phrase(site, words)
    if alias and (not found or alias[1] > found[1]):
        return alias
    if found:
        return found
    # Recover from typos in one word of a multi-word title ("guren lagan" ->
    # "tengen_toppa_gurren_lagann"): if any word resolves to a multi-word tag
    # whose tokens cover all words in order, use that single tag.
    for word in words:
        if len(word) < 4:
            continue
        candidate = resolve_tag(site, word)
        if candidate and tag_covers_words(candidate[0], words):
            return candidate
    return None


def plain_word(word: str) -> bool:
    """False for wildcards and search filters ("score:>50"), which are sent as typed."""
    if any(symbol in word for symbol in "*<>="):
        return False
    prefix, colon, _ = word.partition(":")
    return not colon or prefix.lower() not in METATAGS


def start_lookups(site: str, items: list[tuple[bool, str]]) -> None:
    """Request together what resolve_counted() is about to ask for one by one.
    Danbooru can take over a second to answer each."""
    leading = []
    for negative, word in items[:MAX_PHRASE_WORDS]:
        if negative or not plain_word(word):
            break
        leading.append(word)
    for end in range(len(leading), 1, -1):
        tag_lookup.start(site, "*" + "*".join(leading[:end]) + "*")
        danbooru_alias_lookup.start("_".join(leading[:end]))
    for _, word in items[:MAX_PHRASE_WORDS]:
        if plain_word(word):
            tag_lookup.start(site, contains_pattern(site, word))
            if BOORUS[site]["kind"] == "danbooru":
                tag_lookup.start(site, f"{word}_*")
                tag_lookup.start(site, word)


def resolve_counted(site: str, words: list[str]) -> list[tuple[str, int | None]]:
    """Typed words as the board's tags with their post counts (None if
    unknown); negative tags keep their "-"."""
    items = []
    for raw in words:
        normalized = raw.replace(" ", "_")
        negative = normalized.startswith("-")
        word = normalized[1:] if negative else normalized
        if not word:
            raise ActionError("A negative tag needs a name")
        if plain_word(word):
            word = word.lower()
        items.append((negative, word))
    if webcache.enabled:
        start_lookups(site, items)
    # Danbooru has no forgiving fallback of its own; Konachan shares most of
    # its tag names and Danbooru resolves the remaining ones as aliases.
    fallback = "konachan.net" if BOORUS[site]["kind"] == "danbooru" else None
    tags = []
    index = 0
    while index < len(items):
        negative, word = items[index]
        # Typing a multi-word tag is far more common than meaning each word
        # separately, so the longest phrase that names a real tag wins.
        end = index
        while (end < len(items) and end - index < MAX_PHRASE_WORDS
               and not items[end][0] and plain_word(items[end][1])):
            end += 1
        while end - index >= 2:
            parts = [word for _, word in items[index:end]]
            found = resolve_phrase(site, parts) or (fallback and resolve_phrase(fallback, parts))
            if found:
                tags.append(found)
                break
            end -= 1
        if end - index >= 2:
            index = end
            continue
        context = [name for name, _ in tags if not name.startswith("-")]
        found = None
        if plain_word(word):
            found = resolve_tag(site, word, context)
            parts = tag_tokens(word) if "_" in word else []
            if not found and len(parts) > 1:
                # Boards spell some names differently ("souryuu_asuka_langley").
                found = resolve_phrase(site, parts)
            found = found or (fallback and resolve_tag(fallback, word, context))
        name, count = found or (word, None)
        tags.append((("-" if negative else "") + name, count))
        index += 1
    unique = {}
    for name, count in tags:
        unique.setdefault(name, count)
    return list(unique.items())


def resolve_tags(site: str, words: list[str]) -> list[str]:
    """Map typed words to the board's tag names; negative tags keep their "-"."""
    return [name for name, _ in resolve_counted(site, words)]


def konachan_query(site: str, rating: str, words: list[str], minimum: tuple[int, int],
                   *, order: str = "random", limit: int = 1, page: int = 1) -> str:
    """A Moebooru post search (Konachan, yande.re)."""
    tags = f"order:{order}+rating:" + rating
    if rating == "questionable":
        tags += "+-loli+-child"
    resolved = resolve_tags(site, words)
    for tag in resolved:
        tags += "+" + quote(tag, safe="")
    if order == "score" and words and not any(tag.lstrip("-") == "crossover" for tag in resolved):
        tags += "+-crossover"
    tags += f"+width%3A%3E%3D{minimum[0]}+height%3A%3E%3D{minimum[1]}"
    return f"https://{site}/post.json?tags={tags}&limit={limit}" + (f"&page={page}" if page > 1 else "")


DANBOORU_FIELDS = (
    "id,md5,image_width,image_height,file_ext,file_url,large_file_url,"
    "preview_file_url,tag_string,tag_string_copyright,media_asset"
)


def free_metatag(tag: str) -> bool:
    prefix, colon, value = tag.lstrip("-").partition(":")
    return bool(colon and value) and prefix.lower() in DANBOORU_FREE_METATAGS


def danbooru_query(rating: str, words: list[str], minimum: tuple[int, int],
                   *, limit: int, page: int = 1, shuffled: bool = False) -> tuple[str, list[str]]:
    """The post search URL and the tags left for the caller to filter by.

    Anonymous Danbooru searches allow two tags besides rating and size
    metatags, and order:score takes one of them. The rarest tag is sent so the
    best-rated page is as relevant as possible; each post's tag list is
    checked for the rest.
    """
    everything = resolve_counted(DANBOORU, words)
    filters = [name for name, _ in everything if free_metatag(name)]
    resolved = [tag for tag in everything if not free_metatag(tag[0])]
    positive = sorted((tag for tag in resolved if not tag[0].startswith("-")),
                      key=lambda tag: float("inf") if tag[1] is None else tag[1])
    negative = [tag for tag in resolved if tag[0].startswith("-")]
    sent = [name for name, _ in (positive + negative)[:DANBOORU_FREE_TAGS]]
    rest = [name for name, _ in resolved if name not in sent]
    # Sorting the whole board by score times out without a tag to narrow it;
    # "rank" lists recent popular posts instead.
    order = "order:score" if positive else "order:rank"
    if shuffled:
        # Shuffling the whole board times out too; "random" samples it.
        order = "order:random" if positive else f"random:{limit}"
    tags = [order, f"rating:{rating}", f"width:>={minimum[0]}", f"height:>={minimum[1]}",
            f"ratio:>={LANDSCAPE_RATIO}"] + filters + sent
    url = (f"https://{DANBOORU}/posts.json?tags={'+'.join(quote(tag, safe='') for tag in tags)}"
           f"&limit={limit}&only={DANBOORU_FIELDS}" + (f"&page={page}" if page > 1 else ""))
    return url, rest


def wallhaven_query(words: list[str], minimum: tuple[int, int],
                    *, sorting: str = "random", page: int = 1) -> str:
    query = quote(" ".join(words), safe="")
    return (
        f"https://wallhaven.cc/api/v1/search?q={query}&categories=100&purity=100"
        f"&sorting={sorting}&atleast={minimum[0]}x{minimum[1]}&ratios=16x9,16x10"
        + (f"&page={page}" if page > 1 else "")
    )


def random_booru(source: str, words: list[str], minimum: tuple[int, int]) -> dict:
    """A random matching post. The boards are tried in random order, so one that
    is down or has no match only passes the turn to the next."""
    boards = list(SEARCH_BOORUS[source])
    errors = []
    while boards:
        site, rating = boards.pop(secrets.randbelow(len(boards)))
        try:
            results, _ = booru_page(site, rating, source, words, minimum, 1, shuffled=True)
        except ActionError as error:
            errors.append(error)
            print(f"wallpick: {error}", file=sys.stderr)
            continue
        if results:
            return secrets.choice(results)
    if len(errors) == len(SEARCH_BOORUS[source]):
        raise errors[0]
    raise ActionError("No wallpaper matched the tags")


def image_url(command: str, words: list[str], minimum: tuple[int, int]) -> tuple[str, str, str | None]:
    """A random image's URL, its source and the name to save it under, if it has one."""
    if command == "randomwall":
        data = fetch_json(wallhaven_query(words, minimum))
        try:
            url = data["data"][0]["path"]
        except (TypeError, KeyError, IndexError) as error:
            raise ActionError("No Wallhaven wallpaper matched the query") from error
        return https_url(url, "wallhaven.cc"), "general", None
    source = "anime" if command == "randomanime" else "gooner"
    result = random_booru(source, words, minimum)
    return result["full"], source, result["stem"]


def download_image(url: str, source: str, minimum: tuple[int, int], stem: str | None = None) -> Path:
    directory = backend.pictures_dir() / backend.FOLDERS[source]
    directory.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(prefix=".wallpick-", suffix=".part", dir=directory, delete=False) as output:
            temporary = Path(output.name)
        result = run_process(
            curl_base() + ["--max-time", "90", "--max-filesize", str(MAX_IMAGE_BYTES),
                           "--output", str(temporary), url],
            95,
        )
        if result.returncode:
            raise ActionError("Wallpaper download failed")
        extension, _ = validate_image(temporary, minimum=minimum)
        if not stem:
            stem = f"wallpaper_{time.strftime('%Y%m%d_%H%M%S')}_{secrets.token_hex(8)}"
        destination = directory / f"{stem}.{extension}"
        os.replace(temporary, destination)
        temporary = None
        return destination
    finally:
        if temporary:
            temporary.unlink(missing_ok=True)


def random_wallpaper(command: str, words: list[str]) -> dict:
    if command == "randomworkshop":
        return random_workshop(words)
    minimum = min_dimensions()
    url, source, stem = image_url(command, words, minimum)
    path = download_image(url, source, minimum, stem)
    applied = apply(path)
    return {**applied, "source": source}


def search_source(raw: str) -> str:
    if raw not in SEARCH_SOURCES:
        raise ActionError(f"Unknown search source: {raw}")
    return raw


def result_id(raw: object) -> str:
    value = str(raw)
    # The identifier becomes part of a filename, so only plain IDs are allowed.
    if not value.isascii() or not value.isalnum() or len(value) > 32:
        raise ActionError("Wallpaper service returned an invalid wallpaper ID")
    return value


def booru_result(site: str, source: str, raw_id: object, *, thumb: object, preview: object,
                 full: object, width: object, height: object, extension: object = None,
                 md5: object = None) -> dict:
    board = BOORUS[site]
    identifier = result_id(raw_id)
    if extension is not None and str(extension).lower() not in ("jpg", "jpeg", "png"):
        raise ActionError("Only PNG and JPEG wallpapers are supported")
    if not isinstance(width, int) or not isinstance(height, int) or height <= 0:
        raise ActionError(f"{board['label']} post has no dimensions")
    if board.get("landscape") and width < height * LANDSCAPE_RATIO:
        raise ActionError(f"{board['label']} post is not a landscape image")
    files = board["files"]
    stem = f"{board['prefix']}_{identifier}"
    result = {
        "id": identifier,
        "key": f"{source}:{stem}",
        "stem": stem,
        "source": source,
        "name": f"{board['label']} #{identifier}",
        "url": https_url(thumb, files),
        "preview": https_url(preview or full, files),
        "full": https_url(full, files),
        "width": width,
        "height": height,
    }
    if isinstance(md5, str) and md5:
        result["_md5"] = md5.lower()
    return result


def konachan_result(post: object, source: str, site: str) -> dict:
    """A Moebooru post (Konachan, yande.re)."""
    if not isinstance(post, dict):
        raise ActionError(f"{BOORUS[site]['label']} returned an invalid post")
    # The 300 px preview suits gallery cards; the 1500 px sample the hero.
    return booru_result(site, source, post.get("id"), thumb=post.get("preview_url"),
                        preview=post.get("sample_url"), full=post.get("file_url"),
                        width=post.get("width"), height=post.get("height"), extension=post.get("file_ext"),
                        md5=post.get("md5"))


def danbooru_result(post: object, source: str) -> dict:
    if not isinstance(post, dict):
        raise ActionError("Danbooru returned an invalid post")
    # The 360 px JPEG variant is the closest match to the other boards' card
    # previews; 720 px is WebP, which Qt may not decode.
    thumb = post.get("preview_file_url")
    asset = post.get("media_asset")
    variants = asset.get("variants") if isinstance(asset, dict) else None
    for variant in variants if isinstance(variants, list) else []:
        if (isinstance(variant, dict) and variant.get("type") == "360x360"
                and variant.get("file_ext") in ("jpg", "png")):
            thumb = variant.get("url")
    return booru_result(DANBOORU, source, post.get("id"), thumb=thumb, preview=post.get("large_file_url"),
                        full=post.get("file_url"), width=post.get("image_width"),
                        height=post.get("image_height"), extension=post.get("file_ext"),
                        md5=post.get("md5"))


def has_tags(post: object, tags: list[str]) -> bool:
    present = set(post.get("tag_string", "").split()) if isinstance(post, dict) else set()
    return all((tag[1:] not in present) if tag.startswith("-") else (tag in present) for tag in tags)


def copyright_roots(raw: str) -> set[str]:
    """Distinct franchise roots in a Danbooru tag_string_copyright value."""
    copies = sorted((entry for entry in raw.split() if entry), key=len)
    roots = []
    for copy in copies:
        base = copy.split("_(")[0].split(":")[0]
        if not any(copy.startswith(root) or base == root for root in roots):
            roots.append(base)
    return set(roots)


def is_clean_post(post: object, blocked_tags: frozenset[str], *, single_franchise: bool) -> bool:
    if not isinstance(post, dict):
        return True
    raw_tags = post.get("tag_string") or post.get("tags") or ""
    if isinstance(raw_tags, str) and blocked_tags and (set(raw_tags.split()) & blocked_tags):
        return False
    if single_franchise:
        raw_copies = post.get("tag_string_copyright")
        if isinstance(raw_copies, str) and len(copyright_roots(raw_copies)) > 1:
            return False
    return True


def convert_posts(posts: list, convert) -> list[dict]:
    results = []
    for post in posts:
        try:
            results.append(convert(post))
        except ActionError:
            # One unusable post must not hide the rest of the page.
            continue
    return results


def booru_page(site: str, rating: str, source: str, words: list[str],
               minimum: tuple[int, int], page: int, *, shuffled: bool = False) -> tuple[list[dict], bool]:
    label = BOORUS[site]["label"]
    danbooru = BOORUS[site]["kind"] == "danbooru"
    limit = DANBOORU_SEARCH_LIMIT if danbooru else SEARCH_LIMIT
    try:
        if danbooru:
            url, rest = danbooru_query(rating, words, minimum, limit=limit, page=page, shuffled=shuffled)
            convert = lambda post: danbooru_result(post, source)  # noqa: E731
        else:
            url, rest = konachan_query(site, rating, words, minimum, order="random" if shuffled else "score",
                                       limit=limit, page=page), []
            convert = lambda post: konachan_result(post, source, site)  # noqa: E731
        # A shuffled listing must be new every time.
        posts = fetch_json(url) if shuffled else webcache.cached(url, LISTING_FRESH, lambda: fetch_json(url))
    except ActionError as error:
        raise ActionError(f"{label}: {error}") from error
    if not isinstance(posts, list):
        raise ActionError(f"{label} search returned invalid data")
    more = len(posts) >= limit
    matched = [post for post in posts if has_tags(post, rest)]
    requested = {word.lstrip("-").lower() for word in words}
    blocked = NOISE_TAGS - requested
    has_positive = any(not word.startswith("-") for word in words)
    single_franchise = danbooru and has_positive and "crossover" not in requested
    clean = [post for post in matched if is_clean_post(post, blocked, single_franchise=single_franchise)]
    # Only fall back to crossovers/comics when every post on the page was filtered out.
    chosen = clean if clean else matched
    # Every match is returned: the next page starts after all of these posts.
    return convert_posts(chosen, convert), more


def wallhaven_result(post: object) -> dict:
    if not isinstance(post, dict) or not isinstance(post.get("thumbs"), dict):
        raise ActionError("Wallhaven returned an invalid wallpaper")
    if post.get("file_type") not in ("image/png", "image/jpeg"):
        raise ActionError("Only PNG and JPEG wallpapers are supported")
    identifier = result_id(post.get("id"))
    full = https_url(post.get("path"), "wallhaven.cc")
    width, height = post.get("dimension_x"), post.get("dimension_y")
    if not isinstance(width, int) or not isinstance(height, int):
        raise ActionError("Wallhaven wallpaper has no dimensions")
    return {
        "id": identifier,
        "key": f"general:{identifier}",
        "stem": f"wallhaven_{identifier}",
        "source": "general",
        "name": f"Wallhaven {identifier}",
        "url": https_url(post["thumbs"].get("large") or post["thumbs"].get("small"), "wallhaven.cc"),
        # Wallhaven has no mid-size rendition; the hero shows the original.
        "preview": full,
        "full": full,
        "width": width,
        "height": height,
    }


def workshop_browse_url(words: list[str], page: int) -> str:
    """A Workshop listing of safe ("Everyone") Wallpaper Engine wallpapers.

    Steam's type filter takes one type, so scenes and videos are both listed
    and web or application wallpapers are dropped from the results."""
    query = " ".join(words)
    # Brackets are percent-encoded so curl does not treat them as a glob.
    params = [f"appid={workshop.APP_ID}", "section=readytouseitems",
              "requiredtags%5B%5D=Everyone",
              f"numperpage={WORKSHOP_PER_PAGE}", f"p={page}", "l=english"]
    # Text search ranks by relevance; with no words, the top-rated of all time.
    params += [f"searchtext={quote(query, safe='')}", "browsesort=textsearch"] if query \
        else ["browsesort=toprated", "days=-1"]
    return f"https://{WORKSHOP_HOST}/workshop/browse/?" + "&".join(params)


def workshop_details(identifiers: list[str]) -> list[dict]:
    """Item details from Steam's public API, for when a browse page no longer
    embeds them."""
    if not identifiers:
        return []
    fields = [f"itemcount={len(identifiers)}"]
    fields += [f"publishedfileids%5B{index}%5D={identifier}" for index, identifier in enumerate(identifiers)]
    try:
        data = json.loads(fetch_text("https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/",
                                     data="&".join(fields)))
        details = data["response"]["publishedfiledetails"]
    except (ValueError, TypeError, KeyError) as error:
        raise ActionError("Steam Workshop returned invalid data") from error
    items = []
    for item in details if isinstance(details, list) else []:
        if isinstance(item, dict) and item.get("result") == 1 and not item.get("banned"):
            items.append({**item, "consumer_appid": item.get("consumer_app_id")})
    return items


def workshop_result(item: object, minimum: tuple[int, int]) -> dict:
    if not isinstance(item, dict):
        raise ActionError("Steam Workshop returned an invalid item")
    identifier = str(item.get("publishedfileid", ""))
    if not workshop.valid_id(identifier):
        raise ActionError("Steam Workshop returned an invalid item ID")
    if str(item.get("consumer_appid", workshop.APP_ID)) != workshop.APP_ID:
        raise ActionError("Steam Workshop item is not a Wallpaper Engine wallpaper")
    tags = workshop.tag_names(item)
    # The listing already asks for both; this guards against a changed page.
    if not tags & {"Video", "Scene"} or "Everyone" not in tags:
        raise ActionError("Steam Workshop item is not a safe video or scene wallpaper")
    size = workshop.resolution(tags)
    # The tag is the creator's claim; untagged videos are checked when applied.
    if size and (size[0] < minimum[0] or size[1] < minimum[1] or size[0] < size[1]):
        raise ActionError("Steam Workshop video is below the minimum size")
    preview = https_url(item.get("preview_url"), WORKSHOP_FILES).split("?")[0]
    title = item.get("title")
    stem = f"workshop_{identifier}"
    return {
        "id": identifier,
        "key": f"workshop:{stem}",
        "stem": stem,
        "source": "workshop",
        "name": title.strip()[:120] if isinstance(title, str) and title.strip() else f"Workshop #{identifier}",
        "url": preview + WORKSHOP_THUMB,
        "preview": preview + WORKSHOP_PREVIEW,
        # The item page identifies the wallpaper; steamcmd does the download.
        "full": f"https://{WORKSHOP_HOST}/sharedfiles/filedetails/?id={identifier}",
        "width": size[0] if size else 0,
        "height": size[1] if size else 0,
    }


def workshop_page(words: list[str], page: int) -> tuple[list[dict], int]:
    """One page of matching Workshop videos and the number of pages."""
    url = workshop_browse_url(words, page)
    html = webcache.cached(url, LISTING_FRESH, lambda: fetch_text(url))
    parsed = workshop.browse_results(html)
    if parsed is None:
        items, pages = workshop_details(workshop.browse_ids(html)), page
        pages += len(items) >= WORKSHOP_PER_PAGE
    else:
        items, pages = parsed
    minimum = min_dimensions()
    return convert_posts(items, lambda item: workshop_result(item, minimum)), pages


def steam_user_file() -> Path:
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    return config / "wallpick" / "steam-user"


def valid_steam_user(name: str) -> bool:
    # Steam account names are letters, digits and underscores; anything else
    # could be read by steamcmd as one of its own commands.
    return bool(re.fullmatch(r"[A-Za-z0-9_]{1,64}", name))


def steam_user() -> str:
    name = os.environ.get("WALLPICK_STEAM_USER", "").strip()
    if not name:
        try:
            name = steam_user_file().read_text(encoding="utf-8").strip()
        except OSError:
            name = ""
    if not name:
        raise NoticeError(f"Workshop downloads need Steam: {STEAM_LOGIN_HINT}")
    if not valid_steam_user(name):
        raise NoticeError(f"The saved Steam account name is invalid: {STEAM_LOGIN_HINT}")
    return name


def steamcmd_argv(*commands: str) -> tuple[list[str], dict, Path]:
    command = shutil.which("steamcmd")
    if not command:
        raise NoticeError("Workshop downloads need steamcmd, which this system does not provide")
    home = workshop.steamcmd_home()
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    # A private HOME keeps steamcmd away from the Steam client's own files.
    return [command, *commands], {**os.environ, "HOME": str(home)}, home


ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def steamcmd_download(identifier: str) -> Path:
    """Download one Workshop item with steamcmd's saved login."""
    user = steam_user()
    argv, env, home = steamcmd_argv("+login", user, "+workshop_download_item", workshop.APP_ID, identifier, "+quit")
    try:
        # stdin is closed, so steamcmd cannot wait for a password prompt.
        result = subprocess.run(argv, cwd=home, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=STEAMCMD_TIMEOUT, check=False)
    except subprocess.TimeoutExpired as error:
        raise ActionError("Steam took too long to download this wallpaper") from error
    except OSError as error:
        raise ActionError(f"Could not start steamcmd: {error}") from error
    output = ANSI.sub("", result.stdout.decode("utf-8", "replace"))
    reported = re.search(rf'Success\. Downloaded item {identifier} to "([^"]+)"', output)
    if reported:
        # steamcmd names the folder it used; it must be inside its private root.
        folder = Path(reported.group(1)).resolve()
        if folder.is_relative_to(workshop.steamcmd_root().resolve()) and (folder / "project.json").is_file():
            return folder
        found = workshop.find_item(identifier)
        if found and found.resolve().is_relative_to(workshop.steamcmd_root().resolve()):
            return found
    print(f"wallpick: steamcmd: {output.strip()[-600:]}", file=sys.stderr)
    if "Cached credentials not found" in output or re.search(r"Logging in user .*(ERROR|FAILED)", output):
        raise NoticeError(f"Steam sign-in has expired: {STEAM_LOGIN_HINT}")
    if "Rate Limit" in output:
        raise NoticeError("Steam is limiting sign-ins for now; try again later")
    if re.search(rf"Download item {identifier} failed \((Failure|Access Denied|No subscription)\)", output):
        raise NoticeError("Steam refused the download: the account must own Wallpaper Engine")
    raise ActionError("Steam could not download this wallpaper")


def video_duration(video: Path) -> float:
    command = shutil.which("ffprobe")
    if not command:
        return 0.0
    result = run_process([command, "-v", "error", "-show_entries", "format=duration",
                          "-of", "default=noprint_wrappers=1:nokey=1", str(video)], 30)
    try:
        return max(0.0, float(result.stdout.decode().strip()))
    except ValueError:
        return 0.0


def extract_frame(video: Path, stem: str) -> Path:
    """Save one sharp frame of a video as the Workshop item's still image."""
    ffmpeg = require_command("ffmpeg")
    directory = backend.pictures_dir() / backend.FOLDERS["workshop"]
    directory.mkdir(parents=True, exist_ok=True)
    # A little way in skips the fade-in many loops start with.
    duration = video_duration(video)
    offsets = [round(min(duration * 0.15, 20.0), 2)] if duration > 1 else []
    temporary = frame = None
    try:
        with tempfile.NamedTemporaryFile(prefix=".wallpick-", suffix=".png", dir=directory, delete=False) as output:
            frame = Path(output.name)
        for offset in offsets + [0]:
            argv = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-y"]
            argv += ["-ss", str(offset)] if offset else []
            argv += ["-i", str(video), "-map", "0:v:0", "-frames:v", "1", "-an", "-sn", "-dn",
                     "-c:v", "png", "-f", "image2", str(frame)]
            result = run_process(argv, 120)
            if result.returncode == 0 and frame.stat().st_size:
                break
        else:
            raise ActionError("Could not read a frame from this video wallpaper")
        _, dimensions = validate_image(frame)
        minimum = min_dimensions()
        if dimensions[0] < minimum[0] or dimensions[1] < minimum[1] or dimensions[0] < dimensions[1]:
            raise UnusableWorkshopItemError(
                f"This video is only {dimensions[0]}×{dimensions[1]}; try another one"
            )
        # A high-quality JPEG is a fraction of a 4K PNG's size.
        with tempfile.NamedTemporaryFile(prefix=".wallpick-", suffix=".part", dir=directory, delete=False) as output:
            temporary = Path(output.name)
        with Image.open(frame) as image:
            image.convert("RGB").save(temporary, format="JPEG", quality=95, subsampling=0)
        validate_image(temporary)
        destination = directory / f"{stem}.jpg"
        os.replace(temporary, destination)
        temporary = None
        return destination
    except OSError as error:
        raise ActionError(f"Could not save the video frame: {error}") from error
    finally:
        for path in (frame, temporary):
            if path:
                path.unlink(missing_ok=True)


def scene_picture(folder: Path, stem: str) -> Path:
    """Save a scene wallpaper's background picture as its still image."""
    try:
        picture = scenepkg.main_picture(folder)
    except (scenepkg.SceneError, OSError, ValueError) as error:
        print(f"wallpick: scene {folder.name}: {error}", file=sys.stderr)
        raise UnusableWorkshopItemError("This scene has no full-size picture to use; try another one") from error
    minimum = min_dimensions()
    if picture.width < minimum[0] or picture.height < minimum[1]:
        raise UnusableWorkshopItemError(f"This scene's picture is only {picture.width}×{picture.height}; try another one")
    directory = backend.pictures_dir() / backend.FOLDERS["workshop"]
    directory.mkdir(parents=True, exist_ok=True)
    # Pictures with transparency keep it as PNG; the rest become JPEG.
    has_alpha = picture.mode in ("RGBA", "LA", "PA") and picture.getchannel("A").getextrema()[0] < 255
    extension = "png" if has_alpha else "jpg"
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(prefix=".wallpick-", suffix=".part", dir=directory, delete=False) as output:
            temporary = Path(output.name)
        if has_alpha:
            picture.save(temporary, format="PNG")
        else:
            picture.convert("RGB").save(temporary, format="JPEG", quality=95, subsampling=0)
        validate_image(temporary)
        destination = directory / f"{stem}.{extension}"
        os.replace(temporary, destination)
        temporary = None
        return destination
    finally:
        if temporary:
            temporary.unlink(missing_ok=True)


def workshop_still(identifier: str) -> Path:
    """The still image for a Workshop video, downloading it if needed."""
    if not workshop.valid_id(identifier):
        raise ActionError("Invalid Steam Workshop item ID")
    stem = f"workshop_{identifier}"
    directory = backend.pictures_dir() / backend.FOLDERS["workshop"]
    for extension in ("jpg", "png"):
        existing = directory / f"{stem}.{extension}"
        if existing.is_file():
            try:
                validate_image(existing)
                return existing
            except ActionError:
                existing.unlink(missing_ok=True)
    folder = workshop.find_item(identifier) or steamcmd_download(identifier)
    try:
        info = workshop.read_project(folder)
        if not info:
            raise UnusableWorkshopItemError("This Workshop item is not a video or scene wallpaper")
        if info["kind"] == "scene":
            return scene_picture(folder, stem)
        return extract_frame(info["video"], stem)
    finally:
        # Only the still is kept; videos run to hundreds of megabytes. Items
        # the Steam client downloaded belong to Steam and are left alone.
        if folder.resolve().is_relative_to(workshop.steamcmd_root().resolve()):
            shutil.rmtree(folder, ignore_errors=True)


def shuffle(items: list) -> list:
    return sorted(items, key=lambda _: secrets.randbits(64))


def shuffled_workshop(words: list[str]) -> tuple[list[dict], bool]:
    """A random page of matching Workshop items, shuffled, and whether there are others."""
    first_results, pages = workshop_page(words, 1)
    results = first_results
    page = secrets.randbelow(max(1, min(pages, WORKSHOP_RANDOM_PAGES))) + 1
    if page > 1:
        page_results, _ = workshop_page(words, page)
        if page_results:
            results = page_results
    return shuffle(results), pages > 1


def random_workshop(words: list[str]) -> dict:
    candidates, _ = shuffled_workshop(words)
    if not candidates:
        raise ActionError("No Steam Workshop wallpaper matched the query")
    last_error = None
    for choice in candidates[:WORKSHOP_RANDOM_ATTEMPTS]:
        try:
            return {**apply(workshop_still(choice["id"])), "source": "workshop"}
        except UnusableWorkshopItemError as error:
            last_error = error
            continue
    raise last_error or ActionError("No usable Steam Workshop wallpaper was found")


def steam_login(arguments: list[str]) -> int:
    """Sign steamcmd in once, interactively; later downloads reuse its saved login."""
    if len(arguments) > 1:
        raise ActionError("steam-login takes one optional Steam account name")
    name = arguments[0] if arguments else input("Steam account name: ").strip()
    if not valid_steam_user(name):
        raise ActionError("Steam account names use only letters, digits and underscores")
    argv, env, home = steamcmd_argv("+login", name, "+quit")
    print("steamcmd will ask for your password and Steam Guard code. Wallpick never sees them;\n"
          f"steamcmd keeps its own sign-in token in {home}.\n"
          "The first run also updates steamcmd, which takes a minute or two.\n", flush=True)
    try:
        subprocess.run(argv, cwd=home, env=env, check=False)
        # Confirm that the saved login works without a password.
        check = subprocess.run(argv, cwd=home, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, timeout=180, check=False)
    except subprocess.TimeoutExpired as error:
        raise ActionError("steamcmd did not finish signing in") from error
    except OSError as error:
        raise ActionError(f"Could not start steamcmd: {error}") from error
    output = ANSI.sub("", check.stdout.decode("utf-8", "replace"))
    if "Cached credentials not found" in output or not re.search(r"Logging in user .*\.\.\.OK", output):
        raise ActionError("Steam sign-in did not complete; run wallpick steam-login again")
    path = steam_user_file()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(name + "\n", encoding="utf-8")
    print(f"Signed in as {name}. Wallpick can now download Workshop wallpapers.")
    return 0


def merge(boards: list[list[dict]], owners: dict[str, str], shuffled: bool) -> list[dict]:
    """The boards' results as one list, best-rated or random, without images
    that appear on more than one board. "owners" names the result each image
    is shown as, so one that is already on screen keeps its place."""
    if shuffled:
        # Each board's own order stays: its first previews are cached first.
        turns = shuffle([index for index, results in enumerate(boards) for _ in results])
        queues = [iter(results) for results in boards]
        order = [next(queues[index]) for index in turns]
    else:
        # Alternate between boards so each one's best-rated posts lead.
        order = [result for result in chain.from_iterable(zip_longest(*boards)) if result]
    return [result for result in order
            if not result.get("_md5") or owners.setdefault(result["_md5"], result["key"]) == result["key"]]


def public(results: list[dict]) -> list[dict]:
    return [{key: value for key, value in result.items() if key != "_md5"} for result in results]


def search(source: str, words: list[str], page: int = 1, *, shuffled: bool = False, partial=None) -> dict:
    """List matching wallpapers without downloading or applying any of them.

    A shuffled list is a new random draw every time, so its pages are only
    counted: the caller drops the few results it has already shown.

    "partial" is called with the results so far while slower boards are still
    answering."""
    source = search_source(source)
    if not 1 <= page <= 1000:
        raise ActionError("Search page is out of range")
    if source == "workshop":
        if shuffled:
            results, more = shuffled_workshop(words)
            return {"source": source, "page": page, "more": more, "results": results}
        results, pages = workshop_page(words, page)
        return {"source": source, "page": page, "more": page < pages, "results": results}
    minimum = min_dimensions()
    if source == "general":
        # Relevance needs a query; an empty search shows the most popular.
        sorting = "random" if shuffled else "relevance" if words else "toplist"
        url = wallhaven_query(words, minimum, sorting=sorting, page=1 if shuffled else page)
        data = fetch_json(url) if shuffled else webcache.cached(url, LISTING_FRESH, lambda: fetch_json(url))
        posts = data.get("data") if isinstance(data, dict) else None
        if not isinstance(posts, list):
            raise ActionError("Wallhaven search returned invalid data")
        meta = data.get("meta") if isinstance(data.get("meta"), dict) else {}
        last = meta.get("last_page")
        more = isinstance(last, int) and (1 if shuffled else page) < last
        return {"source": source, "page": page, "more": more, "results": convert_posts(posts, wallhaven_result)}
    boards = SEARCH_BOORUS[source]

    def board(site: str, rating: str) -> tuple[list[dict], bool]:
        results, more = booru_page(site, rating, source, words, minimum, 1 if shuffled else page, shuffled=shuffled)
        if shuffled:
            results = shuffle(results)
        proxy_thumbnails(results)
        return results, more

    # The boards are queried side by side; one that is down or rejects the
    # query only loses its own share of the results.
    pages, errors, owners = {}, [], {}
    with ThreadPoolExecutor(max_workers=len(boards)) as pool:
        futures = {pool.submit(board, site, rating): index for index, (site, rating) in enumerate(boards)}
        for future in as_completed(futures):
            try:
                pages[futures[future]] = future.result()
            except ActionError as error:
                errors.append(error)
                print(f"wallpick: {error}", file=sys.stderr)
                continue
            if partial and len(pages) + len(errors) < len(boards) and pages[futures[future]][0]:
                ready = merge([pages[index][0] for index in sorted(pages)], owners, shuffled)
                partial({"source": source, "page": page, "partial": True, "results": public(ready)})
    if not pages:
        raise errors[0]
    mixed = merge([pages[index][0] for index in sorted(pages)], owners, shuffled)
    return {"source": source, "page": page, "more": any(more for _, more in pages.values()), "results": public(mixed)}


def suggest(source: str, words: list[str]) -> list[dict]:
    """Tags completing the last typed word, most used first. "replace" is how
    many typed words the tag stands for: "kaname mado" is one tag."""
    boards = SUGGEST_BOORUS.get(search_source(source), ())
    negative = bool(words) and words[-1].startswith("-")
    word = words[-1].lstrip("-").lower() if words else ""
    if not boards or len(word) < 2 or not plain_word(word):
        return []
    phrases = [[word]]
    before = words[-2].lower() if len(words) > 1 else ""
    if before and not negative and not before.startswith("-") and plain_word(before):
        phrases.append([before, word])

    def lookup(job: tuple[str, list[str]]) -> tuple:
        site, phrase = job
        try:
            return tag_lookup(site, "*" + "*".join(phrase) + "*" if len(phrase) > 1 else contains_pattern(site, word))
        except ActionError as error:
            print(f"wallpick: {error}", file=sys.stderr)
            return ()

    jobs = [(site, phrase) for phrase in phrases for site in boards]
    with ThreadPoolExecutor(max_workers=len(jobs)) as pool:
        answers = list(pool.map(lookup, jobs))
    found = {}
    for (_, phrase), matches in zip(jobs, answers):
        shape = word_shape(phrase)
        usable = [(name, count) for name, count, artist in matches if not artist and shape.search(name)]
        most = max((count for _, count in usable), default=1)
        for name, count in usable:
            entry = found.setdefault(name, {"name": name, "count": 0, "replace": 1, "score": 0.0})
            entry["count"] = max(entry["count"], count)
            entry["replace"] = max(entry["replace"], len(phrase))
            # Boards differ in size, so each one's counts are relative; a tag
            # covering both typed words beats any that covers only the last.
            entry["score"] += count / most + (len(phrase) - 1) * 10
    found.pop(word, None)
    ranked = sorted(found.values(), key=lambda entry: entry["score"], reverse=True)[:SUGGEST_LIMIT]
    return [{key: entry[key] for key in ("name", "count", "replace")} for entry in ranked]


def proxied(result: dict) -> bool:
    return any(BOORUS[site].get("proxy") and result["stem"].startswith(BOORUS[site]["prefix"] + "_")
               for site in BOORUS)


def proxy_thumbnails(results: list[dict]) -> None:
    """Cache proxied results' thumbnails locally in one parallel curl batch.
    Hero previews that are not cached yet are fetched afterwards."""
    targets = [result for result in results if proxied(result)]
    if not targets:
        return
    directory = preview_cache_dir()
    thumbs = {result["key"]: directory / f"{result['stem']}-thumb.jpg" for result in targets}
    present = cache_previews({thumbs[result["key"]]: result["url"] for result in targets})
    for result in targets:
        thumb, preview = thumbs[result["key"]], directory / f"{result['stem']}-preview.jpg"
        result["url"] = thumb.as_uri() if thumb in present else ""
        result["previewFetch"] = not (preview.is_file() and preview.stat().st_size)
        if not result["previewFetch"]:
            os.utime(preview)
            result["preview"] = preview.as_uri()


def precache_previews(results: list[dict]) -> dict[str, str]:
    """Cache the leading hero previews that Qt cannot load itself, so stepping
    through them is instant. Returns their file URLs by result key."""
    waiting = [result for result in results if result.get("previewFetch")][:PREVIEW_PRECACHE_COUNT]
    if not waiting:
        return {}
    directory = preview_cache_dir()
    paths = {result["key"]: directory / f"{result['stem']}-preview.jpg" for result in waiting}
    present = cache_previews({paths[result["key"]]: result["preview"] for result in waiting})
    prune_preview_cache(directory)
    return {key: path.as_uri() for key, path in paths.items() if path in present}


def fetch_preview(source: str, identifier: str, url: str) -> dict:
    """Cache one result's hero preview locally and return its file URL."""
    source = search_source(source)
    identifier = result_id(identifier)
    prefix, files = result_board(source, url)
    url = https_url(url, files)
    path = preview_cache_dir() / f"{prefix}_{identifier}-preview.jpg"
    if path not in cache_previews({path: url}):
        raise ActionError("The preview could not be downloaded")
    return {"path": str(path), "url": path.as_uri()}


def result_board(source: str, url: str) -> tuple[str, str]:
    """The saved-name prefix and image host family for a result's image URL."""
    if source == "general":
        return "wallhaven", "wallhaven.cc"
    try:
        host = (urlsplit(url).hostname or "").lower() if isinstance(url, str) else ""
    except ValueError:
        host = ""
    for site, _ in SEARCH_BOORUS[source]:
        files = BOORUS[site]["files"]
        if host == files or host.endswith("." + files):
            return BOORUS[site]["prefix"], files
    raise ActionError("Remote image URL uses an unexpected host")


def download_result(source: str, identifier: str, url: str) -> Path:
    source = search_source(source)
    if source == "workshop":
        # steamcmd finds the item by ID; the URL only names its page.
        return workshop_still(identifier)
    identifier = result_id(identifier)
    prefix, files = result_board(source, url)
    url = https_url(url, files)
    stem = f"{prefix}_{identifier}"
    directory = backend.pictures_dir() / backend.FOLDERS[source]
    for extension in ("png", "jpg"):
        existing = directory / f"{stem}.{extension}"
        if existing.is_file():
            try:
                validate_image(existing)
                return existing
            except ActionError:
                existing.unlink(missing_ok=True)
    return download_image(url, source, min_dimensions(), stem)


def apply_result(source: str, identifier: str, url: str) -> dict:
    path = download_result(source, identifier, url)
    return {**apply(path), "source": source}


def favorite_result(source: str, identifier: str, url: str) -> dict:
    path = download_result(source, identifier, url)
    return backend.favorite_selected(str(path))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Wallpick standalone wallpaper actions")
    parser.add_argument("command", choices=["apply", "favorite-current", "randomanime", "randomwall", "randomgooner",
                                            "randomworkshop", "undo", "search", "shuffle", "suggest", "preview", "apply-result", "favorite-result",
                                            "steam-login"])
    parser.add_argument("arguments", nargs="*")
    args = parser.parse_args(argv)
    try:
        if args.command in ("search", "shuffle"):
            # Read-only, so it neither takes nor waits for the action lock.
            if len(args.arguments) < 2 or not args.arguments[1].isdigit():
                raise ActionError("Search requires a source, a page number and optional tags")
            # One JSON object a line: any partial lists, the full one, and the
            # previews cached after it.
            def emit(data: dict) -> None:
                print(json.dumps(data, ensure_ascii=False), flush=True)

            page = int(args.arguments[1])
            result = search(args.arguments[0], args.arguments[2:], page, shuffled=args.command == "shuffle",
                            partial=emit if page == 1 else None)
            emit(result)
            previews = precache_previews(result["results"])
            if previews:
                emit({"previews": previews})
            return 0
        if args.command == "suggest":
            if not args.arguments:
                raise ActionError("Suggestions need a source and the typed words")
            print(json.dumps({"suggestions": suggest(args.arguments[0], args.arguments[1:])}, ensure_ascii=False))
            return 0
        if args.command == "preview":
            # Only fills the preview cache, so it runs beside other actions too.
            if len(args.arguments) != 3:
                raise ActionError("A preview needs a source, an ID and an image URL")
            print(json.dumps(fetch_preview(*args.arguments)))
            return 0
        with action_lock():
            if args.command == "steam-login":
                return steam_login(args.arguments)
            if args.command == "apply":
                if len(args.arguments) != 1:
                    raise ActionError("Apply requires one image path")
                result = apply(Path(args.arguments[0]))
            elif args.command == "favorite-current":
                if args.arguments:
                    raise ActionError("Favorite current takes no arguments")
                result = favorite_current()
            elif args.command == "undo":
                if args.arguments:
                    raise ActionError("Undo takes no arguments")
                result = undo()
            elif args.command in ("apply-result", "favorite-result"):
                if len(args.arguments) != 3:
                    raise ActionError("A search result needs a source, an ID and an image URL")
                action = apply_result if args.command == "apply-result" else favorite_result
                result = action(*args.arguments)
            else:
                result = random_wallpaper(args.command, args.arguments)
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except NoticeError as error:
        print(f"wallpick: {error}", file=sys.stderr)
        return 3
    except (ActionError, OSError, ValueError) as error:
        print(f"wallpick: {error}", file=sys.stderr)
        return 1


def stop(signum: int, _frame: object) -> None:
    raise SystemExit(128 + signum)


if __name__ == "__main__":
    # The UI cancels actions with SIGTERM; unwinding removes temporary files.
    signal.signal(signal.SIGTERM, stop)
    webcache.enabled = True
    raise SystemExit(main())
