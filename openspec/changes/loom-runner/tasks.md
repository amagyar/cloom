# Tasks

## 1. Repo and image

- [x] 1.1 Commit the planning artifacts together with a `.gitignore` that keeps `data/` and runtime state out of git, and verify `git status` is clean afterwards and the commit is on `main`
- [x] 1.2 Write the Dockerfile per design D1/D2 (Ubuntu 24.04 base, Python 3.12 with venv, non-root `loom` user with `render` and `video` supplemental groups, a `SDK_VERSION` build argument installing `hrx-loom[hf]==<version>` into `/opt/loom/.venv`, the entrypoint wrapper on PATH) and verify, through the CI build job in group 2, that `cloom-runner:0.2.0` and `cloom-runner:0.3.0` both build and each reports the non-root user
- [x] 1.3 Add the build script that builds both tags from the one Dockerfile (used by CI and by anyone with Docker) and verify the installed `hrx-loom` version matches each tag and that a command through `/opt/loom/.venv/bin` resolves on both tags

## 2. CI: build and image checks

- [x] 2.1 Add the workflow that runs on every push and pull request on GitHub-hosted runners only: `openspec validate --strict` on all changes plus the build script, and verify a green run for both a push and a pull request and that the workflow file contains no `self-hosted` label
- [x] 2.2 Add the image checks to that workflow (installed version matches the tag, `loom-serve --help`, `loom-run --list_drivers` lists `amdgpu`) and verify the job fails when a check is given a deliberately wrong expected version

## 3. Compose project and entrypoints

- [x] 3.1 Write the entrypoint wrapper with the `fetch` and `serve` subcommands per design D5/D6 (serve: the default device URI with the active wait, a caller-supplied device or flags passed verbatim, the listener on the internal network; fetch: a one-off `loom-fetch` into the models storage with `HF_TOKEN` used only for that invocation) and verify the CI image checks print usage for both subcommands
- [x] 3.2 Define the compose project per design D3/D6 (the `loom` service with device grants, unlimited memlock, `render`/`video` groups, the `./data` bind mount through `LOOM_DATA_DIR` with the uid/gid variables; the internal network; the Caddy proxy with its allowlist Caddyfile; the host-loopback-only admin port; healthcheck and restart policy) and verify `docker compose config` passes in CI and renders the LAN port, the admin port and the data mount
- [x] 3.3 Add the CPU end-to-end job to CI per design D11 (start the stack with the server on the CPU device serving the SDK's tiny-text model, pinned to the installed wheel's release tag) and verify the job asserts the documented reply through the proxy, a rejected model registration through the proxy, and only the proxy holding a LAN-facing port
- [x] 3.4 Verify the proxy fails closed: in a scratch branch widen the Caddyfile to allow `/v1/models/register` and confirm the CPU end-to-end job fails, then confirm it is green again on `main`

## 4. Preflight and host guidelines

