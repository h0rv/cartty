#!/bin/sh
set -eu
installer=$(CDPATH='' cd -- "$(dirname -- "$0")/../site" && pwd)/install.sh
root=$(mktemp -d "${TMPDIR:-/tmp}/cartty-test.XXXXXXXX")
trap 'rm -rf -- "$root"' 0
trap 'exit 1' HUP INT TERM
root=$(cd "$root" && pwd -P)
export HOME="$root/home" TMPDIR="$root/tmp" CARTTY_INSTALL_DIR="$root/install dir"
export fixtures="$root/release" log="$root/requests"
mkdir -p "$HOME/.local/bin" "$TMPDIR" "$root/mock" "$fixtures"
export PATH="$root/mock:$HOME/.local/bin:$PATH"

cat > "$root/mock/uname" <<'EOF'
#!/bin/sh
case $1 in -s) echo "$mock_os" ;; -m) echo "$mock_arch" ;; *) exit 1 ;; esac
EOF
cat > "$root/mock/curl" <<'EOF'
#!/bin/sh
set -eu
out=
while [ "$#" -gt 1 ]; do
    case $1 in -o) out=$2; shift ;; -w|--proto|--proto-redir) shift ;; -I|-fsSL) ;; *) exit 1 ;; esac
    shift
done
printf '%s\n' "$1" >> "$log"
base=https://github.com/h0rv/cartty/releases
case $1 in
    "$base/latest") printf '%s/tag/v1.2.3' "$base" ;;
    "$base/download/v1.2.3/"*) cp "$fixtures/${1##*/}" "$out" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$root/mock/uname" "$root/mock/curl"
fail() { printf '%s\n' "$*" >&2; exit 1; }
clean() {
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || fail 'download files left behind'
    [ -z "$(find "$CARTTY_INSTALL_DIR" -name '.cartty.*' -print)" ] || fail 'staging file left behind'
}
sums() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi
}
try_failure() {
    if sh "$installer" > "$root/output" 2>&1; then fail 'unexpected install success'; fi
    cmp "$root/old" "$CARTTY_INSTALL_DIR/cartty"
    clean
}
export mock_os mock_arch
printf '#!/bin/sh\necho installed\n' > "$root/cartty"
tar -czf "$root/archive" -C "$root" cartty
for pair in Darwin:arm64 Darwin:x86_64 Linux:x86_64 Linux:aarch64; do
    mock_os=${pair%:*}; mock_arch=${pair#*:}
    case $mock_os in Darwin) os=darwin ;; Linux) os=linux ;; esac
    case $mock_arch in aarch64) arch=arm64 ;; *) arch=$mock_arch ;; esac
    asset=cartty-$os-$arch.tar.gz
    cp "$root/archive" "$fixtures/$asset"
    hash=$(sums "$fixtures/$asset")
    printf '%s  %s\n' "${hash%% *}" "$asset" > "$fixtures/SHA256SUMS"
    : > "$log"
    sh < "$installer" > "$root/output"
    [ "$(wc -l < "$log" | tr -d ' ')" = 3 ] || fail 'unexpected number of requests'
    grep -F "add this directory to PATH: $CARTTY_INSTALL_DIR" "$root/output" >/dev/null
    [ "$("$CARTTY_INSTALL_DIR/cartty")" = installed ] || fail 'binary not executable'
    clean
done
(unset CARTTY_INSTALL_DIR; sh "$installer") > "$root/output"
[ -x "$HOME/.local/bin/cartty" ] || fail 'did not prefer ~/.local/bin'
if grep -q PATH "$root/output"; then fail 'unexpected PATH hint'; fi
printf 'previous binary\n' > "$root/old"
cp "$root/old" "$CARTTY_INSTALL_DIR/cartty"
printf 'not an archive\n' > "$fixtures/$asset"
try_failure
grep -q 'checksum mismatch' "$root/output"
hash=$(sums "$fixtures/$asset")
printf '%s  %s\n' "${hash%% *}" "$asset" > "$fixtures/SHA256SUMS"
try_failure
grep -q 'cannot extract' "$root/output"
rm "$fixtures/$asset"
try_failure
: > "$log"
mock_os=FreeBSD; try_failure
mock_os=Linux; mock_arch=i686; try_failure
[ ! -s "$log" ] || fail 'download attempted on unsupported platform'
printf 'Installer tests passed.\n'
