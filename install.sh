#!/usr/bin/env bash
#
# install.sh - install generate.sh as the `nup` (New Unity Project) command.
#
# By default, a symlink named `nup` is created in ~/.local/bin (or
# XDG_BIN_HOME). Override the destination with NUP_INSTALL_DIR or --dir.
# The script is self-contained: generate.sh does not depend on any other file
# in this repository, so a symlink works from any working directory.

set -euo pipefail

PROGRAM=${0##*/}
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
SOURCE="$SCRIPT_DIR/generate.sh"
COMMAND_NAME=nup
INSTALL_DIR=${NUP_INSTALL_DIR:-${XDG_BIN_HOME:-$HOME/.local/bin}}
TARGET="$INSTALL_DIR/$COMMAND_NAME"
mode=install
force=false

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf 'Usage: %s [options]\n\n' "$PROGRAM"
    cat <<'EOF'
Install generate.sh as the 'nup' (New Unity Project) command.

Options:
  -d, --dir DIR    Install into DIR instead of the default location
  -f, --force      Replace an existing 'nup' symlink or file
  -u, --uninstall  Remove the installed symlink
  -h, --help       Show this help and exit

Environment:
  NUP_INSTALL_DIR  Default install directory (overridden by --dir)
  XDG_BIN_HOME     Used as the default when NUP_INSTALL_DIR is unset

Examples:
  ./install.sh
  ./install.sh --dir /somewhere/on/PATH
  ./install.sh --uninstall
EOF
}

while (( $# > 0 )); do
    case $1 in
        -d|--dir)
            (( $# >= 2 )) || die "'$1' needs a directory. Try '$PROGRAM --help'."
            INSTALL_DIR=$2
            TARGET="$INSTALL_DIR/$COMMAND_NAME"
            shift 2
            ;;
        -f|--force)
            force=true
            shift
            ;;
        -u|--uninstall)
            mode=uninstall
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option '$1'. Try '$PROGRAM --help'."
            ;;
    esac
done

if [[ $mode == uninstall ]]; then
    if [[ ! -e $TARGET && ! -L $TARGET ]]; then
        printf 'Nothing to do: %s does not exist.\n' "$TARGET"
        exit 0
    fi
    if [[ ! -L $TARGET ]]; then
        die "'$TARGET' is not a symlink installed by this script. Refusing to remove it."
    fi
    if [[ $(readlink -- "$TARGET") != "$SOURCE" ]]; then
        die "'$TARGET' points somewhere else. Refusing to remove it."
    fi
    rm -- "$TARGET"
    printf 'Removed %s\n' "$TARGET"
    exit 0
fi

[[ -f $SOURCE ]] || die "Cannot find '$SOURCE' next to $PROGRAM."
[[ -x $SOURCE ]] || die "'$SOURCE' is not executable. Run 'chmod +x $SOURCE' first."

mkdir -p -- "$INSTALL_DIR" || die "Could not create '$INSTALL_DIR'."
INSTALL_DIR=$(cd -- "$INSTALL_DIR" && pwd -P)

if [[ -L $TARGET ]]; then
    current=$(readlink -- "$TARGET")
    if [[ $current == "$SOURCE" ]]; then
        printf 'Already installed: %s -> %s\n' "$TARGET" "$SOURCE"
    else
        $force || die "'$TARGET' is a symlink to '$current'. Use --force to replace it."
        rm -- "$TARGET"
    fi
elif [[ -e $TARGET ]]; then
    $force || die "'$TARGET' already exists. Use --force to replace it."
    if [[ -d $TARGET ]]; then
        die "'$TARGET' is a directory. Remove it manually before installing."
    fi
    rm -- "$TARGET"
fi

if [[ ! -L $TARGET ]]; then
    ln -s -- "$SOURCE" "$TARGET"
    printf 'Installed: %s -> %s\n' "$TARGET" "$SOURCE"
fi

on_path=false
IFS=: read -r -a path_entries <<< "${PATH:-}"
for entry in "${path_entries[@]}"; do
    [[ -n $entry ]] || entry=.
    entry=$(cd -- "$entry" 2>/dev/null && pwd -P) || continue
    if [[ $entry == "$INSTALL_DIR" ]]; then
        on_path=true
        break
    fi
done

if $on_path; then
    printf "Run 'nup --help' to get started.\n"
else
    printf '\nWarning: %s is not on your PATH. Add this to your shell profile:\n' "$INSTALL_DIR"
    printf '  export PATH="%s:$PATH"\n' "$INSTALL_DIR"
fi
