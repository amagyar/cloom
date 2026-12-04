#!/usr/bin/env bash
# cloom-runner entrypoint.
#
# serve arguments are applied in this order, and loom-serve keeps the last occurrence of a
# scalar flag: the package's own serve block (llm_config.json "serve".args), LOOM_SERVE_ARGS,
# then the arguments given after "--". The runner's defaults apply only where none is given.
set -euo pipefail

LOOM_DATA_DIR="${LOOM_DATA_DIR:-/data}"
LOOM_MODELS_DIR="$LOOM_DATA_DIR/models"

say() { printf '%s\n' "$*"; }
ok() { printf 'ok    %s\n' "$*"; }
info() { printf 'info  %s\n' "$*"; }
warn() { printf 'warn  %s\n' "$*" >&2; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
cloom-runner: fetch and serve Loom model packages

Usage: cloom-runner COMMAND

  preflight [--device=URI]   check the data directory, GPU discovery and access, host facts
  fetch SOURCE [...]         install a Loom package into $LOOM_DATA_DIR/models (arguments go to loom-fetch)
  serve [PKG...] [-- ARGS]   run loom-serve; PKG is a directory under models/
  version                    print the installed hrx-loom version

Environment:
  LOOM_DATA_DIR            default /data. Must exist and be writable by this user.
  LOOM_DATA_HOST           the same directory as the host sees it, for messages.
  LOOM_PACKAGES            space-separated package directories to serve.
  LOOM_SERVE_ARGS          extra loom-serve arguments, passed through verbatim.
  LOOM_LISTEN              default listener, 0.0.0.0:8080 (used when no --listen is given).
  LOOM_COMPLETION_SPIN_NS  active-wait budget of the default device URI (4294967295).
  LOOM_PREFLIGHT_TIMEOUT   seconds to wait for the preflight's empty server (60).
EOF
}

# ---------------------------------------------------------------- environment

host_dir() { printf '%s' "${LOOM_DATA_HOST:-$LOOM_DATA_DIR}"; }

check_data_dir() {
  if [ ! -d "$LOOM_DATA_DIR" ]; then
    fail "data directory $LOOM_DATA_DIR does not exist. Create it on the host as the user who runs the containers (a container runtime would create a missing one owned by root): mkdir -p $(host_dir)"
  fi
  if [ ! -w "$LOOM_DATA_DIR" ]; then
    fail "data directory $LOOM_DATA_DIR ($(host_dir) on the host) is not writable by uid $(id -u), gid $(id -g). Create it as that user, or fix its owner: chown -R $(id -u):$(id -g) $(host_dir). In compose, set LOOM_UID and LOOM_GID to the directory's owner."
  fi
  if ! mountpoint -q "$LOOM_DATA_DIR"; then
    warn "$LOOM_DATA_DIR is not a mounted volume; everything written there disappears with the container. Bind-mount a host directory (compose: LOOM_DATA_DIR)."
  fi
  mkdir -p "$LOOM_MODELS_DIR"
}

ensure_home() {
  # A numeric uid (compose passes the host user's) has no passwd entry: give the SDK a
  # writable HOME so its caches land in the data directory, not in an unwritable /home/loom.
  if [ -z "${HOME:-}" ] || [ ! -w "$HOME" ]; then
    HOME="$LOOM_DATA_DIR/home"
    export HOME
  fi
  mkdir -p "$HOME"
  # The Hugging Face cache sits beside models/ on the same filesystem, so loom-fetch can
  # share weight files between the cache and installations.
  HF_HOME="${HF_HOME:-$LOOM_DATA_DIR/hf-cache}"
  export HF_HOME
  mkdir -p "$HF_HOME"
}

gib() { awk -v b="$1" 'BEGIN{printf "%.1f", b / 1073741824}'; }

# The compose project asks for unlimited locked memory. A rootless runtime cannot grant it
# and silently keeps the user's own limit, which breaks the 0.2.0 weight loader.
locked_memory_fact() {
  local hard sdk oldest_fixed="0.3.0"
  hard="$(ulimit -Hl)"
  if [ "$hard" = "unlimited" ]; then
    ok "locked memory (memlock): unlimited"
    return 0
  fi
  sdk="${LOOM_SDK_VERSION:-0}"
  if [ "$(printf '%s\n%s\n' "$sdk" "$oldest_fixed" | sort -V | head -n 1)" = "$sdk" ] && [ "$sdk" != "$oldest_fixed" ]; then
    warn "locked memory (memlock): $hard KiB, not unlimited. hrx-loom $sdk fails to load weights under the stock limit (hrx-system #3332). The compose project asks for unlimited locked memory, but a rootless runtime cannot grant it: use a rootful Docker or Podman."
    return 1
  fi
  info "locked memory (memlock): $hard KiB. The compose project asks for unlimited; a rootless runtime keeps the user's own limit."
  return 0
}

