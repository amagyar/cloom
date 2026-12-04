# Proposal

## Why

We want to serve Loom models on the homelab Strix Halo box (128 GB, Fedora 45, Docker) without depending on whatever Python, system libraries or ROCm the host happens to have. The Loom SDK (`hrx-loom`) is a single ~20 MB wheel with strict platform needs (x86-64, glibc 2.39 or newer, Python 3.12 or newer) and it moves fast: 0.1.0, 0.2.0 and 0.3.0 were all released within a month, and the published model cards are written for 0.2.0. A versioned container image keeps serving reproducible and keeps both SDK versions available. Building and publishing that image from CI means anyone, including the owner's own box, can run it with a pull.

## What Changes

- A new OCI image, `cloom-runner` (linux/amd64), containing only the Loom SDK (`hrx-loom[hf]`, which provides `loom-serve`, `loom-fetch` and `loom-run`) on an Ubuntu 24.04 base. The SDK version is a build argument and becomes the image tag: `0.2.0` is the default and `0.3.0` is built alongside it.
- A run recipe that gives the container GPU access and nothing more: `/dev/kfd`, `/dev/dri`, unlimited memlock, the `render` and `video` groups. Never `--privileged`.
- A reverse proxy in front of the server: `loom-serve` stays on an internal network, and the proxy is the only service that publishes a port to the LAN, forwarding the inference endpoints and rejecting the administration endpoints.
- A fetch step that installs a published Loom package into a bind-mounted models directory. Packages and weights are never baked into image layers.
- A serve step that runs `loom-serve` on the AMD GPU with defaults suited to Strix Halo, while passing a card's own serve flags through unchanged.
- A preflight check, run inside the container before any download, that separates "the GPU is listed" from "the GPU can be opened", checks the data directory, and reports the host facts the image cannot change (kernel version, GPU-usable memory limit).
- Continuous integration on GitHub-hosted runners, with no GPU and no self-hosted runner: every push and pull request builds both tags, runs CPU-only checks, and runs an end-to-end test that serves the SDK's tiny CPU model through the full stack.
- Publishing to Docker Hub: every push to `main` publishes `-edge` tags and version tags publish stable tags, one per SDK version.
- A smoke test for the box: fetch a tiny catalog model, wait for readiness, complete one chat request through the proxy.
- Documentation: host guidelines (what a host needs and how to check it), a manual acceptance checklist for the GPU-dependent behavior, and a quickstart. The project never configures the host.

## Capabilities

### New Capabilities
<!-- Capabilities being introduced. Name each capability for a cohesive system
     behavior that can own related requirements as the system evolves. Do not name
     implementation tasks or proposal sections. Avoid broad catch-all names. Use
     kebab-case for path segments you introduce (e.g., user-auth or identity/user-auth)
     that follow the project's existing spec organization. Each creates
     specs/<capability-path>/spec.md. -->
- `runner-image`: The versioned image that contains the Loom SDK at a pinned version and nothing else; one tag per SDK version.
- `gpu-passthrough`: How a runner container obtains AMD GPU access on the Docker host, and how it verifies that access before anything depends on it.
- `model-fetch`: Installing a published Loom package into the models volume so that it is self-contained and needs no Hugging Face credential at serve time.
- `model-serve`: Serving one or more fetched packages over the OpenAI-compatible HTTP API on an internal listener, with a card's serve flags passed through unchanged.
- `lan-exposure`: Publishing the inference API to the LAN through a reverse proxy, so the unauthenticated administration API stays unreachable from the LAN.
- `ci-pipeline`: Building, checking and publishing the runner images without a GPU, and drawing the line between what CI verifies and what only manual acceptance on hardware verifies.

### Modified Capabilities
<!-- Existing capabilities whose REQUIREMENTS are changing (not just implementation).
     Only list here if spec-level behavior changes. Each needs a delta spec file.
     Use the exact existing path under openspec/specs/. Leave empty if no requirement
     changes. A change with no capabilities at all (pure refactor, tooling, docs)
     must set skip_specs: true in its .openspec.yaml - openspec validate rejects a
     zero-delta change without that marker. Do not invent a requirement just to
     satisfy validation. -->

## Impact

- New files in this repo: a Dockerfile and build script, a run recipe, fetch and serve entrypoints, a preflight check, a smoke test, a proxy configuration, CI workflows, and docs (host guidelines, manual acceptance checklist, quickstart). There is no existing code to change.
- External dependencies: the `hrx-loom` wheels on PyPI and their platform requirements; Docker on the host; the host kernel's amdgpu driver and firmware. No ROCm. CI additionally depends on GitHub Actions and a Docker Hub repository (credentials as repository secrets).
- The proxy adds one service to the run recipe.
- Shared with the workbench: change `loom-workbench` (parked) builds `FROM` this image and reuses the run recipe and the preflight check, so the SDK must stay at a stable path and the recipe must stay reusable.
- Upstream behaviors to design around: the 0.2.0 weight loader fails under the stock 8 MiB memlock limit (unlimited memlock covers it); an idle server keeps the GPU at full clock on 0.3.0 (hrx-system #3589, open); device threads pin to NUMA node 0, so the container must not be confined to a cpuset without node-0 CPUs (hrx-system #3204).

## Non-goals

- Making or tuning Loom packages; that is `loom-workbench`.
- Building `hrx-loom` from source, the NPU (`/dev/accel`), Vulkan, multi-GPU and Windows.
- Configuring the host. The project documents guidelines only; BIOS, kernel, TTM, SELinux and firewall settings are the operator's.
- Self-hosted CI runners or GPU jobs in CI. GPU-dependent behavior is verified by manual acceptance on the owner's hardware.
- Authentication and TLS for LAN clients in this change. The proxy is where they would be added; revisit when untrusted devices share the LAN.
