# test/lib.sh - harness for waybar-mods's shell tests (test/*.t), sourced by
# each. Call `harness_init <name>`: sets HERE (the repo root, so a test reaches
# setup.sh + overlays/ + patches/ + libexec/), a private scratch dir T (removed
# on exit), and the pass/fail helpers. Everything a test touches is confined to
# T. POSIX sh; run one with `sh test/<name>.t`, all with test/run.
harness_init() {   # <name>
  TEST_NAME=$1
  HERE=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
  # THE SCRATCH DIR (agent-tools' scratch_lib, vendored): checked, then its
  # LITERAL path baked into the EXIT trap; `trap 'rm -rf "$T"'` removed
  # whatever T held when it fired. A signal now ends the test. A test adds
  # cleanup with scratch_on_exit, never a trap of its own.
  . "$HERE/test/scratch_lib"
  scratch_init "$1" || exit 1
}
pass() { printf 'ok   %s%s\n' "$TEST_NAME" "${1:+ ($1)}"; }
fail() { printf 'FAIL %s: %s\n' "$TEST_NAME" "$1" >&2; exit 1; }
skip() { printf 'skip %s (%s)\n' "$TEST_NAME" "$1"; exit 0; }

# dep_have <kind> <arg> [pass-message]: returns 0 when share/deps' dep is
# present. Otherwise ENDS the test naming what to install FROM THE LIST
# (never a second copy of the names): a skip, or with a pass-message, a pass
# that says which parts ran. A dep the list does not declare is a test bug.
dep_have() {
  . "$HERE/lib/deps_lib"
  deps_probe "$1" "$2" && return 0
  _dh_p=$(deps_lines < "${WBM_DEPS_LIST:-$HERE/share/deps}" \
    | awk -v k="$1" -v a="$2" '$2 == k && $3 == a { print $4; exit }')
  [ -n "$_dh_p" ] || fail "dep_have $1 $2: share/deps does not declare it"
  _dh_w=$(deps_want "$1" "$2" "$_dh_p")
  [ -z "${3:-}" ] || { pass "$3; needs $_dh_w"; exit 0; }
  skip "needs $_dh_w"
}
