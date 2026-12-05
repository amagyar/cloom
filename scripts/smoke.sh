#!/usr/bin/env bash
# Prove the machine end to end, on the GPU: fetch a tiny catalog model (fast when it is
# already installed), serve it through the compose project, wait until it answers, and
# complete one chat request through the LAN proxy.
#
#   scripts/smoke.sh [SOURCE]        default: huggingface:loom-fun/unsloth-Qwen3-0.6B-loom
#
# It restarts the compose project with that one model, so whatever the stack was serving is
# replaced. Needs docker compose and curl. HF_TOKEN, if set, reaches only the fetch step.
#
# Environment
#   COMPOSE        compose command (default: docker compose; podman works too)
#   SMOKE_TIMEOUT  seconds to wait for the model to answer (600)
set -euo pipefail

usage() {
  cat <<'EOF'
smoke.sh: prove the machine end to end, on the GPU

Usage: scripts/smoke.sh [SOURCE]        default: huggingface:loom-fun/unsloth-Qwen3-0.6B-loom

Fetches a tiny catalog model (fast when it is already installed), serves it through the
compose project, waits until it answers, and completes one chat request through the LAN
proxy. It restarts the compose project with that one model, so whatever the stack was
serving is replaced. Needs docker compose and curl. HF_TOKEN, if set, reaches only the
fetch step.

Environment:
  COMPOSE        compose command (default: docker compose; podman works too)
  PRESET         preset to select for SOURCE (default: chat, the preset loom-fun cards
                 tune for Strix Halo; set PRESET= to let the SDK choose)
  SMOKE_TIMEOUT  seconds to wait for the model to answer (600)
  HF_TOKEN       optional; reaches only the fetch step
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac

source_="${1:-huggingface:loom-fun/unsloth-Qwen3-0.6B-loom}"
data_dir="$(sed -n 's/^LOOM_DATA_DIR=//p' .env 2>/dev/null | tail -n 1 || true)"
data_dir="${data_dir:-./data}"
cd "$(dirname "$0")/.."

# shellcheck disable=SC2206  # COMPOSE is a deliberately word-split command
compose=(${COMPOSE:-docker compose})

step() { printf '==> %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }

if [ ! -d "$data_dir" ]; then
  fail "data directory $data_dir does not exist. Create it as your user before anything writes to it: mkdir -p $data_dir"
fi

step "preflight"
# `if !` keeps `set -e` from ending the script here without a word; the preflight's own
# output above says what is wrong.
if ! "${compose[@]}" run --rm --no-deps loom preflight; then
  fail "the preflight did not pass. Fix what it reports above (see docs/host-guidelines.md) and run this again."
fi

step "fetch $source_"
token_args=()
if [ -n "${HF_TOKEN:-}" ]; then
  token_args=(-e HF_TOKEN)
fi
preset_args=()
preset="${PRESET-chat}"
if [ -n "$preset" ]; then
  # A card can ship several presets and then insists that one is named. The SDK's
  # documented shorthand for that (SOURCE:PRESET) corrupts the repository name on
  # SDK 0.2.0 and 0.3.0, so the preset is named with the flag instead.
  preset_args=(--preset "$preset")
fi
# No TTY and no interaction: a script must never wait on a hidden prompt.
set +e
output="$("${compose[@]}" run --rm --no-TTY --no-deps ${token_args[@]+"${token_args[@]}"} loom fetch "$source_" ${preset_args[@]+"${preset_args[@]}"} --no-input 2>&1)"
status=$?
set -e
if [ "$status" -ne 0 ]; then
  printf '%s\n' "$output" | tail -n 15 >&2
  fail "the fetch exited with status $status"
fi
# The fetch step prints how to serve what it installed; the card decides its own id,
# so the install directory is not always the repository name.
package="$(printf '%s\n' "$output" | sed -n 's/^serve it with:  LOOM_PACKAGES=\([^ ]*\) .*/\1/p' | tail -n 1)"
if [ -z "$package" ]; then
  printf '%s\n' "$output" | tail -n 15 >&2
  fail "fetch did not report an installed package"
fi

step "serve $package (this replaces whatever the stack was serving)"
export LOOM_PACKAGES="$package"
"${compose[@]}" up -d --wait

lan_port="$("${compose[@]}" port proxy 8080 | sed 's/.*://' | tr -d '[:space:]')"
base="http://127.0.0.1:$lan_port"
admin_port="$("${compose[@]}" port loom 8080 | sed 's/.*://' | tr -d '[:space:]')"
admin="http://127.0.0.1:$admin_port"

# Model readiness comes from /v1/status on the admin port: per model, loom.registration
# moves registered -> preparing -> ready, or ends in failed. That document exists on every
# SDK release. The /ready route the current documentation describes does not: it is not in
# 0.2.0 or 0.3.0, which answer "unknown service endpoint".
status_url="$admin/v1/status"
registrations=""

# One line per model: its loom.registration. Works on compact or spaced JSON.
registration_states() {
  curl -fsS -m 10 "$status_url" 2>/dev/null \
    | grep -o '"registration"[[:space:]]*:[[:space:]]*"[a-z_]*"' \
    | sed 's/.*"\([a-z_]*\)"$/\1/' || true
}

# Succeeds when at least one model is registered and every one of them reports ready.
all_ready() {
  [ -n "$1" ] || return 1
  ! grep -qvx ready <<<"$1"
}

show_status() {
  printf -- '--- %s ---\n' "$status_url" >&2
  curl -fsS -m 10 "$status_url" 2>/dev/null | head -c 2500 >&2 || true
  printf '\n--- last server log lines ---\n' >&2
  "${compose[@]}" logs --no-log-prefix --tail 20 loom >&2 || true
}

step "wait for the model to be ready ($status_url)"
deadline=$((SECONDS + ${SMOKE_TIMEOUT:-600}))
waited=0
while :; do
  registrations="$(registration_states)"
  if all_ready "$registrations"; then
    break
  fi
  case "$registrations" in
    *failed*) break ;;   # a failed registration does not recover by waiting
  esac
  if [ "$SECONDS" -ge "$deadline" ]; then
    break
  fi
  sleep 2
  waited=$((waited + 2))
  if [ $((waited % 20)) -eq 0 ]; then
    printf '... still waiting (registrations: %s, %ss)\n' "$(printf '%s' "$registrations" | tr '\n' ',' | sed 's/,$//')" "$waited"
  fi
done
if grep -q failed <<<"$registrations"; then
  show_status
  fail "the model's registration failed; its error is in /v1/status above"
fi
if ! all_ready "$registrations"; then
  show_status
  fail "the model did not become ready within ${SMOKE_TIMEOUT:-600}s (registrations: $(printf '%s' "$registrations" | tr '\n' ',' | sed 's/,$//'))"
fi

step "one chat request through the proxy"
model="$(curl -fsS -m 10 "$base/v1/models" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
code="$(curl -sS -m "${SMOKE_TIMEOUT:-600}" -o /tmp/cloom-smoke-reply.json -w '%{http_code}' \
  "$base/v1/chat/completions" -H 'Content-Type: application/json' \
  -d "{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"Say hello in one short sentence.\"}],\"max_tokens\":64}")"
if [ "$code" != "200" ]; then
  cat /tmp/cloom-smoke-reply.json >&2
  fail "the chat request through the proxy returned HTTP $code"
fi
# At least one completion token: robust for thinking models, whose answer may sit in a
# reasoning field rather than in content.
if ! grep -Eq '"completion_tokens"[[:space:]]*:[[:space:]]*[1-9]' /tmp/cloom-smoke-reply.json; then
  cat /tmp/cloom-smoke-reply.json >&2
  fail "the reply contains no completion tokens"
fi
rm -f /tmp/cloom-smoke-reply.json

printf 'PASS  %s answered through the proxy (%s). The stack is still running; stop it with: %s down\n' \
  "$model" "$base" "${compose[*]}"
