#!/usr/bin/env python3
"""Local wallpaper index and selected-file favorite helper for the QML UI."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
from urllib.parse import quote

import workshop


EXTENSIONS = {".jpg", ".jpeg", ".png"}
FOLDERS = {
    "favorites": "favorite",
    "anime": "random_konachan",
    "general": "random_wallhaven",
    "gooner": "random_gooner",
    # Still frames of Wallpaper Engine video wallpapers.
    "workshop": "random_workshop",
}


def pictures_dir() -> Path:
    return Path(os.environ.get("WALLPICK_PICTURES_DIR", "~/Pictures")).expanduser().resolve()


def digest(path: Path) -> str:
    hashed = hashlib.sha256()
    with path.open("rb") as image:
        for chunk in iter(lambda: image.read(1024 * 1024), b""):
            hashed.update(chunk)
    return hashed.hexdigest()


def images(folder: Path) -> list[Path]:
    if not folder.is_dir():
        return []
    try:
        files = []
        for path in folder.iterdir():
            try:
                if path.is_file() and path.suffix.lower() in EXTENSIONS:
                    files.append((path.stat().st_mtime, path))
            except OSError:
                continue
    except OSError:
        return []
    return [path for _, path in sorted(files, key=lambda entry: entry[0], reverse=True)]


def dimensions(path: Path) -> tuple[int, int]:
    """The picture's size from its header, or zeros when it cannot be read."""
    try:
        from PIL import Image  # Only a scan needs it; "cursor" must stay fast.
        with Image.open(path) as image:
            return image.size
    except Exception:  # A damaged file must not hide the rest of the folder.
        return 0, 0


def record(path: Path, source: str, applied: bool = False, favorite: bool = False) -> dict:
    stat = path.stat()
    width, height = dimensions(path)
    return {
        "path": str(path),
        # The current marker is overwritten in place. A revision in the URL
        # invalidates Qt's image cache without changing the command path.
        "url": path.as_uri() + f"?v={stat.st_mtime_ns}",
        "name": path.name,
        "source": source,
        "mtime": stat.st_mtime,
        "applied": applied,
        "favorite": favorite,
        "width": width,
        "height": height,
    }


def favorite_check():
    """A function telling whether an image has an identical copy in Favorites.
    Only files of equal size are read."""
    by_size = {}
    for path in images(pictures_dir() / FOLDERS["favorites"]):
        try:
            by_size.setdefault(path.stat().st_size, []).append(path)
        except OSError:
            continue
    digests = {}

    def is_favorite(path: Path) -> bool:
        size = path.stat().st_size
        if size not in by_size:
            return False
        if size not in digests:
            digests[size] = set()
            for favorite in by_size[size]:
                try:
                    digests[size].add(digest(favorite))
                except OSError:
                    continue
        return digest(path) in digests[size]

    return is_favorite


def scan() -> dict:
    root = pictures_dir()
    current_files = images(root / ".current-wallpaper")
    current = current_files[0] if current_files else None
    try:
        current_size = current.stat().st_size if current else None
        current_digest = digest(current) if current else None
        current_record = record(current, "current", True) if current else None
    except OSError:
        # wallset replaces the marker; a concurrent scan can catch it between files.
        current = None
        current_size = current_digest = current_record = None

    is_favorite = favorite_check()
    sources = {}
    all_items = []
    for key, name in FOLDERS.items():
        folder = root / name
        collection = []
        for path in images(folder):
            same = False
            try:
                if current and path.stat().st_size == current_size:
                    same = digest(path) == current_digest
                collection.append(record(path, key, same, key == "favorites" or is_favorite(path)))
            except OSError:
                continue
        sources[key] = {"exists": folder.is_dir(), "path": str(folder), "items": collection}
        all_items.extend(collection)

    add_workshop_items(sources["workshop"])

    # Keep the separate questionable collection out of the default feed.
    recent = sorted((item for item in all_items if item["source"] != "gooner"),
                    key=lambda item: item["mtime"], reverse=True)
    sources["recent"] = {"exists": bool(all_items), "path": "", "items": recent}

    applied_path = next((item["path"] for item in all_items if item["applied"]), "")
    return {"pictures": str(root), "sources": sources,
            "current": current_record, "appliedPath": applied_path}


