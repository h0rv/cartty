#!/bin/sh
# Install a published cartty release without elevated privileges.
set -eu

fail() { printf 'cartty: %s\n' "$*" >&2; exit 1; }

fetch() {
    curl -fsSL --proto '=https' --proto-redir '=https' "$@"
}

# Only use stable bin directories; a virtual environment or toolchain on
# PATH should not become the permanent home of cartty.
choose_dir() {
    preferred=$HOME/.local/bin
    rest=${PATH-}:
    first=
    while [ -n "$rest" ]; do
        entry=${rest%%:*}
        rest=${rest#*:}
        case $entry in "$preferred") dest=$preferred; return ;; "$HOME/bin"|/usr/local/bin|/opt/homebrew/bin) ;; *) continue ;; esac
        if [ -d "$entry" ] && [ -w "$entry" ] && [ -x "$entry" ]; then
            if [ -z "$first" ]; then first=$entry; fi
        fi
    done
    dest=${first:-$preferred}
}

on_path() {
    rest=${PATH-}:
    while [ -n "$rest" ]; do
        entry=${rest%%:*}
        rest=${rest#*:}
        if [ "$(CDPATH='' cd -P -- "${entry:-.}" 2>/dev/null && pwd -P)" = "$dest" ]; then return 0; fi
    done
    return 1
}

main() {
    case $(uname -s) in Darwin) os=darwin ;; Linux) os=linux ;; *) fail 'unsupported operating system' ;; esac
    case $(uname -m) in arm64|aarch64) arch=arm64 ;; x86_64|amd64) arch=x86_64 ;; *) fail 'unsupported architecture' ;; esac
    asset=cartty-$os-$arch.tar.gz
    releases=https://github.com/h0rv/cartty/releases
    resolved=$(fetch -I -o /dev/null -w '%{url_effective}' "$releases/latest") || fail 'cannot resolve latest release'
    tag=${resolved#"$releases/tag/"}
    case $tag in ''|.|..|*[!a-zA-Z0-9._-]*) fail 'unexpected latest release URL' ;; esac
    base=$releases/download/$tag

    if [ -n "${CARTTY_INSTALL_DIR:-}" ]; then dest=$CARTTY_INSTALL_DIR; else choose_dir; fi
    case $dest in /*) ;; *) dest=$PWD/$dest ;; esac
    work=
    stage=
    trap 'if [ -n "$stage" ]; then rm -f -- "$stage"; fi; if [ -n "$work" ]; then rm -rf -- "$work"; fi' 0
    trap 'exit 1' HUP INT TERM
    work=$(mktemp -d "${TMPDIR:-/tmp}/cartty.XXXXXXXX")
    fetch -o "$work/SHA256SUMS" "$base/SHA256SUMS" || fail 'cannot download SHA256SUMS'
    fetch -o "$work/archive" "$base/$asset" || fail "cannot download $asset"
    expected=$(LC_ALL=C awk -v name="$asset" '
        NF == 2 && ($2 == name || $2 == "*" name) { n++; digest=$1 }
        END { if (n != 1 || length(digest) != 64 || digest ~ /[^0-9a-fA-F]/) exit 1; print tolower(digest) }
    ' "$work/SHA256SUMS") || fail "missing or invalid checksum for $asset"
    if command -v sha256sum >/dev/null 2>&1; then
        actual=$(sha256sum < "$work/archive")
    else
        actual=$(shasum -a 256 < "$work/archive")
    fi
    [ "${actual%% *}" = "$expected" ] || fail "checksum mismatch for $asset"

    mkdir -p -- "$dest"
    dest=$(CDPATH='' cd -P -- "$dest" && pwd -P)
    [ ! -d "$dest/cartty" ] || fail "$dest/cartty is a directory"
    stage=$(mktemp "$dest/.cartty.XXXXXXXX")
    tar -xzOf "$work/archive" cartty > "$stage" || fail 'cannot extract cartty'
    [ -s "$stage" ] || fail 'empty cartty binary'
    chmod 755 "$stage"
    mv -f -- "$stage" "$dest/cartty"
    stage=
    printf 'Installed cartty %s to %s/cartty\n' "$tag" "$dest"
    if ! on_path; then printf 'To run cartty by name, add this directory to PATH: %s\n' "$dest"; fi
}

# Keep this last: a truncated curl | sh input must not start the installation.
main "$@"
