"""Remote answers kept on disk, so repeating a search does not repeat its requests.

Off unless actions.py runs as a command: nothing here may outlive a test.
"""

import hashlib
import json
import os
from pathlib import Path
import secrets
import time


enabled = False
KEEP = 400


def directory() -> Path:
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    return cache / "wallpick" / "responses"


def cached(key: str, seconds: int, fetch):
    """fetch()'s JSON-compatible answer, or the one it gave less than so many
    seconds ago. Failures are not kept."""
    if not enabled:
        return fetch()
    path = directory() / f"{hashlib.sha1(key.encode()).hexdigest()}.json"
    try:
        if 0 <= time.time() - path.stat().st_mtime < seconds:
            return json.loads(path.read_bytes())
    except (OSError, ValueError):
        pass
    answer = fetch()
    try:
        store(path, answer)
    except OSError:
        pass  # A cache that cannot be written only costs speed.
    return answer


def store(path: Path, answer: object) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    partial = path.with_name(f".{path.name}.{secrets.token_hex(4)}.part")
    try:
        partial.write_text(json.dumps(answer), encoding="utf-8")
        os.replace(partial, path)
    finally:
        partial.unlink(missing_ok=True)
    files = list(path.parent.glob("*.json"))
    if len(files) > KEEP:
        # Another process may be pruning too.
        aged = sorted(((file.stat().st_mtime, file) for file in files if file.exists()), reverse=True)
        for _, old in aged[KEEP * 3 // 4:]:
            old.unlink(missing_ok=True)
