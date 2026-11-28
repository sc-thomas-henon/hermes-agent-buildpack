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
echo "OK"

echo "== profile distribution staging =="
PROFILE_APP="$TMP/profile-app"
PROFILE_ENV="$TMP/profile-env"
mkdir -p "$PROFILE_APP/skills/tech-digest" "$PROFILE_APP/sessions" "$PROFILE_APP/memories" "$PROFILE_APP/logs" "$PROFILE_ENV"
printf 'name: tech-digest\nversion: 0.1.0\n' > "$PROFILE_APP/distribution.yaml"
printf 'model:\n  provider: openrouter\n' > "$PROFILE_APP/config.yaml"
printf '# Tech Digest\n' > "$PROFILE_APP/SOUL.md"
printf 'name: tech-digest\n' > "$PROFILE_APP/skills/tech-digest/SKILL.md"
printf 'should-not-copy\n' > "$PROFILE_APP/skills/tech-digest/.env"
printf 'should-not-copy\n' > "$PROFILE_APP/.env"
printf '{"token":"should-not-copy"}\n' > "$PROFILE_APP/auth.json"
printf 'session data\n' > "$PROFILE_APP/sessions/session.jsonl"
printf 'memory data\n' > "$PROFILE_APP/memories/MEMORY.md"
printf 'runtime log\n' > "$PROFILE_APP/logs/gateway.log"
printf 'tech-digest\n' > "$PROFILE_ENV/HERMES_PROFILE_NAME"
ENV_DIR="$PROFILE_ENV"
source "$BP_DIR/lib/common.sh"
source "$BP_DIR/lib/profile.sh"
bp_stage_hermes_profile "$PROFILE_APP"
PROFILE_HOME="$PROFILE_APP/.hermes/profiles/tech-digest"
test -f "$PROFILE_HOME/distribution.yaml"
test -f "$PROFILE_HOME/config.yaml"
test -f "$PROFILE_HOME/SOUL.md"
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
  export HERMES_PROFILE_NAME=tech-digest
  unset HERMES_HOME
  source "$PROFILE_APP/.profile.d/000_hermes_profile.sh"
  test "$HERMES_HOME" = /app/.hermes/profiles/tech-digest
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
