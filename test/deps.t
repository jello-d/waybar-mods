#!/bin/sh
# test/deps.t - `setup.sh deps` and the deps half of `check` (shared-notes
# _install-placement.md "setup.sh deps"). A provisioner reads exit 2 from an
# unknown verb as "not adopted" and any other failure as a broken package, so
# the usage exit is pinned here too; so is the skip helper naming the package
# from the list.
set -eu
. "$(dirname "$0")/lib.sh"
harness_init deps
S=$HERE/setup.sh
. "$HERE/lib/deps_lib"
# XDG_DATA_HOME unset, or the man audit would read the live one
run() { env -u XDG_DATA_HOME HOME="$T" PREFIX="$T/p" WBM_CACHE="$T/c" \
  NO_COLOR=1 sh "$S" "$@"; }

# --- deps: the validated list, no option, and the usage exit ---------------
_o=$(run deps) || fail "setup.sh deps failed"
[ "$_o" = "$(deps_lines < "$HERE/share/deps")" ] \
  || fail "deps did not print the validated share/deps"
[ -n "$_o" ] || fail "deps printed nothing"
_rc=0; run deps --system >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps took an option (exit $_rc)"
_rc=0; run no-such-verb >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown verb exited $_rc, not the usage exit 2"

# --- check: runtime missing FAILs, test missing WARNs, optional unprobed ----
# With no waybar built, too: the deps matter most before the first build.
L=$T/list
printf 'runtime cmd sh dash\nruntime cmd no-such-r pkg-r\n' > "$L"
printf 'test cmd no-such-t pkg-t\noptional cmd no-such-o pkg-o\n' >> "$L"
_o=$(WBM_DEPS_LIST=$L run check 2>&1) || :
case $_o in *"[FAIL] missing runtime dep: cmd no-such-r (install pkg-r)"*) ;;
  *) fail "a missing runtime dep was not a FAIL naming pkg-r: $_o" ;; esac
case $_o in *"[WARN] missing test dep: cmd no-such-t (install pkg-t)"*) ;;
  *) fail "a missing test dep was not a WARN naming pkg-t: $_o" ;; esac
case $_o in *no-such-o*) fail "an optional dep was probed: $_o" ;; esac
printf 'runtime deb x y\n' > "$L"
_o=$(WBM_DEPS_LIST=$L run check 2>&1) || :
case $_o in *"unknown kind 'deb'"*"[FAIL] list is malformed"*) ;;
  *) fail "a malformed list was not named: $_o" ;; esac

# --- dep_have: present, missing naming its package, undeclared --------------
printf 'test cmd sh dash\ntest cmd no-such-h pkg-h\n' > "$L"
# in a subshell: a wrong skip EXITS 0, which would read as this test skipping
_o=$(WBM_DEPS_LIST=$L dep_have cmd sh && echo "went on") || :
[ "$_o" = "went on" ] || fail "dep_have missed a present dep: $_o"
_o=$(WBM_DEPS_LIST=$L dep_have cmd no-such-h; echo "went on")
case $_o in "skip deps (needs cmd no-such-h (install pkg-h))") ;;
  *) fail "dep_have did not skip naming the package: $_o" ;; esac
_o=$(WBM_DEPS_LIST=$L dep_have cmd no-such-h "part 1"; echo "went on")
case $_o in "ok   deps (part 1; needs cmd no-such-h (install pkg-h))") ;;
  *) fail "dep_have did not pass naming the package: $_o" ;; esac
_o=$(WBM_DEPS_LIST=$L dep_have cmd undeclared-z 2>&1) || :
case $_o in *"does not declare it"*) ;;
  *) fail "dep_have accepted an undeclared dep: $_o" ;; esac

# --- the VERDICT, against a clean install ----------------------------------
# A real install builds Waybar (minutes, and the network), so a clean one is
# FAKED: a binary with the relative rpath, the man copy, and the stamp. The
# stamp restates setup.sh's _want; should the two drift, the clean check below
# goes red (STALE), so the restatement cannot pass silently.
dep_have cmd c++ "verb, usage exit, check, skip helper; no verdict"
mkdir -p "$T/p/bin" "$T/p/share/man/man1" "$T/c"
printf 'int main() { return 0; }\n' > "$T/w.cpp"
c++ -o "$T/p/bin/waybar" '-Wl,-rpath,$ORIGIN/../lib' "$T/w.cpp" \
  || fail "could not build the stand-in waybar"
cp "$HERE"/man/man1/*.1 "$T/p/share/man/man1/"
{ cat "$HERE/refs"; cat "$HERE"/overlays/* "$HERE"/patches/*; } \
  | cksum | awk '{print $1"-"$2}' > "$T/c/stamp"
printf 'runtime cmd sh dash\ntest cmd no-such-t pkg-t\n' > "$L"
_rc=0; WBM_DEPS_LIST=$L run check >"$T/out" 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "a clean install with its deps present failed:
$(cat "$T/out")"
grep -q '\[OK\]   1 runtime and test deps present; 0 optional' "$T/out" \
  || fail "a good list was not counted: $(cat "$T/out")"
printf 'runtime cmd no-such-r pkg-r\n' > "$L"
_rc=0; WBM_DEPS_LIST=$L run check >/dev/null 2>&1 || _rc=$?
[ "$_rc" != 0 ] || fail "a runtime miss did not fail an otherwise clean check"

pass "verb, usage exit, check, clean-install verdict, skip helper"
