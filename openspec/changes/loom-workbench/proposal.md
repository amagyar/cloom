# Proposal

Status: PARKED. Do not start this change until its owner picks it up. It exists so that `loom-runner`, which is designed first, keeps what the workbench will need.

## Why

Fifty-odd Loom model packages already exist, but a model that is missing from the catalog, or a catalog card that is slower on our box than it could be, has to be made or tuned. That work is done by an AI agent running the loom-skills suite against the llama.cpp ROCm reference: a toolchain several GB in size that we do not want loose on the host. A workbench image makes that job reproducible and disposable.

## What Changes

- A new image, `cloom-workbench`, built `FROM cloom-runner:<sdk version>` and adding an agent CLI (Claude Code, Codex or Pi) with Node.js, the loom-skills suite at a pinned commit, the llama.cpp ROCm build for gfx1151 at a pinned release tag, a tools virtualenv (gguf, numpy, tokenizers and friends), and git and gh.
- The Loom root layout the skills assume, `~/loom` with `.venv` and `.tools`, inside the container and backed by volumes.
- Volumes for work products (downloaded GGUFs, generated packages, benchmark reports), for the Hugging Face cache (mounted whole, at the path the skills expect) and for server state.
- An interactive agent session with no exposed ports: the user `exec`s in and talks to the agent, which starts and stops `loom-serve` and `llama-server` on localhost as the skills require.
- A handoff: a package produced in the work volume is served by `cloom-runner` at the same SDK version, without changes.

## Capabilities

### New Capabilities
<!-- Capabilities being introduced. Name each capability for a cohesive system
     behavior that can own related requirements as the system evolves. Do not name
     implementation tasks or proposal sections. Avoid broad catch-all names. Use
     kebab-case for path segments you introduce (e.g., user-auth or identity/user-auth)
     that follow the project's existing spec organization. Each creates
     specs/<capability-path>/spec.md. -->
- `workbench-image`: The image built on the runner image, with pinned agent, skills and reference-baseline versions.
- `agent-session`: An interactive session in which the agent finds the skills, the Loom root layout and the reference baseline in the places the skills expect.
- `package-handoff`: A package produced in the workbench is servable by the runner image of the same SDK version.

### Modified Capabilities
<!-- Existing capabilities whose REQUIREMENTS are changing (not just implementation).
     Only list here if spec-level behavior changes. Each needs a delta spec file.
     Use the exact existing path under openspec/specs/. Leave empty if no requirement
     changes. A change with no capabilities at all (pure refactor, tooling, docs)
     must set skip_specs: true in its .openspec.yaml - openspec validate rejects a
     zero-delta change without that marker. Do not invent a requirement just to
     satisfy validation. -->

## Impact

- Depends on `loom-runner`: its image, run recipe and preflight check.
- A large image; the llama.cpp ROCm build alone is a ~0.7 GB download before it is unpacked.
- Needs an agent subscription or API key, and network access to Hugging Face and GitHub.
- Shares the one GPU with the runner. The skills load one model at a time, so the runner must not be holding GPU memory while a port or a benchmark runs.

## Non-goals

- Publishing packages to the community `loom-fun` organization. Publishing to our own Hugging Face account stays possible.
- A push-button porting service. The agent drives; the container only provides the environment.
- Batch or multi-machine campaigns.

## When picked up, re-verify first

This ecosystem moves faster than this change: hrx-loom went from 0.2.0 to 0.3.0 in five days, loom-skills is pinned to 0.2.0 and ships a migration guide, and llama.cpp ROCm builds are published nightly. Before designing, check:

- Which SDK version the skills then pin, and whether the runner still builds that tag.
- The current loom-skills install method and commit, and which agent CLIs are validated.
- The llama.cpp ROCm release tag for gfx1151, and whether it still runs without a system ROCm.
- Whether a safetensors reference (vLLM) is needed, which would add several GB.
- Where the agent runs: in the container on the box, or driving it from another machine.
