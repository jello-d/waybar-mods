#!/bin/sh
# setup.sh - build / verify / check the waybar-mods package: upstream Waybar
# (pinned in refs) plus our overlay modules and patches, built from source into
# a prefix. The SINGLE entry point a consumer or provisioning layer uses.
#
#   ./setup.sh install     build + install waybar into ~/.local (INCREMENTAL:
#                          a no-op when the installed waybar matches the current
#                          overlays/patches/upstream pin; safe to re-run every
#                          provision)
#   ./setup.sh verify      build into a THROWAWAY prefix and discard it; proves
#                          the overlays + patches still apply and compile
#                          against the pinned upstream, without touching
#                          ~/.local (CI /
#                          the check you run while iterating on a mod)
#   ./setup.sh check       waybar installed, self-contained by rpath, and in
#                          sync with the source; [OK]/[FAIL] markers
#   ./setup.sh uninstall   remove the installed waybar + the build stamp
#   ./setup.sh test        run the in-repo suite (test/run)
#   ./setup.sh version     the packaged version + the upstream pin
#   ./setup.sh deps        the system deps (share/deps), one per line
#   ./setup.sh deps install [runtime|test|optional...]
#                          install the missing ones (default runtime)
#                          with sudo apt-get; `install` offers it
#
# POSIX sh, non-privileged: the whole path is a user build into a user prefix,
# no sudo. The heavy work is delegated to libexec/build-waybar (the shared
# recipe); this file owns the incremental gate, the stamp, and the audit.
set -eu

PKG=waybar-mods
VERSION=0.1.0
_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ -z "${HOME:-}" ]; then
  HOME=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6 || true)
  if [ -z "$HOME" ]; then
    echo "$PKG: HOME unset and not derivable from passwd" >&2; exit 1
  fi
  export HOME
fi

PREFIX=${PREFIX:-$HOME/.local}
CACHE=${WBM_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/waybar-mods}
STAMP=$CACHE/stamp
WAYBAR=$PREFIX/bin/waybar
RC=0

# --- deps: share/deps, probed through lib/deps_lib ------------------------
# lib/deps_lib is the shared-notes canonical, vendored; the list is the only
# copy of the names. deps_report renders it: a missing runtime dep FAILs,
# a missing test dep WARNs, optional deps are counted, never probed.
. "$_root/lib/deps_lib"
# WBM_DEPS_LIST is a TEST seam (test/deps.t feeds a list it can fail).
DEPS_LIST=${WBM_DEPS_LIST:-$_root/share/deps}

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  _G=$(printf '\033[32m'); _R=$(printf '\033[31m')
  _Y=$(printf '\033[33m'); _O=$(printf '\033[0m')
else _G=; _R=; _Y=; _O=; fi
ok()   { printf '  %s[OK]%s   %s\n' "$_G" "$_O" "$1"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$_R" "$_O" "$1"; RC=1; }
warn() { printf '  %s[WARN]%s %s\n' "$_Y" "$_O" "$1"; }

# The stamp is the whole build input: the upstream pin plus every overlay source
# and patch. Any edit to a module, a patch, or the ref changes it, forcing a
# rebuild; nothing else does. Order is stabilised by the shell glob (sorted).
_want() {
  { cat "$_root/refs"; cat "$_root"/overlays/* "$_root"/patches/*; } \
    | cksum | awk '{print $1"-"$2}'
}

_build() {   # <prefix>
  WBM_ROOT="$_root" WBM_CACHE="$CACHE" \
    sh "$_root/libexec/build-waybar" "$1"
}

# COPY the man page, never symlink it: a deployed link into this clone
# (~/.cache/tackup/pkgs/waybar-mods) dangles when the clone is re-cloned or
# wiped, the place-not-link rule. --remove-destination replaces a prior symlink
# with a real file rather than writing THROUGH it into the clone. Re-copies on
# every run (idempotent), so a man edit propagates on the next install.
_place_man() {   # cheap, idempotent; runs regardless of the build gate
  _man=${XDG_DATA_HOME:-$PREFIX/share}/man
  for _m in "$_root"/man/man*/*.[0-9]; do
    [ -e "$_m" ] || continue
    _d=$_man/$(basename "$(dirname "$_m")")
    mkdir -p "$_d"; cp --remove-destination "$_m" "$_d/$(basename "$_m")"
  done
}

do_install() {
  # Deps first, before anything is placed: on a terminal the missing ones
  # are installed (sudo asks); off one the command is named and this fails.
  deps_ensure "$DEPS_LIST" "$0" || return 1
  _place_man
  _w=$(_want)
  if [ -x "$WAYBAR" ] && [ -r "$STAMP" ] \
     && [ "$(cat "$STAMP" 2>/dev/null)" = "$_w" ]; then
    echo "$PKG: waybar in sync (nothing to build)"; return 0
  fi
  _build "$PREFIX"
  mkdir -p "$CACHE"; printf '%s\n' "$_w" > "$STAMP"
}

do_verify() {
  . "$_root/refs"
  _tmp=$(mktemp -d "${TMPDIR:-/tmp}/waybar-verify.XXXXXX")
  # CHECKED, THEN BAKED IN AS A LITERAL: `trap 'rm -rf "$_tmp"'` removed
  # whatever _tmp held when the trap fired, on an exit path.
  case $_tmp in /?*/waybar-verify.??????) ;;
    *) echo "$PKG: verify: refusing scratch dir [$_tmp]" >&2; exit 1 ;; esac
  _C="'$_tmp'"
  # shellcheck disable=SC2064  # expanding NOW is the point
  trap "rm -rf -- $_C" EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  echo "$PKG: verify build into $_tmp (throwaway) ..."
  _build "$_tmp"
  [ -x "$_tmp/bin/waybar" ] || {
    echo "$PKG: verify FAILED (no waybar produced)" >&2; exit 1; }
  echo "$PKG: verify OK (overlays + patches build against $WAYBAR_REF)"
}

