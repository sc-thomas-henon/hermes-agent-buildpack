# Hermes Agent Buildpack for Scalingo

Custom [Scalingo](https://scalingo.com) buildpack that deploys
[Hermes Agent](https://github.com/NousResearch/hermes-agent) (Nous Research)
as a web application. Target stack: **scalingo-26** (Ubuntu 26.04 LTS), the
current default stack.

The buildpack follows the classic Scalingo/Heroku buildpack contract described
in [Use a Custom Buildpack](https://doc.scalingo.com/platform/deployment/buildpacks/custom):
`bin/detect`, `bin/compile`, `bin/release`, plus a `.profile.d` script written
into the app at build time.

This buildpack is for the `hermes-agent` Scalingo application (agent/gateway).
For `hermes-agent-dashboard`, use the
[dashboard buildpack](https://github.com/sc-thomas-henon/hermes-agent-dashboard-buildpack).

## Usage

Set `BUILDPACK_URL` on the `hermes-agent` Scalingo application:

```
scalingo --app hermes-agent env-set BUILDPACK_URL=https://github.com/sc-thomas-henon/hermes-agent-buildpack
```

To test a branch instead of the default branch, append `#branch-name` to the
URL. Then push your application as usual.

## Detection

The buildpack applies when the application root contains:

- a `requirements.txt` or `pyproject.toml` mentioning `hermes-agent`
  (e.g. `hermes-agent @ git+https://github.com/NousResearch/hermes-agent.git@v0.23.4`), or
- a `Hermesfile` marker file.

## What the build does

`bin/compile`:

1. Fetches system packages (`ripgrep`, `ffmpeg`, `nodejs`) the Scalingo way:
   `bin/compile` runs as a non-root user, so instead of `apt-get install` it
   downloads the .debs with `apt-get -d` (apt state/cache redirected into the
   build cache) and extracts them with `dpkg -x` into `/app/.apt`, exposed at
   runtime via `.profile.d/000_apt.sh`. Extra packages can be listed in an
   `Aptfile` at the app root (path overridable with `APT_FILE_MANIFEST`).
   `python3.14` itself comes from the scalingo-26 base image.
2. Creates a virtualenv in `/app/.venv` using the stack's Python 3.14
   (on stacks without it, a uv-managed Python 3.14 is installed into the
   build cache as a fallback).
3. Installs `hermes-agent` from a **pinned git tag** (`HERMES_AGENT_VERSION`).
   Upstream only supports source-checkout installs (its `setup.py` refuses to
   build wheels, and PyPI is stale), so the buildpack clones the tag, ships the
   checkout as `/app/hermes-src`, and installs it editable into the venv with
   `uv sync --frozen` against upstream's `uv.lock` (their `[tool.uv]`
   override-dependencies, e.g. Pillow, only apply in that mode). The clone is
   cached in the build cache and only re-fetched when the tag changes.
4. Installs the app's `requirements.txt` if present (`hermes-agent` lines are
   filtered out — the buildpack pins that version).
5. Writes `.profile.d/hermes.sh` which exports:
   - `PATH` with `/app/.venv/bin` first,
   - `HERMES_HOME` (default `/app/.hermes`),
   - `API_SERVER_HOST=0.0.0.0` and `API_SERVER_PORT=$PORT` so the gateway's
     API server listens on the port Scalingo expects.
6. When `HERMES_PROFILE_NAME` is set, clones `HERMES_PROFILE_REPO` at
   `HERMES_PROFILE_REF`, validates the distribution name, and stages the profile
   into `/app/.hermes/profiles/<name>`. A profile selector makes that directory
   the runtime `HERMES_HOME`; credentials and runtime state are not copied.

`bin/release` declares the default process type:

```
web: hermes gateway run --force
```

`--force` matters as soon as a profile is staged. With `HERMES_PROFILE_NAME`
set, `.profile.d/000_hermes_profile.sh` points `HERMES_HOME` at
`/app/.hermes/profiles/<name>`, i.e. a *named* profile home. Hermes serves every
named profile from the single host gateway launched from the default profile, so
`hermes gateway run` refuses to start a gateway of its own there — even with no
host gateway running — and exits with code 78, which Scalingo reports as a
`crashed-error` at boot. `--force` is Hermes' documented escape hatch for
exactly this case: it starts the foreground gateway without asking the host
process, which is what a one-profile container needs.

The flag is harmless without a profile: a container runs a single gateway
process, so there is no host gateway to attach to or to double-bind.

Provide your own `Procfile` in the app to override it.

## Profile boot hooks

A distribution may ship a `.profile.d/` directory next to `distribution.yaml`.
`bp_write_profile_selector` stages every file in it into the app's `.profile.d/`,
numbered from `010` upwards, after the buildpack's own `000_hermes_profile.sh`:

```
<distribution>/.profile.d/restore-thing.sh
        ↓ at build time
.profile.d/010_00-hermes_profile.sh   # the buildpack's selector, always first
.profile.d/011_restore-thing.sh       # each distribution hook, numbered in order
```

The ordering guarantee matters: a hook runs *after* `HERMES_HOME` is exported, so
it can write into the profile home. The prefix also stops a distribution from
shadowing `000_hermes_profile.sh`. Hooks are sourced by the stack image, not
executed, so they must `export` rather than `exec`; they are installed `0644`.

This exists for state that cannot live in the image: an OAuth token or a
generated config that has to be rebuilt from a platform variable at each
container start, because `my-hermes` has no persistent volume and /app comes
from the image.

## Local patches

Fixes that are not yet in the pinned upstream tag are carried as patch files
under `patches/`. `bp_install_hermes` applies every `patches/*.patch` to the
freshly cloned checkout with `git apply -p1` on each build (see
`bp_apply_patches` in `lib/python.sh`). Because they are re-applied on every
build, bumping `HERMES_AGENT_VERSION` past one of these fixes makes the build
fail loudly instead of silently shipping an unpatched tree — delete the
corresponding patch when that happens.

Currently carried:

- `0001-pm-extra-provisions-tool-closure.patch` — `hermes pm install --extra X`
  publishes the managed tool closure (`ffmpeg`, `pnpm`, `ripgrep`, …) when it is
  missing, instead of aborting with `tools not on PATH before venv sync` on a
  partially bootstrapped tree, which left the extra uninstalled.
- `0002-plugin-oauth-device-code.patch` — `hermes auth add <plugin>:<id>` can
  sign in through an RFC 8628 device code. A plugin's `oauth:` entry accepts an
  optional `device_authorization_url`; when it is set, sign-in prints a
  verification URL and a user code and polls the token endpoint, instead of
  binding a loopback redirect on `127.0.0.1`. That redirect is the only flow
  Hermes offered, and it cannot complete on this app: the container publishes no
  port for it and Hermes refuses to start an OAuth sign-in from the gateway or
  cron. Entries without the new key keep the loopback flow unchanged.

### Signing in to a plugin's OAuth client on Scalingo

`HERMES_HOME` is `/app/.hermes` and the profile's `auth.json` lives there, so a
grant written once survives a redeploy. Signing in still needs a terminal
attached to the container, because the flow is interactive:

```bash
scalingo --app hermes-agent run bash      # or a one-off container
hermes auth add calendar-agenda:google    # prints a URL + code; approve from any device
hermes auth status calendar-agenda:google # must report a live grant
```

With the `0002` patch above and a `device_authorization_url` in the plugin's
manifest, that step needs no SSH tunnel and no reachable port: the code is
approved from a browser or phone anywhere. Without it, the loopback flow needs a
tunnel to the container's `127.0.0.1`, which Scalingo does not expose.

## Configuration variables

| Variable | Default | Description |
| --- | --- | --- |
| `HERMES_AGENT_VERSION` | `v0.23.4` (see `conf/versions.sh`) | Git tag of NousResearch/hermes-agent to install |
| `HERMES_PROFILE_NAME` | unset | Profile name; when set, the buildpack fetches the named distribution and activates its profile home |
| `HERMES_PROFILE_REPO` | unset | GitHub HTTPS URL or local Git path containing the profile distribution; required with `HERMES_PROFILE_NAME` |
| `HERMES_PROFILE_REF` | `main` | Branch or tag to fetch from `HERMES_PROFILE_REPO` |
| `HERMES_PROFILE_GITHUB_TOKEN` | unset | Read-only GitHub token for private profile repos; set as a secret app variable, used only during build, then unset before the app starts |
| `APT_FILE_MANIFEST` | `<app>/Aptfile` | Extra apt packages file |
| `BUILDPACK_DEBUG` | unset | Set to any value for `set -x` in compile |
| `HERMES_UV_EXTRAS` | unset | Space-separated uv extras installed from upstream's `uv.lock` at compile time (e.g. `messaging edge-tts` for Telegram/Discord bots + voice, `voice` for local faster-whisper STT) |
| `HERMES_STT_PROVIDER` | unset | Baked into `/app/.hermes/config.yaml` as `stt.provider` (`local` \| `groq` \| `openai` \| …) |
| `HERMES_STT_LANGUAGE` | unset | Baked as `stt.language` (e.g. `fr`) |
| `HERMES_TTS_PROVIDER` | unset | Baked as `tts.provider` (`edge` \| `elevenlabs` \| `openai` \| …) |
| `HERMES_TTS_VOICE` | unset | Baked as `tts.edge.voice` (e.g. `fr-FR-DeniseNeural`) |
| `HERMES_VOICE_AUTO_TTS` / `HERMES_VOICE_AUTO_TTS_MODE` | unset | Baked as `voice.auto_tts` / `voice.auto_tts_mode` (gateway voice replies) |
| `HERMES_CONFIG_YAML` | unset | Optional complete Hermes config supplied as a secret app variable. Written at each container boot to `$HERMES_HOME/config.yaml` (mode 0600); never baked into the image |
| `HERMES_PLUGIN_LIST` | unset | Space-separated **plugin catalog** names installed at compile time with `hermes plugins install <name> --yes-deps --no-enable` (e.g. `calendar-agenda`). Hermes checks out the entry's reviewed 40-character SHA into the staged profile home; nothing is vendored in the profile repository |
| `HERMES_PLUGINS_INSTALL` | `on` | Set to `off` to skip `HERMES_PLUGIN_LIST` entirely (e.g. a build with no network) |

When `HERMES_PROFILE_NAME` is set, the buildpack clones the repository named by
`HERMES_PROFILE_REPO` at `HERMES_PROFILE_REF` and requires the manifest's
`name` to match. It stages `distribution.yaml`, `config.yaml`, `SOUL.md`,
`mcp.json`, `skills/`, and `plugins/` into the profile home. Cron jobs are not
staged. For a private GitHub repository, set `HERMES_PROFILE_GITHUB_TOKEN` as a
Scalingo secret with read-only contents access. The build uses a temporary
askpass helper; the token is not embedded in the clone URL, written to the
image, or left in the runtime environment. The app does not need GitHub access
once the build is complete.

### Plugins come from the catalog, not from the profile

`HERMES_PLUGIN_LIST` installs Hermes plugins the official way at compile time:
`hermes plugins install <name> --yes-deps --no-enable`. The plugin catalog pins
each entry to a reviewed 40-character commit and Hermes records that provenance,
so a build ships exactly the code that was reviewed. This buildpack therefore
never vendors plugin code into the image or into the profile repository: a
vendored copy drifts from the reviewed pin silently, and `hermes plugins update`
would overwrite the local changes without warning.

Because the install runs during `bin/compile` (after the profile is staged), the
plugin lives in the image: the container boots without reaching GitHub, and a
restart costs nothing. Installation is not the same as activation — enable the
plugin in the profile's `config.yaml` (`plugins.enabled`) or it sits on disk
unused.

A plugin that cannot be installed **fails the build**. An image silently missing
a requested plugin would answer "tool not found" long after anyone remembers the
build log. Set `HERMES_PLUGINS_INSTALL=off` to skip the step.

The dashboard buildpack carries the same step (`HERMES_PLUGIN_LIST`), so both
apps install the same pinned plugins.

`HERMES_CONFIG_YAML`, when present, is written after the staged files at each
container boot and therefore overrides that profile's `config.yaml`. Leave it
unset when the repository's `config.yaml` should be authoritative.

# The dashboard buildpack owns the UI app; this gateway buildpack only ships
# the Hermes runtime and does not bake the dashboard's selected config into it.
The runtime config secret is still supported on this gateway buildpack: if you
set it on this app, the startup profile writes it to `$HERMES_HOME/config.yaml`.
For your current setup, the model/Live plugin/UI options should be owned by the
`hermes-agent-dashboard` app's `HERMES_CONFIG_YAML`, since that is the app
running the dashboard process.
## Voice (Discord voice channels, Telegram/Discord voice notes)

`libopus0` is installed for the Discord Opus codec and `ffmpeg` for audio
conversion. To run a Discord bot with voice channels on the `hermes gateway run`
app:

1. Create a bot at <https://discord.com/developers/applications> (Bot → token),
   enable the **Presence, Server Members and Message Content** privileged intents,
   and invite it with the OAuth2 URL generated with scopes `bot applications.commands`
   and permissions `309240908864` (text + Connect/Speak).
2. Set app env vars: `DISCORD_BOT_TOKEN`, `DISCORD_ALLOWED_USERS=<your numeric
   user id>` (Developer Mode → right-click your name → Copy ID), plus
   `HERMES_UV_EXTRAS="messaging edge-tts"` (rebuild needed — extras are compile-time).
3. STT: `GROQ_API_KEY` + `HERMES_STT_PROVIDER=groq` (fast, free tier), or add
   `voice` to `HERMES_UV_EXTRAS` for local faster-whisper (no key, downloads the
   model from Hugging Face on first use). TTS: `edge` (default, free) or
   `ELEVENLABS_API_KEY` + `HERMES_TTS_PROVIDER=elevenlabs`.
4. Redeploy, join a voice channel in Discord and send `/voice join` in a text
   channel (DMs need no mention; server channels require @bot by default).

Note: the Hermes source checkout (~330 MB) is shipped inside the app
(`/app/hermes-src`) because upstream does not publish installable wheels.

## Enabling the HTTP API on Scalingo (via environment variables)

No `config.yaml` is needed: Hermes enables the `api_server` platform from the
environment alone (`gateway/config_env.py` in hermes-agent). Set these as
Scalingo config vars on the app (`scalingo env-set` or `POST /v1/apps/:app/variables`):

| Variable | Example | Effect |
| --- | --- | --- |
| `API_SERVER_KEY` | `scalingo env-set API_SERVER_KEY=$(openssl rand -hex 16)` | Enables the API server (key must be ≥ 16 chars) and is the Bearer token |
| `API_SERVER_HOST` | `0.0.0.0` | Bind address (buildpack default) |
| `API_SERVER_PORT` | `$PORT` | Bind port (buildpack maps Scalingo's `$PORT` by default) |
| `API_SERVER_CORS_ORIGINS` | `https://example.com` | Optional CORS origins (CSV) |
| `API_SERVER_MODEL_NAME` | `hermes-agent` | Optional model name override |

The buildpack's `.profile.d/hermes.sh` provides the `0.0.0.0` / `$PORT`
defaults, and app config vars override them. The API is then reachable on the
application URL: `GET /v1/models`, `POST /v1/chat/completions`, … with
`Authorization: Bearer $API_SERVER_KEY`. A plain `config.yaml` in
`$HERMES_HOME` still works too and is merged underneath the env overrides.

Provider API keys set as app config vars (any `*_API_KEY`, e.g.
`OPENROUTER_API_KEY`) are bridged at container boot into `$HERMES_HOME/.env`
(mode 0600) by `.profile.d/hermes.sh`: the gateway resolves provider
credentials through the profile secret scope (`<home>/.env`) and, under
multiplexing, a scope miss never falls back to `os.environ` — the env var
alone would stay invisible to the model runtime.

## Deploying an app with this buildpack

- Set `BUILDPACK_URL` on the Scalingo app (optionally `#branch` to pin a
  branch). With the Scalingo API, archive deploys (`POST /v1/sources`, PUT the
  tar.gz, then `POST /v1/apps/:app/deployments` with `source_url`) require the
  tar to contain a **single top-level folder** with the app files inside.
- The gateway's HTTP platforms (`api_server`, webhooks) need `aiohttp`, which
  upstream only ships in opt-in extras; the buildpack installs the pinned
  version (`HERMES_EXTRA_PACKAGES` in `conf/versions.sh`).

## Local testing

Run the buildpack scripts in the same image Scalingo uses:

```
docker run --pull always --rm -it --env STACK=scalingo-26 \
  --volume /path/to/hermes-agent-buildpack:/buildpack \
  --volume /path/to/application:/build \
  scalingo/scalingo-26:latest bash

mkdir -p /tmp/cache /tmp/env
/buildpack/bin/detect /build
/buildpack/bin/compile /build /tmp/cache /tmp/env
/buildpack/bin/release /build
```

Or use the test harness (syntax + detect + release; `--compile` adds the full
build, needs root and network):

```
./test/run.sh           # fast checks
./test/run.sh --compile # full compile against test/fixture-app
```
