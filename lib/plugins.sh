# bp_install_hermes_plugins BUILD_DIR — install catalog plugins with the official CLI.
#
# Hermes has a first-class installer: `hermes plugins install <catalog-name>`
# clones the entry's repository at the exact 40-character SHA the plugin catalog
# reviewed and records the provenance, so what ends up in the image is exactly
# what was reviewed. This buildpack never vendors plugin code: a vendored copy
# drifts from the reviewed pin silently.
#
# Called at build time, after the profile is staged, so the plugins land in the
# image and the container starts without reaching GitHub. HERMES_PLUGIN_LIST is
# a whitespace-separated list of catalog entry names; empty or unset skips the
# step, and HERMES_PLUGINS_INSTALL=off skips it explicitly.
#
# Failure policy: a plugin that cannot be installed FAILS the build. An image
# that silently lacks a requested plugin is worse than no image — the agent
# would answer "tool not found" long after anyone remembers the build log.
bp_install_hermes_plugins() {
  local build_dir="${1:?usage: bp_install_hermes_plugins <build_dir>}"
  local plugin_list profile_name plugin_home name hermes_bin output revision

  plugin_list="$(bp_env HERMES_PLUGIN_LIST "")"
  [ -n "$plugin_list" ] || return 0
  [ "$(bp_env HERMES_PLUGINS_INSTALL "on")" = "off" ] && return 0

  # Install into the profile home the app will actually use: `hermes plugins
  # install` writes to $HERMES_HOME/plugins, and the staged profile wins at
  # runtime (see lib/profile-env.sh). Without a staged profile, install into the
  # build's own Hermes home.
  profile_name="$(bp_env HERMES_PROFILE_NAME "")"
  [ -n "$profile_name" ] || profile_name="${HERMES_PROFILE_NAME:-}"
  if [ -n "$profile_name" ]; then
    plugin_home="${build_dir}/.hermes/profiles/${profile_name}"
    [ -d "$plugin_home" ] || error "HERMES_PLUGIN_LIST is set but profile '${profile_name}' was not staged"
  else
    plugin_home="${build_dir}/.hermes"
  fi

  hermes_bin="${build_dir}/bin/hermes"
  [ -x "$hermes_bin" ] || error "hermes CLI not found at ${hermes_bin}; cannot install plugins"

  export HERMES_HOME="$plugin_home"
  mkdir -p "${plugin_home}/plugins"

  for name in $plugin_list; do
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
      || error "HERMES_PLUGIN_LIST entry '${name}' is not a valid catalog name"
    status "Installing Hermes plugin '${name}' from the plugin catalog"
    # --yes-deps: a non-interactive build must answer the dependency consent.
    # --no-enable: enabling is config (plugins.enabled), not installation.
    if ! output="$(cd "$build_dir" && "$hermes_bin" plugins install "$name" --yes-deps --no-enable 2>&1)"; then
      printf '%s\n' "$output" >&2
      error "Could not install Hermes plugin '${name}' from the plugin catalog"
    fi
    revision="$(git -C "${plugin_home}/plugins/${name}" rev-parse HEAD 2>/dev/null || true)"
    echo "       ${name} @ ${revision:0:10}"
  done

  # Provenance is written by Hermes (.install-metadata.json); keeping it means a
  # later `hermes plugins update` in the image resolves the same catalog entry.
  status "Installed ${plugin_list}"
}