# Loom places GPU staging memory on a NUMA node with set_mempolicy(2). Docker's default
# syscall filter refuses that call unless the container has CAP_SYS_NICE, and the refusal
# only shows on the first request, as PERMISSION_DENIED [memory_create]. An empty server
# never allocates staging memory, so test the call itself, before anyone waits on a download.
numa_placement_probe() {
  # glibc has no wrapper for set_mempolicy(2) (that is libnuma's job), so, like Loom itself,
  # go through syscall(2). MPOL_DEFAULT with no mask is a valid no-op policy that only
  # tests whether the call is permitted.
  python - <<'PY'
import ctypes
import platform
import sys

SYSCALL_NUMBERS = {"x86_64": 238, "aarch64": 237}  # SYS_set_mempolicy
try:
    number = SYSCALL_NUMBERS[platform.machine()]
except KeyError:
    sys.exit(f"no syscall number for {platform.machine()}")
libc = ctypes.CDLL(None, use_errno=True)
libc.syscall.restype = ctypes.c_long
ctypes.set_errno(0)
MPOL_DEFAULT = 0
rc = libc.syscall(ctypes.c_long(number), ctypes.c_int(MPOL_DEFAULT), ctypes.c_void_p(None), ctypes.c_ulong(0))
if rc == 0:
    print("allowed")
elif ctypes.get_errno() == 1:
    print("refused with EPERM")
else:
    print(f"refused with errno {ctypes.get_errno()}")
PY
}

numa_placement_fact() {
  local result status=0
  result="$(numa_placement_probe)" || status=$?
  if [ "$status" -ne 0 ] || [ -z "$result" ]; then
    warn "NUMA memory placement (set_mempolicy) could not be tested ($result). It is needed to load weights on the GPU."
    return 1
  fi
  case "$result" in
    allowed)
      ok "NUMA memory placement (set_mempolicy): allowed"
      return 0
      ;;
    "refused with EPERM")
      warn "NUMA memory placement (set_mempolicy) is refused with EPERM. Loom places its GPU staging memory through this call, so the first request would fail with PERMISSION_DENIED [memory_create]. The container needs the SYS_NICE capability (compose: cap_add: SYS_NICE)."
      return 1
      ;;
    *)
      warn "NUMA memory placement (set_mempolicy): $result. It is needed to load weights on the GPU."
      return 1
      ;;
  esac
}

# ---------------------------------------------------------------------- fetch

# After a failed fetch without a named preset, say what to type. The SDK's own message
# ("preset: select explicitly") does not, and the obvious shorthand, SOURCE:PRESET,
# corrupts the repository name on SDK 0.2.0 and 0.3.0.
fetch_hint() {
  case " $* " in
    *" --preset "*|*" --list "*|*" --dry-run "*) return 0 ;;
  esac
  say "hint: a card can ship several presets, and then one must be named. For loom-fun cards on Strix Halo that is usually chat:" >&2
  say "  fetch $1 --preset chat" >&2
  say "  fetch $1 --list        shows the presets a card offers" >&2
}

