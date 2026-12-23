#!/usr/bin/env bash
set -euo pipefail

project_dir="${WALLPICK_APP_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
qs_bin="${WALLPICK_QS:-qs}"
python_bin="${WALLPICK_PYTHON:-python3}"
find_instance() {
    "$qs_bin" list --all --json | "$python_bin" -c '
import json, sys
instances = [i for i in json.load(sys.stdin) if i.get("shell_id") == "wallpick"]
print(instances[0]["id"] if instances else "")
'
}
enable_compositor_blur() {
    # Hyprland 0.55 does not expose ext-background-effect-v1. A namespace-
    # scoped runtime rule gives Wallpick backdrop blur without changing config.
    if [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && command -v hyprctl >/dev/null 2>&1; then
        hyprctl eval 'hl.layer_rule({ name = "wallpick-glass", match = { namespace = "^wallpick$" }, blur = true, ignore_alpha = 0.08 })' >/dev/null 2>&1 || true
    fi
}
if [[ "${WALLPICK_PACKAGED:-0}" != 1 ]]; then
    shader="$project_dir/src/shaders/inkbleed.frag"
    compiled="$shader.qsb"
    if [[ ! -e "$compiled" || "$shader" -nt "$compiled" ]]; then
        qsb --glsl "100 es,120,150" --hlsl 50 --msl 12 -o "$compiled" "$shader"
    fi
fi

case "${1:-open}" in
    apply) shift; exec "$python_bin" "$project_dir/scripts/actions.py" apply -- "$@" ;;
    favorite) shift; exec "$python_bin" "$project_dir/scripts/actions.py" favorite-current -- "$@" ;;
    undo) shift; exec "$python_bin" "$project_dir/scripts/actions.py" undo -- "$@" ;;
    fetch)
        shift
        case "${1:-}" in
            anime) command=randomanime ;;
            general) command=randomwall ;;
            gooner) command=randomgooner ;;
            workshop) command=randomworkshop ;;
            *) echo "Usage: wallpick fetch {anime|general|gooner|workshop} [tags...]" >&2; exit 2 ;;
        esac
        shift
        exec "$python_bin" "$project_dir/scripts/actions.py" "$command" -- "$@"
        ;;
    steam-login) shift; exec "$python_bin" "$project_dir/scripts/actions.py" steam-login -- "$@" ;;
    stop)
        instance="$(find_instance)"
        [[ -z "$instance" ]] && exit 0
        exec "$qs_bin" kill -i "$instance"
        ;;
    foreground)
        instance="$(find_instance)"
        if [[ -n "$instance" ]]; then echo "Wallpick is already running; use stop first."; exit 0; fi
        enable_compositor_blur
        exec "$qs_bin" -p "$project_dir/src" --no-duplicate
        ;;
    open|close|toggle|status|refresh|random-anime|random-wall|random-gooner|random-workshop)
        action="${1:-open}"
        case "$action" in
            random-anime) ipc_function=randomAnime ;;
            random-wall) ipc_function=randomWall ;;
            random-gooner) ipc_function=randomGooner ;;
            random-workshop) ipc_function=randomWorkshop ;;
            *) ipc_function="$action" ;;
        esac
        # Usually it is running: ask it directly, without looking it up first.
        "$qs_bin" -p "$project_dir/src" ipc call wallpick "$ipc_function" 2>/dev/null && exit 0
        instance="$(find_instance)"
        if [[ -z "$instance" ]]; then
            if [[ "$action" == close || "$action" == status ]]; then
                [[ "$action" == status ]] && echo stopped
                exit 0
            fi
            enable_compositor_blur
            "$qs_bin" -p "$project_dir/src" --no-duplicate --daemonize
            target=(-p "$project_dir/src" ipc)
        else
            # Started from another installation, such as before an update.
            target=(ipc -i "$instance")
        fi
        for _ in {1..200}; do
            if "$qs_bin" "${target[@]}" call wallpick status >/dev/null 2>&1; then
                exec "$qs_bin" "${target[@]}" call wallpick "$ipc_function"
            fi
            sleep 0.03
        done
        echo "Wallpick did not become ready within 10 seconds; inspect its Quickshell log." >&2
        exit 1
        ;;
    --help|-h) echo "Usage: wallpick [open|close|toggle|status|stop|refresh|foreground|random-anime|random-wall|random-gooner|random-workshop|apply PATH|favorite|undo|fetch SOURCE TAGS...|steam-login [ACCOUNT]]" ;;
    *) echo "Unknown command. Run wallpick --help." >&2; exit 2 ;;
esac
