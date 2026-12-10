#!/usr/bin/env bash
# EDF6Coop installer for Linux (Linux Mint / Ubuntu / Debian and other distros; Steam + Proton).
#
# EDF6Coop.dll is a Windows plugin that runs inside EARTH DEFENSE FORCE 6, and on Linux the game itself
# runs through Proton. So nothing is "ported": this script does what INSTALL.bat / install.ps1 do on
# Windows - it finds the game in your Steam library and copies the plugin and EDFModLoader in - and then
# tells you the one extra step Proton needs (a Steam launch option).
#
#   ./install.sh                     install the latest official release (downloaded from GitHub)
#   ./install.sh --version 2.10.0    install that release
#   ./install.sh --zip FILE          install from a release zip you already downloaded
#   ./install.sh --game-dir DIR      the game folder (the one holding EDF6.exe), if it is not found
#   ./install.sh --uninstall         remove EDF6Coop again (same as ./uninstall.sh)
set -euo pipefail

REPO_URL='https://github.com/hajisensai/edf-coop-stable'
GAME_FOLDER='EARTH DEFENSE FORCE 6'
LAUNCH_OPTION='WINEDLLOVERRIDES="winmm=n,b" %command%'
# SHA-256 of the official EDFModLoader v1.0.10 winmm.dll (it has a multithread bug; the package ships a fixed build).
LOADER_OFFICIAL_SHA256='b80e4da6ae7264f0e9774c992de3c5f9b6e9bc9422146adeeb5bb2bd681e112e'

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
uninstall=0
game=''
zip=''
version=''

usage() { sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --uninstall) uninstall=1 ;;
        --game-dir) [ $# -ge 2 ] || { echo "--game-dir needs a folder" >&2; exit 2; }; game="$2"; shift ;;
        --game-dir=*) game="${1#*=}" ;;
        --zip) [ $# -ge 2 ] || { echo "--zip needs a file" >&2; exit 2; }; zip="$2"; shift ;;
        --zip=*) zip="${1#*=}" ;;
        --version) [ $# -ge 2 ] || { echo "--version needs a version, e.g. 2.10.0" >&2; exit 2; }; version="$2"; shift ;;
        --version=*) version="${1#*=}" ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [ -t 1 ]; then red=$'\e[31m'; green=$'\e[32m'; yellow=$'\e[33m'; bold=$'\e[1m'; off=$'\e[0m'
else red=''; green=''; yellow=''; bold=''; off=''; fi
ok()   { printf '%s%s%s\n' "$green" "$*" "$off"; }
warn() { printf '%s%s%s\n' "$yellow" "$*" "$off"; }
die()  { printf '%s%s%s\n' "$red" "$*" "$off" >&2; exit 1; }

# ---- finding the game ------------------------------------------------------------------------------------

# Every Steam library: the usual install places (native package, Flatpak, Snap) and what their
# libraryfolders.vdf lists (other drives).
steam_libraries() {
    local root vdf
    for root in "$HOME/.steam/steam" "$HOME/.steam/root" "$HOME/.steam/debian-installation" \
                "$HOME/.local/share/Steam" \
                "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam" \
                "$HOME/.var/app/com.valvesoftware.Steam/data/Steam" \
                "$HOME/snap/steam/common/.local/share/Steam"; do
        [ -d "$root" ] || continue
        printf '%s\n' "$root"
        for vdf in "$root/steamapps/libraryfolders.vdf" "$root/config/libraryfolders.vdf"; do
            [ -f "$vdf" ] || continue
            sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$vdf" | sed 's/\\\\/\\/g'
        done
    done
}

find_game() {
    local d lib
    # Running from inside the game folder (zip extracted there) also works.
    for d in "$here" "$(dirname -- "$here")" "$PWD"; do
        if [ -f "$d/EDF6.exe" ]; then printf '%s\n' "$d"; return 0; fi
    done
    while IFS= read -r lib; do
        d="$lib/steamapps/common/$GAME_FOLDER"
        if [ -f "$d/EDF6.exe" ]; then (cd -- "$d" && pwd -P); return 0; fi
    done < <(steam_libraries)
    return 1
}

