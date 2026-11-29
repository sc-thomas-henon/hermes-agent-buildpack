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

echo "== profile hooks: a distribution .profile.d/ boots after the profile selector =="
HOOK_APP="$TMP/hook-app"
PROFILE_ENV="$TMP/hook-env"
mkdir -p "$HOOK_APP/.hermes/profiles/tech-digest" "$PROFILE_ENV"
printf 'tech-digest' > "$PROFILE_ENV/HERMES_PROFILE_NAME"
mkdir -p "$PROFILE_REPO/.profile.d"
printf 'export FROM_PROFILE_HOOK=yes\n' > "$PROFILE_REPO/.profile.d/restore-thing.sh"
printf 'export SHADOW=1\n' > "$PROFILE_REPO/.profile.d/00-hermes_profile.sh"
cp -a "$PROFILE_REPO"/. "$HOOK_APP/.hermes/profiles/tech-digest/"
(
  source "$BP_DIR/lib/common.sh"
  source "$BP_DIR/lib/profile.sh"
  ENV_DIR="$PROFILE_ENV" bp_write_profile_selector "$HOOK_APP"
) >/dev/null
test -f "$HOOK_APP/.profile.d/011_restore-thing.sh"          # numbered after the selector
test -f "$HOOK_APP/.profile.d/010_00-hermes_profile.sh"     # cannot shadow 000_
# `set -e` is off inside a subshell that a test uses for assertions only, so a
# failing `test` surfaces as a visible FAIL rather than a silent early exit.
(
  export HERMES_PROFILE_NAME=tech-digest
  for f in "$HOOK_APP"/.profile.d/*.sh; do source "$f"; done
  test "$FROM_PROFILE_HOOK" = yes
  test -n "$HERMES_HOME"
)
echo "OK"

# The buildpack reads its configuration through bp_env, i.e. from $ENV_DIR
# files (Scalingo exports), not from plain shell variables.
PLUGIN_BUILD="$TMP/plugin-build"
mkdir -p "$PLUGIN_BUILD/.hermes/profiles/tech-digest"
PLUGIN_ENV="$TMP/plugin-env"
mkdir -p "$PLUGIN_ENV"
plugin_case() (
  source "$BP_DIR/lib/common.sh"
  source "$BP_DIR/lib/plugins.sh"
  ENV_DIR="$PLUGIN_ENV" HERMES_PROFILE_NAME=tech-digest bp_install_hermes_plugins "$PLUGIN_BUILD"
)
plugin_case >/dev/null
test ! -d "$PLUGIN_BUILD/.hermes/plugins"
printf 'fake-plugin\n' > "$PLUGIN_ENV/HERMES_PLUGIN_LIST"
printf 'off\n' > "$PLUGIN_ENV/HERMES_PLUGINS_INSTALL"
plugin_case >/dev/null
test ! -d "$PLUGIN_BUILD/.hermes/plugins"
rm -f "$PLUGIN_ENV/HERMES_PLUGINS_INSTALL"
printf '../evil\n' > "$PLUGIN_ENV/HERMES_PLUGIN_LIST"
if plugin_case >/dev/null 2>&1; then
  echo "FAIL: a path-like plugin name should be rejected"
  exit 1
fi
echo "OK"

echo "== plugin list: installs through the official CLI into the staged profile =="
PLUGIN_HOME="$PLUGIN_BUILD/.hermes/profiles/tech-digest"
PIN="cb7faabcdcef8ada4b721730a995e5d60327018d"
mkdir -p "$PLUGIN_BUILD/bin" "$TMP/fake-plugin-src"
printf 'name: fake-plugin\nversion: 0.1.0\n' > "$TMP/fake-plugin-src/plugin.yaml"
cat > "$PLUGIN_BUILD/bin/hermes" <<FAKE
#!/usr/bin/env bash
# Stand-in for the hermes CLI: asserts the exact invocation the buildpack must
# make, then leaves a checkout at the catalog pin, like the real installer does.
[ "\$1" = plugins ] && [ "\$2" = install ] || { echo "unexpected argv: \$*" >&2; exit 2; }
[ "\$3" = fake-plugin ] || { echo "unexpected plugin: \$3" >&2; exit 2; }
case " \$* " in *" --yes-deps "*) ;; *) echo "missing --yes-deps" >&2; exit 2 ;; esac
case " \$* " in *" --no-enable "*) ;; *) echo "missing --no-enable" >&2; exit 2 ;; esac
[ "\$HERMES_HOME" = "$PLUGIN_HOME" ] || { echo "wrong HERMES_HOME: \$HERMES_HOME" >&2; exit 2; }
_dest="\$HERMES_HOME/plugins/fake-plugin"
mkdir -p "\$_dest"
cp "$TMP/fake-plugin-src/plugin.yaml" "\$_dest/"
echo "Installed fake-plugin at $PIN"
FAKE
chmod 755 "$PLUGIN_BUILD/bin/hermes"
printf 'fake-plugin\n' > "$PLUGIN_ENV/HERMES_PLUGIN_LIST"
plugin_case >/dev/null
test -f "$PLUGIN_HOME/plugins/fake-plugin/plugin.yaml"
echo "OK"

echo "== plugin list: a failed install fails the build, not silently =="
cat > "$PLUGIN_BUILD/bin/hermes" <<'FAKE'
#!/usr/bin/env bash
echo "simulated catalog fetch failure" >&2
exit 1
FAKE
chmod 755 "$PLUGIN_BUILD/bin/hermes"
rm -rf "$PLUGIN_HOME/plugins/fake-plugin"
if plugin_case >/dev/null 2>&1; then
  echo "FAIL: a failed plugin install must fail the build"
  exit 1
fi
echo "OK"

echo "== local patches: every patches/*.patch applies to the pinned tag =="
# The patch files are verified against the tag the buildpack actually pins, so a
# patch that no longer applies fails here rather than on a production build.
PATCH_TAG="$(bash -c 'source "$1/conf/versions.sh"; printf %s "$HERMES_AGENT_VERSION"' _ "$BP_DIR")"
PATCH_SRC="${TMP}/patch-check"
if ! git clone -q --depth 1 --branch "$PATCH_TAG" https://github.com/NousResearch/hermes-agent.git "$PATCH_SRC" 2>/dev/null; then
  echo "SKIP: could not clone hermes-agent $PATCH_TAG (offline?)"
else
  for patch_file in "$BP_DIR"/patches/*.patch; do
    [ -e "$patch_file" ] || continue
    git -C "$PATCH_SRC" apply -p1 --check --whitespace=nowarn "$patch_file" \
      || { echo "FAIL: $(basename "$patch_file") does not apply to $PATCH_TAG"; exit 1; }
  done
  echo "OK"
  rm -rf "$PATCH_SRC"
fi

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
