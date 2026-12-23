**A cinematic wallpaper picker for NixOS and Hyprland.** Browse saved images, preview them in a drifting gallery, apply one when you are ready, or fetch something new from Konachan, Wallhaven and the Steam Workshop. The Quickshell interface and wallpaper backend ship together in one flake.

## Quick start

Run without installing:

```sh
nix run github:ilqqy/wallpick
```

Open, toggle, or close the popup:

```sh
nix run github:ilqqy/wallpick -- open
nix run github:ilqqy/wallpick -- toggle
nix run github:ilqqy/wallpick -- close
```

Install into your user profile for a short `wallpick` command:

```sh
nix profile add github:ilqqy/wallpick
wallpick open
```

Requires a **Wayland session with layer-shell support**. NixOS + Hyprland is the tested setup. The package includes Quickshell, `awww`, image validation, and the download tools; no Fish functions, API keys, or edits to your NixOS configuration are needed.

## Preview

<p align="center">
  <img src="docs/preview.png" alt="Wallpick wallpaper browser showing the preview, source folders, carousel, and actions" width="910">
</p>

The screenshot uses original sample wallpapers created for this project.

## How it works

Select a wallpaper in the gallery to update the large preview. **Apply** sets it on your desktop. Selection alone never changes your wallpaper. **Favorite** keeps one copy of each image and shows a filled heart; pressing it again moves that copy to the trash.

To find something specific, pick **Anime**, **Non-anime**, **Gooner** or **Workshop** in the menu inside the search field, type tags such as `bleach`, `rezero emilia -chibi`, or `dark forest`, and press **Search** or Enter. The gallery then shows matching wallpapers from that source (Anime lists the best-rated first, Non-anime the most relevant) and loads more as you near the end. **Anime** searches Konachan plus safe landscape wallpapers from yande.re and Danbooru, alternating between the three sites; **Non-anime** searches Wallhaven. Each result's name says where it came from, and a site that is down only drops its own results. Words that together name one tag are searched as that tag, so `jujutsu kaisen` finds `jujutsu_kaisen` and `gojo satoru` finds `gojou_satoru`. Tags with a colon, such as `re:zero`, work too, and so do filters such as `score:>50`. In **Anime** and **Gooner** the field completes tags as you type: **Up/Down** and **Enter**, **Tab** or a click pick one. Nothing is downloaded until you press **Apply** or **Favorite** on the one you picked. It is saved in the source folder as `konachan_<id>`, `yandere_<id>`, `danbooru_<id>` or `wallhaven_<id>`, so applying it again reuses the file. **Back** on the preview, or the **Recent** and **Favorites** tabs, leaves the results.

**Random** sits beside the search field and shows a random draw of wallpapers matching the tags (in Anime, from all three sites), or of everything when the field is empty. Like a search, it only previews: press it again for another draw, and **Apply** the one you like. After applying, **Undo** in the status line, the **Z** key or `wallpick undo` brings back the previous wallpaper; doing it again returns to the new one. The **R** key does the same for a remote source; in **Recent** and **Favorites** it only picks a saved image to preview. Gooner is a separate questionable-rating mode and stays out of Recent.

### Steam Workshop

**Workshop** lists Wallpaper Engine wallpapers from the Steam Workshop and sets them as ordinary still images:

- **Scene** wallpapers (most of the Workshop): Wallpick unpacks the scene and uses its background picture at full size. On the Workshop, a plain picture uploaded to Wallpaper Engine is also a scene. For animated scenes you get the artwork without its effects. If a scene has no landscape picture at least the minimum size, Wallpick says so and leaves your wallpaper alone.
- **Video** wallpapers: Wallpick saves one full-resolution frame from the video.
- **Web** and **application** wallpapers have no picture, so they are left out.

The still is saved as `workshop_<id>.jpg` (or `.png` if it has transparency). Searches list wallpapers rated *Everyone*, matching your words against titles and descriptions. With no words, you get the most popular of all time. Results tagged smaller than the minimum size, or in portrait, are skipped. The gallery previews are Steam's small thumbnails; the wallpaper you apply is full size.

Wallpapers reach Wallpick in two ways:

- **Subscriptions.** Scene and video wallpapers you subscribed to in the Steam client are listed in the Workshop folder without any setup; `wallpick random-workshop` opens that folder in the popup. This includes extra Steam library folders and Flatpak Steam. Steam only downloads subscriptions when Wallpaper Engine is installed. Wallpick reads these files and never changes them.
- **Search and Random.** Anything else is downloaded with the bundled `steamcmd` when you press **Apply** or **Favorite**. Steam only allows this for an account that owns Wallpaper Engine. Sign in once in a terminal:

  ```sh
  wallpick steam-login your_account_name
  ```

  `steamcmd` asks for your password and Steam Guard code itself; Wallpick never sees them. Later downloads reuse the sign-in token `steamcmd` saves. `steamcmd` runs with a private home in `~/.local/share/wallpick/steamcmd`, so it never touches your Steam client's files. After the still is saved, the download is deleted. The first download also updates `steamcmd`, which takes a minute or two.

If the sign-in is missing or has expired, or the account does not own Wallpaper Engine, the status line says so. `steamcmd` is unfree but redistributable. The flake allows only that package, and it exists only on x86_64-linux. On aarch64, Workshop search and local subscriptions still work, but downloads do not.

The popup uses a dark translucent surface with compositor blur. On Hyprland, the launcher adds a Wallpick-only blur rule for the current session; it does not edit your Hyprland or NixOS configuration. Other layer-shell compositors show the readable translucent surface without that Hyprland-specific blur rule.