def add_workshop_items(source: dict) -> None:
    """Video and scene wallpapers Steam has downloaded but Wallpick has not
    turned into a still yet. Applying one saves its still into the Workshop folder."""
    saved = {Path(item["path"]).stem for item in source["items"]}
    pending = []
    for entry in workshop.wallpaper_items():
        stem = f"workshop_{entry['id']}"
        if stem in saved:
            continue
        preview = entry["preview"].as_uri() if entry["preview"] else ""
        pending.append({
            "key": f"workshop:{stem}",
            "id": entry["id"],
            "stem": stem,
            "source": "workshop",
            # Not an image file yet, so it is applied like a search result.
            "remote": True,
            "path": "",
            "name": entry["title"] or f"Workshop #{entry['id']}",
            "url": preview,
            "preview": preview,
            "full": "steam",
            "mtime": entry["mtime"],
            "applied": False,
            "favorite": False,
        })
    if pending:
        source["exists"] = True
        source["items"] = sorted(source["items"] + pending, key=lambda item: item["mtime"], reverse=True)


def copies(path: Path, source: str) -> list[Path]:
    """The images in a source folder with exactly the same contents."""
    size = path.stat().st_size
    wanted = None
    found = []
    for candidate in images(pictures_dir() / FOLDERS[source]):
        try:
            if candidate.stat().st_size != size:
                continue
            wanted = wanted or digest(path)
            if digest(candidate) == wanted:
                found.append(candidate)
        except OSError:
            continue
    return found


def saved_favorite(path: Path) -> Path | None:
    """The favorite holding the same image, so favoriting twice adds no copy."""
    return next(iter(copies(path, "favorites")), None)


def selected_image(raw_path: str) -> Path:
    path = Path(raw_path).expanduser().resolve(strict=True)
    root = pictures_dir().resolve()
    permitted = [root / name for name in FOLDERS.values()]
    if path.suffix.lower() not in EXTENSIONS or not any(path.is_relative_to(folder) for folder in permitted):
        raise ValueError("Selected image is outside the configured wallpaper folders")
    return path


def trash(path: Path) -> None:
    """Move a file to the desktop trash (freedesktop.org layout), so it can be restored."""
    root = workshop.data_home() / "Trash"
    for name in ("files", "info"):
        (root / name).mkdir(mode=0o700, parents=True, exist_ok=True)
    for index in range(1000):
        name = f"{path.stem}{f'_{index}' if index else ''}{path.suffix}"
        info = root / "info" / f"{name}.trashinfo"
        if (root / "files" / name).exists():
            continue
        try:
            with info.open("x", encoding="utf-8") as output:
                output.write(f"[Trash Info]\nPath={quote(str(path))}\n"
                             f"DeletionDate={time.strftime('%Y-%m-%dT%H:%M:%S')}\n")
        except FileExistsError:
            continue
        try:
            shutil.move(path, root / "files" / name)
        except OSError:
            info.unlink(missing_ok=True)
            raise
        return
    raise OSError("Could not find a free name in the trash")


def unfavorite_selected(raw_path: str) -> dict:
    """Take an image out of Favorites. The copy may be the only one left, so it
    goes to the trash rather than being deleted."""
    found = copies(selected_image(raw_path), "favorites")
    if not found:
        raise ValueError("This image is not in favorites")
    for favorite in found:
        trash(favorite)
    return {"removed": len(found)}


def favorite_selected(raw_path: str) -> dict:
    path = selected_image(raw_path)
    root = pictures_dir().resolve()
    saved = saved_favorite(path)
    if saved:
        return {"path": str(saved), "name": saved.name, "existing": True}
    destination = root / FOLDERS["favorites"]
    destination.mkdir(parents=True, exist_ok=True)
    candidate = destination / f"favorite_{int(time.time())}{path.suffix.lower()}"
    counter = 1
    while candidate.exists():
        candidate = destination / f"favorite_{int(time.time())}_{counter}{path.suffix.lower()}"
        counter += 1
    shutil.copy(path, candidate)
    return {"path": str(candidate), "name": candidate.name}


def cursor_position() -> dict:
    """Optional host integration; absence of hyprctl must not prevent opening."""
    command = shutil.which("hyprctl")
    if not command or not os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        return {}
    try:
        output = subprocess.run([command, "cursorpos", "-j"], capture_output=True,
                                text=True, check=True, timeout=0.5)
        value = json.loads(output.stdout)
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["scan", "favorite-selected", "unfavorite-selected", "cursor"])
    parser.add_argument("path", nargs="?")
    args = parser.parse_args()
    try:
        if args.command == "scan":
            result = scan()
        elif args.command == "cursor":
            result = cursor_position()
        else:
            if not args.path:
                parser.error(f"{args.command} requires a path")
            action = favorite_selected if args.command == "favorite-selected" else unfavorite_selected
            result = action(args.path)
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except (OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