- [x] 4.1 Implement the `preflight` subcommand's discovery report (SDK version and tag, `loom-run --list_drivers`, `loom-run --list_devices=amdgpu`) and verify in CI that it runs on a GPU-less runner, lists the `amdgpu` driver and reports no device without failing
- [x] 4.2 Implement the empty-server access check and verify in CI that, with no device granted, the preflight fails naming the device node and error instead of continuing
- [x] 4.3 Add the host-facts report (kernel version, the TTM pages limit and the device's `gtt_total` in GiB, MemTotal and MemAvailable, and the locked-memory limit) and verify in CI that the printed values match the runner's `/proc/meminfo`, that a missing TTM module prints `unavailable` instead of failing, and that locked memory reports `unlimited` on rootful Docker
- [x] 4.4 Add the data-directory check (refuse to start when the directory is missing or not writable by the container user, naming the fix) and verify in CI that a missing directory and an unwritable directory both fail with the fix named and an owned directory passes
- [x] 4.5 Write `docs/host-guidelines.md` as guidelines only (kernel 6.18.4 or newer and firmware, Docker usable by your user and rootful, the TTM check and how an operator would raise it, the SELinux checks with the known one-line options, the firewalld check) and verify that it describes no automation and that the project ships nothing (script, override file or workflow step) that applies a host change

## 5. Publishing and release docs

- [x] 5.1 Add the publish job per design D11 (on push to `main` push `<sdk>-edge`; on `v*` tags push `<sdk>`, `<sdk>-<version>` and `<sdk>-<version>-<sha>`; never on pull requests; Docker Hub repository named by a repository variable, the user name and repository from the `DOCKERHUB_USERNAME` and `DOCKERHUB_REPO` variables and the token from the `DOCKERHUB_TOKEN` secret) and verify, after the owner adds the secret and variable on GitHub, that a `main` push makes both edge tags pullable and a pull-request run pushes nothing
- [ ] 5.2 Write `docs/ci.md` (what CI covers, that it has no GPU and names the manual acceptance checklist, how to run the checks locally with Docker, how to cut a release) and verify every documented command runs as written
- [ ] 5.3 Cut a first pre-release version tag and verify the stable and per-build tags for both SDK versions are pullable from Docker Hub with the expected names

## 6. Smoke test and docs

- [x] 6.1 Write `scripts/smoke.sh` on the host per design D7 (fetch the tiny catalog model, serve it on the GPU through the compose project, wait for readiness, one chat request through the proxy, assert completion tokens in the reply) and verify in CI that `scripts/smoke.sh --help` prints usage and that running it without a GPU stops at the preflight with a clear message
- [x] 6.2 Write the README quickstart (a pointer to the host guidelines, `git clone`, create `data/`, `docker compose pull` or `scripts/build.sh`, the first chat from the LAN, the admin API from the box, switching SDK tags) and verify every command it shows is one the manual acceptance checklist exercises and that the compose file it references passes CI validation
- [x] 6.3 Write `docs/manual-acceptance.md` (the hardware checks, one section per GPU scenario, with exact commands and expected results) and verify every GPU scenario in the specs has a corresponding checklist step

## 7. Manual acceptance (owner, on the Strix Halo box)

- [ ] 7.1 Run the read-only checks from the host guidelines on the box and record the results (kernel, firmware, TTM limit, any SELinux denials, LAN port reachability); verify each check has a recorded pass, or a noted host-side follow-up that is the owner's decision
- [ ] 7.2 Pull the edge image and run the preflight on the box; verify it lists the gfx1151 device, passes the empty-server access check, reports unlimited locked memory, and prints host facts that match the box's own sysfs values
- [ ] 7.3 Fetch `loom-fun/unsloth-Qwen3-0.6B-loom` through the compose project; verify the package appears under `data/models` with its `model.json`, that a second fetch downloads no weights, and that the server registers it as ready with no `HF_TOKEN` in its environment
- [ ] 7.4 Serve the fetched package on the GPU and run `scripts/smoke.sh`; verify a chat completion succeeds through the proxy and that the process runs as the non-root user with unlimited memlock
- [ ] 7.5 From a second machine on the LAN, verify a chat completion succeeds, a model registration is rejected by the proxy, the same registration works from the box through the admin port, and only the proxy holds a LAN-facing port
- [ ] 7.6 Verify card flag pass-through and graceful shutdown: serve a card with its documented Quick start flags and confirm they appear verbatim in the server's command line; send SIGTERM during a streaming request and confirm it completes with no device teardown error in the logs
- [ ] 7.7 Locate the JIT compile cache between two serves of the same package; if it is inside the container filesystem, add a cache volume to compose and confirm CI stays green; verify a restart after the first run reaches readiness quickly
- [ ] 7.8 Run the failure-behavior checks (section 8 of the checklist): verify a corrupted cached file fails the fetch's verification, and that a broken package shows as a failed registration in `/v1/status` while the server keeps running

## Workflow follow-up

- Archive the change once the tasks, including manual acceptance, are complete (`openspec archive loom-runner`), and confirm the main specs were created from the deltas.
- Before starting `loom-workbench` later, re-verify its "When picked up, re-verify first" list; the workbench image builds on this change's image and run recipe.
