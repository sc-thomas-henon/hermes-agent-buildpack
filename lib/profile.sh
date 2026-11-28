# bp_stage_hermes_profile BUILD_DIR — stage a distribution as an active profile.
bp_stage_hermes_profile() {
  local build_dir="${1:?usage: bp_stage_hermes_profile <build_dir>}"
  local profile_name manifest manifest_name profile_home file dir

  profile_name="$(bp_env HERMES_PROFILE_NAME "")"
  [ -n "$profile_name" ] || return 0

  if [[ ! "$profile_name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
    error "HERMES_PROFILE_NAME must contain only letters, digits, hyphens, and underscores"
  fi

  manifest="${build_dir}/distribution.yaml"
  [ -f "$manifest" ] || error "HERMES_PROFILE_NAME is set but ${manifest} is missing"
  manifest_name="$(sed -n 's/^name:[[:space:]]*//p' "$manifest" | sed -n '1p' | tr -d "\"'" | tr -d '[:space:]')"
  [ "$manifest_name" = "$profile_name" ] || error "HERMES_PROFILE_NAME '${profile_name}' does not match distribution name '${manifest_name}'"

  profile_home="${build_dir}/.hermes/profiles/${profile_name}"
  rm -rf "$profile_home"
  mkdir -p "$profile_home"
  for file in distribution.yaml config.yaml SOUL.md mcp.json; do
    [ -f "${build_dir}/${file}" ] && cp -f "${build_dir}/${file}" "${profile_home}/${file}"
  done

  # Copy only distribution-owned directories. Exclude credential stores and
  # runtime state even if an author accidentally committed them inside a skill.
  local excludes=(
    --exclude=.env --exclude='*/.env' --exclude='**/.env'
    --exclude=.envrc --exclude='*/.envrc' --exclude='**/.envrc'
    --exclude=auth.json --exclude='*/auth.json' --exclude='**/auth.json'
    --exclude='auth.json.*' --exclude='*/auth.json.*' --exclude='**/auth.json.*'
    --exclude='*.env.bak*' --exclude='*/.ssh' --exclude='**/.ssh'
    --exclude='*/.aws' --exclude='**/.aws' --exclude='*/.gnupg' --exclude='**/.gnupg'
    --exclude='*/.kube' --exclude='**/.kube' --exclude='*/.docker' --exclude='**/.docker'
    --exclude='*/.azure' --exclude='**/.azure' --exclude='*/.config/gh' --exclude='**/.config/gh'
    --exclude='*/.config/gcloud' --exclude='**/.config/gcloud'
    --exclude='*/mcp-tokens' --exclude='**/mcp-tokens' --exclude='*/vault' --exclude='**/vault'
    --exclude='*/proxy' --exclude='**/proxy' --exclude='*/chrome-debug' --exclude='**/chrome-debug'
    --exclude='*/honcho.json' --exclude='**/honcho.json' --exclude='*/mem0.json' --exclude='**/mem0.json'
    --exclude='*/teams_pipeline_store.json' --exclude='**/teams_pipeline_store.json'
    --exclude='*/sessions' --exclude='**/sessions' --exclude='*/memories' --exclude='**/memories'
    --exclude='*/logs' --exclude='**/logs' --exclude='*/workspace' --exclude='**/workspace'
    --exclude='*/state.db*' --exclude='**/state.db*' --exclude='*/plans' --exclude='**/plans'
    --exclude='*/home' --exclude='**/home'
  )
  for dir in skills plugins; do
    [ -d "${build_dir}/${dir}" ] || continue
    mkdir -p "${profile_home}/${dir}"
    local child name
    for child in "${build_dir}/${dir}"/*; do
      [ -e "$child" ] || continue
      name="${child##*/}"
      case "$name" in .* ) continue ;; esac
      [ -d "$child" ] || continue
      mkdir -p "${profile_home}/${dir}/${name}"
      tar -C "$child" "${excludes[@]}" -cf - . | tar -C "${profile_home}/${dir}/${name}" -xf -
    done
  done

  # Shipped cron jobs are intentionally not enabled by the buildpack feature.
  status "Staged Hermes profile '${profile_name}' at ${profile_home}"
}

# bp_write_profile_selector BUILD_DIR — select the staged profile at runtime.
bp_write_profile_selector() {
  local build_dir="${1:?usage: bp_write_profile_selector <build_dir>}"
  local profile_name
  profile_name="$(bp_env HERMES_PROFILE_NAME "")"
  [ -n "$profile_name" ] || return 0

  local selector="${build_dir}/.hermes/profiles/${profile_name}/distribution.yaml"
  [ -f "$selector" ] || error "Hermes profile '${profile_name}' was not staged before runtime setup"
  mkdir -p "${build_dir}/.profile.d"
  cp "$BP_DIR/lib/profile-env.sh" "${build_dir}/.profile.d/000_hermes_profile.sh"
}