The package starts `awww-daemon` on demand if one is not already running. It stores downloaded images and a copy of the current wallpaper in these folders:

| Source | Default folder |
| --- | --- |
| Favorites | `~/Pictures/favorite` |
| Anime | `~/Pictures/random_konachan` |
| Non-anime | `~/Pictures/random_wallhaven` |
| Gooner | `~/Pictures/random_gooner` |
| Workshop (video frames) | `~/Pictures/random_workshop` |
| Current wallpaper | `~/Pictures/.current-wallpaper` |

Existing images in those folders appear automatically. Failed downloads leave the current wallpaper marker intact.

To stay fast, Wallpick keeps gallery thumbnails, remote previews and recent answers from the sites in `~/.cache/wallpick`. The same search repeated within 15 minutes shows the same list; Random always asks again. The folder is safe to delete.

## Declarative installation

Add Wallpick to your flake inputs:

```nix
inputs.wallpick.url = "github:ilqqy/wallpick";
```

Import the module appropriate to your configuration, then enable it:

```nix
# In your NixOS module list:
inputs.wallpick.nixosModules.default

# In a NixOS module:
programs.wallpick.enable = true;
```

Or use Home Manager:

```nix
# In your Home Manager imports:
inputs.wallpick.homeManagerModules.default

# In your Home Manager configuration:
programs.wallpick.enable = true;
```

Either module adds the package and desktop entry. You can also add `inputs.wallpick.packages.${pkgs.stdenv.hostPlatform.system}.default` directly to `environment.systemPackages` or `home.packages`. The modules do not change Waybar, bindings, or services.

## Commands and controls

After installing into your profile:

```sh
wallpick toggle
wallpick status
wallpick stop
wallpick random-anime
wallpick random-wall
wallpick random-gooner
wallpick random-workshop

wallpick apply /absolute/path/to/image.png
wallpick favorite
wallpick undo
wallpick fetch anime rezero -chibi
wallpick fetch general dark forest
wallpick fetch workshop rain
wallpick steam-login your_account_name
```

Wallpick runs only while its popup is open: closing it frees its memory, after any download or wallpaper change in progress has finished. Searches and the chosen collection start fresh next time.

The `random-*` commands send requests to the UI, starting it for the job if needed; `apply`, `favorite`, `undo`, and `fetch` run the bundled backend directly. Unlike the Random button, `random-*` and `fetch` apply the wallpaper immediately, which suits a key or Waybar binding.

In the popup: **Esc** closes, **Left/Right** and **Home/End** browse, **Enter** applies once the preview has loaded, **F** adds or removes a favorite, **Z** undoes the last wallpaper change, **R** runs Random for the selected source, and **/** focuses the search field. These keys also work on a Russian layout. In the source menu, **Up/Down** choose and **Enter** selects. In the search field, Enter lists the results and moves focus to the gallery, so you can browse with the arrow keys and press Enter to apply. The carousel also supports dragging and the mouse wheel.

For a future Waybar binding, use the installed `wallpick toggle` command. You can map other clicks to `wallpick random-anime` or `wallpick favorite`. The repository does not modify Waybar.

## Configuration

Set these variables before starting Wallpick. Run `wallpick stop` first if it is already open.

| Variable | Default | Purpose |
| --- | --- | --- |
| `WALLPICK_PICTURES_DIR` | `~/Pictures` | Root for downloads, favorites, and current wallpaper tracking |
| `WALLPICK_MIN_WIDTH` | `1920` | Minimum width for remote results |
| `WALLPICK_MIN_HEIGHT` | `1080` | Minimum height for remote results |
| `WALLPICK_PYWAL` | `auto` | Regenerate the pywal palette after applying. `auto` does so only if `~/.cache/wal/colors.json` already exists; `1` always, `0` never |
| `WALLPICK_WAL_COLORS` | `~/.cache/wal/colors.json` | pywal palette the interface takes its colours from; it updates live when wal rewrites it |
| `WALLPICK_REDUCED_MOTION` | `0` | Set to `1` to stop ambient and spring animations |
| `WALLPICK_STEAM_DIR` | native, `~/.steam/steam` and Flatpak Steam | Steam client folder to read Workshop subscriptions from |
| `WALLPICK_STEAMCMD_HOME` | `~/.local/share/wallpick/steamcmd` | Private home for `steamcmd`. It must be inside your home directory, because `steam-run` hides `/tmp` |
| `WALLPICK_STEAM_USER` | saved by `steam-login` | Steam account name for Workshop downloads |

For example: `WALLPICK_PICTURES_DIR="$HOME/Pictures/Wallpick" nix run github:ilqqy/wallpick`.

After regenerating the palette, Wallpick restarts `waybar.service` if it is an active systemd user service, so the bar picks up the new colors. Other applications that use pywal colors need their own reload hook.

## Development

```sh
git clone https://github.com/ilqqy/wallpick.git
cd wallpick
nix develop
./scripts/run.sh open

python3 tests/actions_test.py
python3 tests/check.py
nix flake check
nix build .
```

The tests use temporary picture folders and mocked wallpaper commands. `tests/check.py` needs a Wayland session for its popup checks; `nix flake check` runs the backend suite without a desktop or network connection.

Wallpick supports PNG and JPEG; Workshop scenes and videos become JPEG (or PNG) stills. Remote sources need internet access, and the shader rim needs Qt 6 GPU rendering. Hyprland provides the tested monitor placement and outside-click behavior; other layer-shell compositors may work with reduced integration. X11 and GNOME/KDE are not supported targets.
