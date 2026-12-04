# Design

## Context

Greenfield repo: no code exists yet. The host is the homelab Strix Halo box: AMD Ryzen AI Max+ 395 (gfx1151), 128 GB, Fedora 45 (kernel 7.2, glibc 2.44) with Docker. The Loom SDK (`hrx-loom`) is an x86-64 manylinux wheel needing glibc 2.39+ and Python 3.12+, with no ROCm dependency: it reaches the GPU through the kernel's KFD/DRM interfaces. See proposal.md for why this is a container at all.

The project is open source on GitHub. The owner develops from a machine with no Docker and no GPU, does not want CI to reach the homelab, and tests GPU behavior by hand on the box. So CI runs only on GitHub-hosted x86_64 runners without a GPU, images are published to Docker Hub, and the project never configures the host: it documents guidelines (decision D10).

Constraints that shape everything below: `loom-serve` has no authentication or TLS; its registration API executes trusted source; the GPU and its memory are system RAM shared with the host; the published model cards assume SDK 0.2.0 while 0.3.0 is the newest release.

## Goals / Non-Goals

**Goals:**

- One command each to run the preflight, fetch a model, and start the server plus proxy.
- Everything that can be verified without a GPU is verified by CI on every change; GPU-dependent behavior has a short manual acceptance checklist.
- The image is reusable as the workbench base: SDK at a stable path, run recipe usable by another image.
- Both SDK tags (0.2.0, 0.3.0) build from one Dockerfile and are pullable from Docker Hub.

**Non-Goals (design level):**

- No host configuration: BIOS, kernel, TTM, SELinux and firewall settings are the operator's; the project only documents how to check them.
- No self-hosted runners and no GPU jobs in CI.
- No authentication or TLS at the proxy; the LAN is trusted (decision recorded in the proposal).
- No multi-runtime support: Docker first. Podman differences are mentioned in the host guidelines where known.
- No orchestration beyond what `loom-serve` does itself (models are registered and scheduled by the server).

## Decisions

### D1: Base image and Python
Ubuntu 24.04 with the distribution's Python 3.12, installed via apt. This is the SDK's documented baseline ("Ubuntu 24.04 with its standard libstdc++6 satisfies this"), it satisfies the manylinux_2_39 wheel, and every upstream report of `loom-serve` in a container used an Ubuntu userland. Alternatives: `python:3.12-slim-trixie` (Debian 13, glibc 2.41) would work and is slightly smaller, but is unexercised upstream; a Fedora 45 base couples us to the newest host toolchain (glibc 2.44) for no benefit, and `python:3.12-slim-bookworm` (glibc 2.36) fails the wheel's requirement outright.

### D2: Image layout and user
The SDK lives in a virtual environment at a fixed path `/opt/loom/.venv`, added to PATH by the entrypoint, identical across SDK versions (spec: runner-image). The server runs as a non-root user `loom`, with `render` and `video` as supplemental groups; at run time the compose project overrides the process uid/gid with the host user's, so it can write the data directory without any chown. The entrypoint is one wrapper script with subcommands: `preflight`, `fetch`, `serve`. A numeric uid has no passwd entry, so the wrapper gives the process a writable `HOME` inside the data directory.

