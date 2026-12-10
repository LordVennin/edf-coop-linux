#!/usr/bin/env bash
# Removes EDF6Coop from EARTH DEFENSE FORCE 6 (EDFModLoader and other mods are left alone).
#   ./uninstall.sh [--game-dir DIR]
exec "$(dirname -- "${BASH_SOURCE[0]}")/install.sh" --uninstall "$@"
