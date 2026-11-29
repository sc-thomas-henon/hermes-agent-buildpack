#!/usr/bin/env bash
set -e
set -o pipefail

BP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/cache" "$TMP/env"

echo "== bash -n on all scripts =="
for f in "$BP_DIR"/bin/detect "$BP_DIR"/bin/compile "$BP_DIR"/bin/release \
         "$BP_DIR"/lib/*.sh "$BP_DIR"/conf/*.sh "$BP_DIR"/test/run.sh; do
  bash -n "$f"
done
echo "OK"

echo "== detect on buildpack source tree as app (expect match) =="
"$BP_DIR/bin/detect" "$BP_DIR" | grep -qx 'Hermes Agent (Python)'
echo "OK"

echo "== detect on fixture app (expect match) =="
"$BP_DIR/bin/detect" "$BP_DIR/test/fixture-app"
echo "OK"

echo "== detect on empty app (expect exit 1) =="
mkdir -p "$TMP/empty-app"
if "$BP_DIR/bin/detect" "$TMP/empty-app"; then
  echo "FAIL: detect should have exited 1"
  exit 1
fi
echo "OK"

echo "== release YAML =="
cp -r "$BP_DIR/test/fixture-app" "$TMP/build"
"$BP_DIR/bin/release" "$TMP/build" | tee "$TMP/release.yaml"
grep -q "^default_process_types:" "$TMP/release.yaml"
grep -q "web: hermes gateway run" "$TMP/release.yaml"
# A staged profile points HERMES_HOME at a named profile home, where Hermes refuses a
# gateway of its own unless --force is passed (exit 78 -> crashed-error at boot).
grep -q "web: hermes gateway run --force" "$TMP/release.yaml"
echo "OK"

echo "== profile distribution staging =="
PROFILE_APP="$TMP/profile-app"
PROFILE_REPO="$TMP/my-hermes"
PROFILE_ENV="$TMP/profile-env"
mkdir -p "$PROFILE_APP" "$PROFILE_REPO/skills/tech-digest" "$PROFILE_REPO/sessions" "$PROFILE_REPO/memories" "$PROFILE_REPO/logs" "$PROFILE_ENV"
printf 'name: tech-digest\nversion: 0.1.0\n' > "$PROFILE_REPO/distribution.yaml"
printf 'model:\n  provider: openrouter\n' > "$PROFILE_REPO/config.yaml"
printf '# Tech Digest from profile repository\n' > "$PROFILE_REPO/SOUL.md"
printf 'name: tech-digest\n' > "$PROFILE_REPO/skills/tech-digest/SKILL.md"
printf 'should-not-copy\n' > "$PROFILE_REPO/skills/tech-digest/.env"
printf 'should-not-copy\n' > "$PROFILE_REPO/.env"
printf '{"token":"should-not-copy"}\n' > "$PROFILE_REPO/auth.json"
printf 'session data\n' > "$PROFILE_REPO/sessions/session.jsonl"
printf 'memory data\n' > "$PROFILE_REPO/memories/MEMORY.md"
printf 'runtime log\n' > "$PROFILE_REPO/logs/gateway.log"
git -C "$PROFILE_REPO" init -q -b main
git -C "$PROFILE_REPO" add -A
git -C "$PROFILE_REPO" -c user.name=BuildpackTest -c user.email=buildpack-test@example.invalid commit -qm 'fixture profile'
printf 'wrong source\n' > "$PROFILE_APP/SOUL.md"
printf 'tech-digest\n' > "$PROFILE_ENV/HERMES_PROFILE_NAME"
printf '%s\n' "$PROFILE_REPO" > "$PROFILE_ENV/HERMES_PROFILE_REPO"
printf 'main\n' > "$PROFILE_ENV/HERMES_PROFILE_REF"
ENV_DIR="$PROFILE_ENV"
source "$BP_DIR/lib/common.sh"
source "$BP_DIR/lib/profile.sh"
bp_stage_hermes_profile "$PROFILE_APP"
PROFILE_HOME="$PROFILE_APP/.hermes/profiles/tech-digest"
test -f "$PROFILE_HOME/distribution.yaml"
test -f "$PROFILE_HOME/config.yaml"
grep -q 'from profile repository' "$PROFILE_HOME/SOUL.md"
test -f "$PROFILE_HOME/skills/tech-digest/SKILL.md"
test ! -e "$PROFILE_HOME/skills/tech-digest/.env"
test ! -e "$PROFILE_HOME/.env"
test ! -e "$PROFILE_HOME/auth.json"
test ! -e "$PROFILE_HOME/sessions"
test ! -e "$PROFILE_HOME/memories"
test ! -e "$PROFILE_HOME/logs"
bp_write_profile_selector "$PROFILE_APP"
test -f "$PROFILE_APP/.profile.d/000_hermes_profile.sh"
(
  export HERMES_PROFILE_NAME=tech-digest HERMES_PROFILE_GITHUB_TOKEN=test-only-secret
  unset HERMES_HOME
  source "$PROFILE_APP/.profile.d/000_hermes_profile.sh"
  test "$HERMES_HOME" = /app/.hermes/profiles/tech-digest
  test -z "${HERMES_PROFILE_GITHUB_TOKEN:-}"
)
(
  export HERMES_PROFILE_NAME=tech-digest HERMES_HOME=/custom/hermes-home
  source "$BP_DIR/lib/profile-env.sh"
  test "$HERMES_HOME" = /custom/hermes-home
)
echo "OK"

if [ "${1:-}" = "--compile" ]; then
  echo "== compile fixture app (needs root + network) =="
  "$BP_DIR/bin/compile" "$TMP/build" "$TMP/cache" "$TMP/env"
  "$TMP/build/.venv/bin/hermes" --version
  test -d "$TMP/build/hermes-src"
  test -f "$TMP/build/.profile.d/hermes.sh"
  test "$(grep -c 'HERMES_CONFIG_YAML' "$TMP/build/.profile.d/hermes.sh")" -ge 1
  test "$(grep -c 'HERMES_CONFIG_YAML' "$TMP/build/.hermes/config.yaml" 2>/dev/null || true)" -eq 0
  echo "OK"
else
  echo "== compile skipped (pass --compile to run it, e.g. inside scalingo/scalingo-26) =="
fi

echo "ALL TESTS PASSED"