### D3: Networking
A private Docker bridge network for the deployment. The server binds all interfaces of that internal network only (`--listen=0.0.0.0:8080`), so it is reachable from the proxy and nowhere else. The proxy container publishes the single LAN port (`0.0.0.0:${LOOM_LAN_PORT:-8080}`) and forwards to the server by container name. The server additionally publishes a host-loopback-only port (`127.0.0.1:${LOOM_ADMIN_PORT:-8170}:8080`) so the box itself keeps full administrative access; the LAN cannot reach it. Alternatives rejected: host networking (as used in loom-fun's CI for its own convenience) mixes container and host port space, forces the proxy onto the host, and would need a firewall rule on Fedora; a unix-socket listener adds plumbing without adding anything over the internal network plus proxy.

### D4: The proxy
Caddy from the official image, configured by a Caddyfile bind-mounted read-only; route changes need no image rebuild (spec: lan-exposure). Default allowlist: `/v1/chat/completions`, `/v1/models` (GET), `/v1/embeddings`, `/v1/audio/*`, `/v1/images/*`, and the read-only health endpoints (`/healthz`, `/readyz`). Everything else is rejected, notably `/v1/models/register|unregister|drain|undrain|activate|deactivate|pin|unpin`, `/v1/models/variants*`, `/v1/pools/*`, `/v1/devices/*`, `/v1/status`, `/logz` and `/dashboard/*`. The dashboard and observation streams can be re-enabled for LAN use with a one-line route addition; Caddy handles their WebSocket/SSE upgrades if that line is added. Alternative: nginx, equally suitable, slightly more configuration; Caddy chosen for the shorter file.

### D5: Serve defaults for Strix Halo
Where the caller passes no device flags, the runner defaults to `--device=amdgpu://?completion_spin_ns=4294967295`: the active completion wait. Upstream measured 10-45% slower serving without it on Strix Halo firmware that keys memory-fabric clocks to CPU activity, and the loom-fun cards' own serve commands use it. The spin occupies one CPU core while GPU work is in flight, which the recipe must not starve (no CPU quota; and no cpuset that excludes NUMA node 0, whose absence breaks device creation with an affinity error). A caller-supplied `--device` replaces the default outright, which is how the CPU end-to-end test in CI selects the CPU device. Pool backing and memory flags are not defaulted by the runner: a card that declares how it must be served (its `serve` block or Quick start) passes through verbatim (spec: model-serve), and cards without such flags are served with the SDK's own defaults.

### D6: Storage layout
The data directory defaults to `./data`, relative to the compose file, overridable with `LOOM_DATA_DIR`. It is owned by the user who cloned the repo, so creating it needs no root, and it is git-ignored. It contains `models/` and `hf-cache/` on the same filesystem so `loom-fetch` can hardlink shared weights between cache and installations (spec: model-fetch). Because Docker creates a missing bind-mount source owned by root, the preflight refuses to start when the data directory is missing or not writable by the container user (spec: model-fetch). Fetch runs as a one-off container: `docker compose run --rm loom fetch <source>` with `HF_TOKEN` provided for that invocation only; the long-running server gets no token. The default materialization is the SDK's `auto` (shares weights); `--materialize=copy` stays available as a flag for a portable, cache-independent installation. The wrapper points `HF_HOME` at `hf-cache/` and, for a numeric uid, `HOME` at `home/` inside the data directory, so the SDK's own caches stay on the volume. A card decides its own model id, so the install directory is not always the repository name: the fetch step prints the `LOOM_PACKAGES=` value that serves what it installed. A `.dockerignore` keeps the data directory out of the image build context. Alternative rejected: `/srv/loom`, which is root-owned on Fedora and would make a `sudo mkdir` part of setup.

### D7: Preflight and smoke
Preflight (`docker compose run --rm loom preflight`) checks the data directory, then prints: the SDK version and tag, `loom-run --list_drivers`, `--list_devices=amdgpu` (discovery), then starts an empty server on the GPU and waits for its `ready` record (access), then reports what the container was granted (the locked-memory limit: unlimited as the compose project asks, or the user's own limit under a rootless runtime, which breaks the 0.2.0 weight loader), then prints host facts: `uname -r`, the TTM pages limit and the device's `gtt_total` converted to GiB, and MemTotal/MemAvailable. A missing TTM module prints `unavailable` rather than failing, which is the normal case on a GPU-less machine. This follows the SDK's own device-access checklist, which warns that a device can be listed while still not openable.

Smoke is a host-side script, `scripts/smoke.sh`, not a subcommand: the proxy forwards to the long-running server by its service name, so a request "through the proxy" can only reach that server, never a one-off container. The script drives the compose project: preflight, fetch (a tiny catalog card, fast when already installed; `HF_TOKEN` reaches that one invocation only), `up -d --wait` with the fetched package, wait for the model to answer through the proxy, one chat request through the proxy, and a pass line. It replaces whatever the stack was serving. It cannot pass in CI, which has no GPU; CI only checks that it stops at the preflight with a clear message.

### D8: Host guidelines, not host configuration
The project never changes the host. `docs/host-guidelines.md` says what a host needs and gives read-only checks: kernel 6.18.4 or newer with current firmware, Docker usable by your user, the TTM pages limit (how to read it, and how the operator would raise it with `amd-ttm` if a model needs more than the default), SELinux (how to look for denials on `/dev/kfd`, and the two known one-line options: the `container_use_devices` boolean, or per-service `label=disable`), and firewalld (only if the LAN port turns out unreachable). The preflight reports what it can read from inside the container; acting on the host is the operator's decision. Alternative rejected: shipping a host-setup script or a SELinux override file; both would make the project a host configurator.

### D9: Supervision
`docker compose up -d` with `restart: unless-stopped`; the healthcheck polls the readiness endpoint and treats a healthy server as the steady state. The server carries a one-hour `stop_grace_period`: on SIGTERM, loom-serve finishes the requests it has accepted before it frees device memory, and Docker's 10 s default would kill it mid-request (spec: model-serve); an hour is "until done" for any real request while still bounding a stuck process. Rollback is `docker compose down`: the host is untouched except `./data`, and no state lives in the container filesystem (see open question on the JIT cache).

### D10: Configurable, detected, or host-only
Every setting in the project belongs to exactly one of three buckets. The boundary is physical, not stylistic: a container cannot change what the kernel decided at boot.

| Bucket | Examples | Handling |
|---|---|---|
| Container-side, deployment-specific | LAN and admin ports, data directory, SDK tag, uid/gid, HF token at fetch time | Environment variables and compose configuration |
| Host facts, read-only | Kernel version, TTM pages limit and GTT total, RAM, GPU presence | Auto-detected by the preflight and printed; never stored in the repo |
| Host-only, boot-time | Kernel and firmware, TTM pages limit, BIOS carve-out, SELinux booleans, firewalld rules | Documented as guidelines; set by the operator on the host, never by the runner or any project tooling |

The TTM pages limit is the clearest case. It is a boot-time kernel setting (kernel command line or modprobe config, reboot to apply) and `/sys` is read-only in a container, so an environment variable for it would be a knob that does nothing. The runner reads it and reports it (spec: gpu-passthrough); the models size their memory through the SDK from what the device reports. Numbers specific to one machine, such as a homelab box already raised to a given limit, are deployment notes rather than design inputs and stay out of this repo's artifacts.

### D11: CI, publishing and manual acceptance
CI runs only on GitHub-hosted `ubuntu-latest` runners (x86_64, free for public repositories). No self-hosted runner: GitHub advises against them on public repositories because any workflow run executes on that machine, and the owner does not want the homelab reachable from GitHub. The consequence is accepted: CI has no GPU, so GPU-dependent behavior is verified by the owner on the box against `docs/manual-acceptance.md`.

Every push and pull request runs one workflow:

1. `openspec validate --strict` for every change that has specs (a proposal-only change has nothing to validate and would fail `--all`), so a malformed requirement is caught before anything is built. Then `shellcheck` on the shell scripts and `actionlint` on the workflow.
2. The build script for both tags (linux/amd64).
3. Image checks: the installed `hrx-loom` version equals the tag; `loom-serve --help`; `loom-run --list_drivers` lists `amdgpu`; the entrypoint prints usage.
4. `docker compose config` on the compose project merged with `compose.cpu.yaml`: the LAN and admin ports and the data mount are rendered, and the GPU grants are gone.
5. Preflight on its GPU-less paths: discovery runs and reports no device; the access check fails naming the node; host facts match the runner and a missing TTM module prints `unavailable`; a missing and an unwritable data directory both fail naming the fix; locked memory reports `unlimited` on the runners' rootful Docker; and `scripts/smoke.sh` stops at the preflight with a clear message.
6. A CPU end-to-end test: start the stack (server and proxy), serve the SDK's tiny-text model on the CPU device, and assert the documented reply through the proxy, a rejected model registration through the proxy, and the port layout.

The CPU end-to-end test rests on two SDK facts: the tiny-text example (four prompt tokens, two completion tokens, reply `bx` to `abxa` with `max_tokens` 2) runs on CPU with `--device=task --pool_backing=fixed`, and its card URL is pinned to the installed wheel's release tag, as the SDK docs instruct, so model and server speak the same text ABI. It exercises fetch, serve, readiness, the proxy allowlist and the ports. It cannot exercise anything the GPU path changes: device grants, the active wait, or real model sizes.

Publishing is a separate job that needs the checks green and three repository settings: the Docker Hub user name and the repository as repository variables (`DOCKERHUB_USERNAME`, `DOCKERHUB_REPO`; a user name is not a secret) and the access token as a secret (`DOCKERHUB_TOKEN`). On a push to `main` it pushes `<sdk>-edge`; on a `v*` tag it pushes `<sdk>`, `<sdk>-<version>` and `<sdk>-<version>-<sha>`, with `latest` following the default SDK line. Pull requests never publish, and the job is guarded so a pull request cannot reach the secrets. Alternatives: GHCR with the built-in `GITHUB_TOKEN` (no second account) was passed over because the owner chose Docker Hub; publishing only on version tags was rejected because the owner's manual test loop would need a tag per iteration.

Manual acceptance: `docs/manual-acceptance.md` lists the hardware checks, one section per GPU scenario, with exact commands and expected results, and the tasks track each one. The CI summary states that its coverage is CPU-only and names the checklist.

The development loop from a machine without Docker or a GPU is therefore: edit, push, let CI build and check; on `main` the edge image appears on Docker Hub; on the box, `git pull` for the compose files, `docker compose pull`, `docker compose up -d`, then the checklist steps.

### D12: The SYS_NICE capability
Manual acceptance on the Strix Halo box found what CI cannot. With only the device nodes, the groups and unlimited memlock, the first request failed with `PERMISSION_DENIED; [memory_create] libamdf ERRNO status 0x1` on a 16 MiB allocation that asked for NUMA node 0 as its placement. Loom places its GPU staging memory through `set_mempolicy(2)` and `mbind(2)`, and Docker's default seccomp profile allows those calls only in a container that holds `CAP_SYS_NICE`; otherwise they return `EPERM`. Neither SDK version avoids it, and an empty server never allocates staging memory, so the preflight's empty-server check passed while serving could not.

The run recipe now grants `cap_add: SYS_NICE` and nothing more, and the preflight calls `set_mempolicy(MPOL_DEFAULT, NULL, 0)` itself (through Python's `ctypes`) and fails, naming the capability, when the call is refused. The one upstream report of `loom-serve` in Docker on this hardware (hrx-system #3589) describes the same grant: "Docker, hardened (cap-drop ALL + SYS_NICE)". Alternatives rejected: `seccomp=unconfined` removes the filter for every syscall; disabling SELinux labeling would not have helped, because SELinux was not the cause; a custom seccomp profile allowing the three calls is one more artifact to keep in step with Docker's. Dropping all other capabilities, as that report does, is a reasonable hardening step that this change leaves alone until it is verified on the GPU path.

## Risks / Trade-offs

- [CI has no GPU, so device grants, the active wait and real model sizes stay unverified until the owner runs the checklist] -> Manual acceptance is tracked as tasks; the CI summary names the checklist and its CPU-only coverage. It has already earned its place: the first request needs NUMA memory placement, which Docker's default filter refuses without `SYS_NICE` (decision D12). The grant is in the compose file and the preflight tests the call, so that failure is caught before a download rather than after one.
- [Docker would create a missing data directory owned by root] -> The preflight refuses to start on a missing or unwritable directory (spec: model-fetch).
- [An idle server keeps the GPU at full clock and ~28 W on 0.3.0 (hrx-system #3589, open)] -> Accept for now and watch the issue; if it matters, run the server on demand rather than always-on, since startup after caching is quick.
- [The 0.2.0 weight loader fails under the stock 8 MiB memlock] -> Unlimited memlock in the run recipe; covered by spec (gpu-passthrough).
- [The TTM pages limit defaults to about half of RAM on stock hosts] -> A host guideline shows how to check and raise it, and the preflight prints the live value; raising it is the operator's decision.
- [The host-loopback admin port is unauthenticated] -> Acceptable: only processes on the box can reach it; documented.
- [The proxy allowlist may lag new SDK endpoints] -> Routes are a config edit, no rebuild; the CPU end-to-end test checks one chat and one rejected registration through the proxy; blocked routes fail closed.
- [SELinux or firewalld on some hosts may need a one-time change] -> The host guidelines name the checks and the known one-line options; applying them is the operator's decision, never the project's.
- [Publishing depends on the Docker Hub settings] -> The build and check jobs need none; the publish job is skipped until the settings exist.
- [The box has one GPU, and the future workbench needs it too] -> Serve and port work happen at different times; the workbench proposal already records the constraint.

## Migration Plan

Nothing exists to migrate. Deploy on any Docker host: clone the repo for the compose files, create `data/` owned by your user, `docker compose pull && docker compose up -d`, then run the manual acceptance checklist. Rollback is `docker compose down`; only `./data` remains on the host.

## Open Questions

- The first target model. It changes nothing in what gets built: it only decides which package is fetched first and how much GPU memory the box carries at once.
- Where `loom-serve` caches compiled programs across restarts; if it lands in the container's filesystem, a small cache volume is added so restarts stay fast. Manual acceptance resolves it.
- Whether the built-in dashboard should be reachable from the LAN; currently a one-line proxy change, default off.
- The Docker Hub repository name; a repository variable, so it changes no code.