if [ -z "$game" ]; then
    if ! game="$(find_game)"; then
        warn 'Could not find the EDF6 folder automatically.'
        echo 'In your Steam library right-click EDF6 -> Manage -> Browse local files, then paste that folder path here:'
        read -r -p 'Game folder: ' game || true
        # A path dragged into the terminal arrives quoted; file managers paste file:// URLs.
        game="${game#file://}"; game="${game%\'}"; game="${game#\'}"; game="${game%\"}"; game="${game#\"}"
    fi
fi
game="${game%/}"
[ -n "$game" ] && [ -f "$game/EDF6.exe" ] || die "No EDF6.exe in this folder: $game"
echo "Game folder: $game"

# A running game holds these files. Under Proton the game's process is named after its .exe.
if pgrep -x 'EDF6\.exe' >/dev/null 2>&1; then
    die 'Quit the game first, then run this again.'
fi

# ---- paths in the game folder ----------------------------------------------------------------------------

# Windows names are case-insensitive, Linux folders are not: the game (through Proton) finds "mods/plugins"
# as well as "Mods/Plugins". Use whatever spelling is already there instead of making a second folder next
# to it that differs only in case.
ci_path() {  # ci_path <relative path>  ->  path below $game, existing parts in their own spelling
    local rel="$1" cur="$game" part match
    local -a parts
    IFS='/' read -r -a parts <<< "$rel"
    for part in "${parts[@]}"; do
        match=''
        if [ -d "$cur" ] && [ ! -e "$cur/$part" ]; then
            match="$(find "$cur" -mindepth 1 -maxdepth 1 -iname "$part" -print -quit 2>/dev/null || true)"
        fi
        if [ -n "$match" ]; then cur="$match"; else cur="$cur/$part"; fi
    done
    printf '%s\n' "$cur"
}

plugins="$(ci_path 'Mods/Plugins')"
sha256_of() { sha256sum -- "$1" | cut -d' ' -f1 | tr 'A-Z' 'a-z'; }

# ---- uninstall -------------------------------------------------------------------------------------------

if [ "$uninstall" -eq 1 ]; then
    # The record the plugin keeps of the port it asked the router to forward.
    port=''
    for name in EDF6Coop.upnp EDF6DirectNet.upnp; do
        record="$(ci_path "Mods/Plugins/$name")"
        if [ -f "$record" ]; then
            port="$(tr -d '\0\r' < "$record" | sed -n 's/.*UDP[[:space:]]\{1,\}\([0-9]\{1,5\}\).*/\1/p' | head -n1)"
            [ -n "$port" ] && break
        fi
    done
    for f in 'Mods/Plugins/EDF6Coop.dll' README_EDF6Coop.txt README_EDF6Coop_zh.txt README_EDF6Coop_ja.txt \
             EDF6Coop_AllowFirewall.bat EDFModLoader_LICENSE.txt; do
        rm -f -- "$(ci_path "$f")"
    done
    # Settings, logs, the crash dump, the UPnP records, and what the auto-updater keeps next to the DLL.
    # EDF6DirectNet.ini / EDF6MultiSlot.ini are the player's old settings and stay; so do the .disabled old plugins.
    for f in EDF6Coop.ini EDF6Coop.log EDF6Coop.log.1 EDF6Coop.log.queue EDF6Coop-crash.dmp EDF6Coop.upnp \
             EDF6DirectNet.upnp EDF6Coop.dll.old EDF6Coop.dll.trial EDF6Coop.dll.bad EDF6Coop.dll.rolledback; do
        rm -f -- "$(ci_path "Mods/Plugins/$f")"
    done
    if [ -d "$plugins" ]; then
        find "$plugins" -maxdepth 1 -type f -iname 'EDF6Coop.dll.new*' -delete
    fi
    ok 'EDF6Coop removed. EDFModLoader and other mods were left untouched.'
    if [ -n "$port" ]; then
        echo "The plugin had asked your router (UPnP) to forward UDP $port. If you no longer host, delete the"
        echo "entry described as EDF6DirectNet in your router's port-forwarding page (it is harmless otherwise)."
    fi
    echo "If you added a firewall rule for hosting, remove it with:  sudo ufw delete allow <port>/udp"
    echo "If no other EDFModLoader mods are left, you can also clear the Steam launch option:  $LAUNCH_OPTION"
    exit 0