do_uninstall() {
  _bdir=$CACHE/_build
  if [ -d "$_bdir" ]; then
    ninja -C "$_bdir" uninstall >/dev/null 2>&1 || true
  fi
  _man=${XDG_DATA_HOME:-$PREFIX/share}/man
  for _m in "$_root"/man/man*/*.[0-9]; do
    [ -e "$_m" ] || continue
    rm -f "$_man/$(basename "$(dirname "$_m")")/$(basename "$_m")"
  done
  rm -f "$WAYBAR" "$STAMP"
  echo "$PKG: removed installed waybar + man + stamp"
}

do_check() {
  . "$_root/refs"
  echo "== $PKG (waybar from source) =="
  # FIRST: the build deps matter most before there is a waybar to audit
  deps_report "$DEPS_LIST" '  ' "$0" || RC=1
  if [ -x "$WAYBAR" ]; then
    ok "waybar installed ($WAYBAR)"
  else
    bad "waybar not installed ($WAYBAR; run setup.sh install)"
    return
  fi
  if readelf -d "$WAYBAR" 2>/dev/null | grep -E 'RUNPATH|RPATH' \
       | grep -qF '$ORIGIN/../lib'; then
    ok "self-contained by rpath (\$ORIGIN/../lib)"
  else
    bad "waybar has no relative rpath (rebuild: setup.sh install)"
  fi
  if [ -r "$STAMP" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$(_want)" ]; then
    ok "in sync with overlays/patches/upstream pin ($WAYBAR_REF)"
  else
    bad "installed waybar STALE vs source (run setup.sh install)"
  fi
  # The man page must be a COPY, never a symlink into this clone (place rule).
  _man=${XDG_DATA_HOME:-$PREFIX/share}/man
  _mok=1
  for _m in "$_root"/man/man*/*.[0-9]; do
    [ -e "$_m" ] || continue
    _dst=$_man/$(basename "$(dirname "$_m")")/$(basename "$_m")
    if [ -f "$_dst" ] && [ ! -L "$_dst" ]; then :
    else _mok=0; fi
  done
  [ "$_mok" = 1 ] && ok "man page is a copy, not a clone link" \
    || bad "man page missing or still a symlink (run setup.sh install)"
}

_U="usage: setup.sh [install|verify|check|uninstall|test|version|deps]"
# _deps_verb deps [install [scope...]]: the list, or installing from it
# (deps_install: what is missing, that root is needed, then sudo apt-get).
# Any other argument is refused with 1: 2 would read as "not adopted".
_deps_verb() {
  [ "$#" -gt 1 ] || { deps_lines < "$DEPS_LIST"; return; }
  [ "$2" = install ] || {
    echo "setup.sh: deps takes only 'install' ('$2'): one list" >&2; exit 1; }
  shift 2
  for _ds; do
    case $_ds in runtime|test|optional) ;;
      *) echo "setup.sh: deps install: no scope '$_ds'" >&2; exit 1 ;; esac
  done
  deps_install "$DEPS_LIST" "$@"
}

case "${1:-install}" in
  install)   do_install ;;
  verify)    do_verify ;;
  uninstall) do_uninstall ;;
  check)     do_check; exit "$RC" ;;
  test)      exec sh "$_root/test/run" ;;
  version)   . "$_root/refs"; echo "$PKG $VERSION (Waybar $WAYBAR_REF)" ;;
  deps)      _deps_verb "$@" ;;
  -h|--help|help) echo "$_U" ;;
  *) echo "setup.sh: unknown command '${1:-}'" >&2; echo "$_U" >&2; exit 2 ;;
esac