cmd_fetch() {
  if [ $# -eq 0 ] || [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
    usage
    if [ $# -eq 0 ]; then
      fail "fetch needs a source, for example: fetch huggingface:loom-fun/unsloth-Qwen3-0.6B-loom --preset chat"
    fi
    return 0
  fi
  local card package status
  check_data_dir
  ensure_home
  # loom-fetch installs to ./<model id> relative to the working directory unless --output
  # is given, so packages land under models/ with their namespace preserved.
  cd "$LOOM_MODELS_DIR"
  # It prints the installed card path on stdout and its progress on stderr.
  card="$(loom-fetch "$@")" && status=0 || status=$?
  if [ "$status" -ne 0 ]; then
    fetch_hint "$@"
    exit "$status"
  fi
  case "$card" in
    */model.json)
      # The card decides its own id, so the install directory is not always the repo name.
      # LOOM_PACKAGES takes paths relative to models/.
      package="${card%/model.json}"
      say "serve it with:  LOOM_PACKAGES=${package#"$LOOM_MODELS_DIR"/} ${LOOM_SERVE_HINT:-docker compose up -d}" >&2
      ;;
  esac
}

# ---------------------------------------------------------------------- serve

# Arguments a package declares for itself (loom-fun cards ship them in llm_config.json).
card_args() {
  python - "$@" <<'PY'
import json, os, sys

for package in sys.argv[1:]:
    path = os.path.join(package, "llm_config.json")
    if not os.path.isfile(path):
        continue
    with open(path, encoding="utf-8") as f:
        serve = json.load(f).get("serve") or {}
    for arg in serve.get("args") or []:
        print(arg)
PY
}

cmd_serve() {
  local packages=() extra=() card=() args=()
  local p a device_given=0 listen_given=0
  if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
    usage
    return 0
  fi
  # shellcheck disable=SC2206  # LOOM_PACKAGES is a deliberately word-split list
  for p in ${LOOM_PACKAGES:-}; do packages+=("$p"); done
  while [ $# -gt 0 ]; do
    case "$1" in
      --) shift; break ;;
      -*) fail "unknown option '$1'. Packages come first, loom-serve arguments after '--'." ;;
      *) packages+=("$1"); shift ;;
    esac
  done
  extra=("$@")
  # shellcheck disable=SC2206  # LOOM_SERVE_ARGS is a deliberately word-split list
  for a in ${LOOM_SERVE_ARGS:-}; do extra+=("$a"); done

  check_data_dir
  ensure_home
  cd "$LOOM_MODELS_DIR"

  if [ ${#packages[@]} -gt 0 ]; then
    while IFS= read -r a; do
      if [ -n "$a" ]; then card+=("$a"); fi
    done < <(card_args "${packages[@]}")
  fi
  args=("${card[@]}" "${extra[@]}")
  for a in "${args[@]}"; do
    case "$a" in
      --device|--device=*) device_given=1 ;;
      --listen|--listen=*) listen_given=1 ;;
    esac
  done
  [ "$listen_given" = 1 ] || args+=(--listen="${LOOM_LISTEN:-0.0.0.0:8080}")
  # The active completion wait: loom-fun's own serve commands use it, and upstream measured
  # parked waiting 10-45% slower on Strix Halo firmware that keys memory clocks to CPU activity.
  [ "$device_given" = 1 ] || args+=(--device="amdgpu://?completion_spin_ns=${LOOM_COMPLETION_SPIN_NS:-4294967295}")
  for p in "${packages[@]}"; do args+=(--model="$p"); done

  say "loom-serve ${args[*]}" >&2
  # exec, so loom-serve is PID 1 and receives SIGTERM itself: it stops admission and lets
  # accepted requests finish. A shell in front of it would swallow the signal.
  exec loom-serve "${args[@]}"
}

# ------------------------------------------------------------------ preflight

check_device_nodes() {
  local node rc=0 any=0
  node=/dev/kfd
  if [ ! -e "$node" ]; then
    warn "$node is missing from the container. Pass it: --device $node (compose does, unless the cpu override is used)."
    rc=1
  elif [ ! -r "$node" ] || [ ! -w "$node" ]; then
    warn "$node is not readable and writable by uid $(id -u). Add the host's render and video groups (compose: LOOM_RENDER_GID, LOOM_VIDEO_GID)."
    rc=1
  fi
  for node in /dev/dri/renderD*; do
    [ -e "$node" ] || continue
    any=1
    if [ ! -r "$node" ] || [ ! -w "$node" ]; then
      warn "$node is not readable and writable by uid $(id -u). Add the host's render and video groups (compose: LOOM_RENDER_GID, LOOM_VIDEO_GID)."
      rc=1
    fi
  done
  if [ "$any" = 0 ]; then
    warn "no /dev/dri/renderD* node in the container. Pass it: --device /dev/dri (compose does, unless the cpu override is used)."
    rc=1
  fi
  return "$rc"
}