fi

# ---- the package -----------------------------------------------------------------------------------------

work="$(mktemp -d "${TMPDIR:-/tmp}/edf6coop.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

fetch() {  # fetch <url> <file>
    if command -v curl >/dev/null 2>&1; then curl -fsSL --retry 3 -o "$2" -- "$1"
    elif command -v wget >/dev/null 2>&1; then wget -q -O "$2" -- "$1"
    else die 'Neither curl nor wget is installed. Run:  sudo apt install wget'; fi
}

# The newest release's version: GitHub redirects .../releases/latest to .../releases/tag/v<version>.
latest_version() {
    local to=''
    if command -v curl >/dev/null 2>&1; then
        to="$(curl -fsS -o /dev/null -w '%{redirect_url}' -- "$REPO_URL/releases/latest" 2>/dev/null || true)"
    elif command -v wget >/dev/null 2>&1; then
        to="$(wget -q -S --spider --max-redirect=0 -- "$REPO_URL/releases/latest" 2>&1 |
              sed -n 's/^[[:space:]]*[Ll]ocation:[[:space:]]*//p' | tr -d '\r' | head -n1)"
    fi
    case "$to" in */releases/tag/v[0-9]*) printf '%s\n' "${to##*/tag/v}" ;; *) return 1 ;; esac
}

# A build made from this source tree (see README: building needs a Windows toolchain) is used when it is there.
local_build="$here/multislot/dist"
if [ -z "$zip" ] && [ -z "$version" ] && [ -f "$local_build/EDF6Coop.dll" ] && [ -f "$local_build/winmm.dll" ]; then
    echo "Using the build in $local_build"
    pkg="$work/pkg"
    mkdir -p "$pkg/Mods/Plugins"
    cp -- "$local_build/EDF6Coop.dll" "$pkg/Mods/Plugins/EDF6Coop.dll"
    cp -- "$local_build/winmm.dll" "$pkg/winmm.dll"
    cp -- "$here"/dist/README_EDF6Coop*.txt "$pkg/"
    cp -- "$here/multislot/third_party/EDFModLoader/LICENSE.txt" "$pkg/EDFModLoader_LICENSE.txt"
else
    if [ -z "$zip" ]; then
        if [ -z "$version" ]; then
            version="$(latest_version)" || die "Could not ask GitHub for the latest release. Download EDF6Coop-<version>.zip from
$REPO_URL/releases/latest and run:  ./install.sh --zip <that file>"
        fi
        version="${version#v}"
        [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Not a version (expected e.g. 2.10.0): $version"
        zip="$work/EDF6Coop-$version.zip"
        url="$REPO_URL/releases/download/v$version/EDF6Coop-$version.zip"
        echo "Downloading EDF6Coop $version ..."
        fetch "$url" "$zip" || die "Download failed: $url"
        fetch "$url.sha256" "$zip.sha256" || die "Download failed: $url.sha256"
        want="$(tr -d '\r' < "$zip.sha256" | cut -d' ' -f1 | tr 'A-Z' 'a-z')"
        have="$(sha256_of "$zip")"
        [ -n "$want" ] && [ "$want" = "$have" ] || die "The downloaded zip is damaged (SHA-256 $have, the release says $want). Try again."
    fi
    [ -f "$zip" ] || die "No such file: $zip"
    pkg="$work/pkg"
    mkdir -p "$pkg"
    if command -v unzip >/dev/null 2>&1; then
        unzip -q -o -- "$zip" -d "$pkg" || die "Could not extract $zip"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -I -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$zip" "$pkg" ||
            die "Could not extract $zip"
    else
        die 'Neither unzip nor python3 is installed. Run:  sudo apt install unzip'
    fi
    [ -f "$pkg/Mods/Plugins/EDF6Coop.dll" ] || die "$zip is not an EDF6Coop release package (no Mods/Plugins/EDF6Coop.dll in it)"
fi

# ---- install ---------------------------------------------------------------------------------------------

copy_into() {  # copy_into <file in the package> <path relative to the game folder>
    local dst
    dst="$(ci_path "$2")"
    mkdir -p -- "$(dirname -- "$dst")"
    cp -f -- "$pkg/$1" "$dst"
}

copy_into 'Mods/Plugins/EDF6Coop.dll' 'Mods/Plugins/EDF6Coop.dll'
for f in README_EDF6Coop.txt README_EDF6Coop_zh.txt README_EDF6Coop_ja.txt EDFModLoader_LICENSE.txt; do
    if [ -f "$pkg/$f" ]; then copy_into "$f" "$f"; fi
done
plugins="$(ci_path 'Mods/Plugins')"

# The plugins EDF6Coop replaces: both would hook the same game code. Renamed, not deleted, so going back
# is a rename; their .ini files stay for EDF6Coop to carry over.
for old in EDF6DirectNet.dll EDF6MultiSlot.dll; do
    path="$(ci_path "Mods/Plugins/$old")"
    [ -f "$path" ] || continue
    mv -f -- "$path" "$path.disabled"
    echo "Disabled the replaced plugin (renamed to .disabled): $old"
done
for f in README_EDF6DirectNet.txt README_EDF6DirectNet_zh.txt README_EDF6DirectNet_ja.txt README_EDF6DirectNet_en.txt \
         EDF6DirectNet_AllowFirewall.bat 'EDF6DirectNet_防火墙放行.bat' README_EDF6MultiSlot.txt RELEASE_NOTES_EDF6MultiSlot.md; do
    rm -f -- "$(ci_path "$f")"
done
ok 'EDF6Coop installed.'

# EDFModLoader loads the plugin. The package bundles a fixed build of the official v1.0.10 loader (the official one
# has a multithread bug). It is installed when there is no winmm.dll; an existing winmm.dll is replaced only when it
# is byte-identical to the official v1.0.10 one (backed up first). Any other winmm.dll may be a newer or patched
# loader that other mods rely on, and stays as it is.
loader_src="$pkg/winmm.dll"
loader_dst="$(ci_path 'winmm.dll')"
if [ ! -f "$loader_dst" ]; then
    [ -f "$loader_src" ] || die 'The package has no winmm.dll (EDFModLoader) and the game folder has none either.'
    cp -f -- "$loader_src" "$loader_dst"
    ok 'Installed EDFModLoader (v1.0.10, fixed build, MIT license, see EDFModLoader_LICENSE.txt).'
elif [ -f "$loader_src" ] && [ "$(sha256_of "$loader_dst")" = "$LOADER_OFFICIAL_SHA256" ] &&
     [ "$(sha256_of "$loader_src")" != "$LOADER_OFFICIAL_SHA256" ]; then
    [ -e "$loader_dst.bak-official" ] || cp -- "$loader_dst" "$loader_dst.bak-official"
    cp -f -- "$loader_src" "$loader_dst"
    ok 'Replaced the official v1.0.10 EDFModLoader (winmm.dll) with the fixed build (multithread bug); the original is saved as winmm.dll.bak-official.'
else
    echo 'Found an existing EDFModLoader (winmm.dll); left it as is.'
fi

cat <<EOF

${bold}One more step, in Steam (needed once):${off}
Proton uses its own built-in winmm.dll unless told otherwise, and then the mod loader never starts.
Right-click EARTH DEFENSE FORCE 6 in your Steam library -> Properties -> General -> Launch Options, and paste:

    ${bold}${LAUNCH_OPTION}${off}

Then start the game from Steam as usual. The first start creates
  $plugins/EDF6Coop.ini  (settings)
  $plugins/EDF6Coop.log  (log)
A line "==== EDF6Coop x.y.z ====" in the log means the plugin loaded. If the log is missing, the launch
option above is not set (or has a typo). See README_EDF6Coop.txt in the game folder for everything else.

Hosting a direct-connect room (Mode=host) needs inbound UDP on ListenPort (27015 unless you changed it).
Linux Mint's firewall is off by default; if you turned it on:  sudo ufw allow 27015/udp
EOF