# Starts an empty server and waits for its ready record: the SDK's own test that a device
# can be opened, as opposed to merely listed.
empty_server_check() {
  local device="$1" log pid ready=0
  log="$(mktemp)"
  loom-serve "--device=$device" "--listen=127.0.0.1:${LOOM_PREFLIGHT_PORT:-18080}" >"$log" 2>&1 &
  pid=$!
  for _ in $(seq 1 "${LOOM_PREFLIGHT_TIMEOUT:-60}"); do
    if grep -q '"event":"ready"' "$log"; then
      ready=1
      break
    fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  if [ "$ready" = 1 ]; then
    rm -f "$log"
    return 0
  fi
  warn "an empty loom-serve on device $device did not reach ready. Last lines of its log:"
  tail -n 15 "$log" | sed 's/^/  /' >&2
  rm -f "$log"
  warn "likely fixes: pass the GPU device nodes (--device /dev/kfd --device /dev/dri), add the host's render and video groups, allow unlimited locked memory; on a machine without an AMD GPU, run: preflight --device=task"
  return 1
}

host_facts() {
  local kernel min="6.18.4" pages bytes="" gt b
  kernel="$(uname -r)"
  if [ "$(printf '%s\n%s\n' "$min" "$kernel" | sort -V | head -n 1)" = "$min" ]; then
    ok "kernel $kernel (AMD requires $min or newer for Ryzen AI Max, gfx1151)"
  else
    warn "kernel $kernel is older than $min, which AMD requires for Ryzen AI Max (gfx1151); GPU queue creation and memory checks may misbehave"
  fi

  # The GPU-usable memory ceiling: the TTM pages limit, or what the device reports as GTT.
  if [ -r /sys/module/ttm/parameters/pages_limit ]; then
    read -r pages < /sys/module/ttm/parameters/pages_limit
    bytes="$((pages * 4096))"
  fi
  for gt in /sys/class/drm/card*/device/mem_info_gtt_total; do
    [ -r "$gt" ] || continue
    read -r b < "$gt"
    [ -n "${b:-}" ] || continue
    bytes="$b"
    break
  done
  if [ -n "$bytes" ]; then
    ok "GPU-usable memory (GTT): $(gib "$bytes") GiB"
  else
    info "GPU-usable memory (GTT): unavailable (no TTM module or AMD GPU visible in this container)"
  fi

  awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {printf "info  RAM: total %.1f GiB, available %.1f GiB\n", t / 1048576, a / 1048576}' /proc/meminfo
}

cmd_preflight() {
  local device="amdgpu" rc=0 drivers devices
  case "${1:-}" in
    "") ;;
    --device=*) device="${1#--device=}" ;;
    *) usage >&2; fail "usage: preflight [--device=URI]" ;;
  esac

  say "== cloom-runner preflight: hrx-loom ${LOOM_SDK_VERSION:-unknown} =="
  check_data_dir
  ensure_home

  say "-- discovery (lists what the host exposes; says nothing about access)"
  drivers="$(loom-run --list_drivers 2>&1 | sed -n 's/^[[:space:]]*\([a-z][a-z0-9]*\):.*/\1/p' | tr '\n' ' ')"
  say "drivers compiled into this SDK: ${drivers% }"
  devices="$(loom-run --list_devices=amdgpu 2>&1 || true)"
  if [ -n "$devices" ]; then
    say "$devices" | sed 's/^/  /'
  else
    say "  no AMD GPU is visible in this container"
  fi

  say "-- access (device $device)"
  case "$device" in
    amdgpu*) check_device_nodes || rc=1 ;;
  esac
  if [ "$rc" = 0 ]; then
    if empty_server_check "$device"; then
      ok "device $device opened: an empty server reached ready"
    else
      rc=1
    fi
  fi

  say "-- run recipe (what this container was granted)"
  locked_memory_fact || rc=1
  numa_placement_fact || rc=1

  say "-- host facts (read-only: the image cannot change them)"
  host_facts

  if [ "$rc" = 0 ]; then
    ok "preflight passed"
  else
    fail "preflight failed"
  fi
}

# ---------------------------------------------------------------------- main

if [ $# -eq 0 ]; then
  cmd=serve
else
  cmd="$1"
  shift
fi

case "$cmd" in
  help|--help|-h) usage ;;
  version) python -c 'import importlib.metadata as m; print(m.version("hrx-loom"))' ;;
  preflight) cmd_preflight "$@" ;;
  fetch) cmd_fetch "$@" ;;
  serve) cmd_serve "$@" ;;
  *)
    usage >&2
    fail "unknown command: $cmd"
    ;;
esac
