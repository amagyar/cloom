# cloom

Run [AMD Loom](https://rocm.github.io/hrx-system/loom/) models on your own machine, in a container: fetch a Loom model package from Hugging Face and serve it through `loom-serve`, behind a proxy that gives your LAN the inference API and nothing else.

Built for a Strix Halo (Ryzen AI Max+ 395, gfx1151) homelab box. No ROCm required: the Loom SDK talks to the kernel's AMD GPU driver directly.

```
 LAN clients ----> proxy (the only LAN port; inference routes only) ----> loom-serve (internal Docker network)
 this host  ----> 127.0.0.1:8170 -------------------------------------------> loom-serve (full API, model registration included)
```

> Status: pre-release. The Loom SDK itself is a technology preview, and the GPU-dependent behavior of this project is verified by hand (see [docs/manual-acceptance.md](docs/manual-acceptance.md)), not by CI.

## Quickstart

You need Linux x86-64, Docker with Compose 2.24 or newer, and an AMD GPU. The full list, with checks, is in [docs/host-guidelines.md](docs/host-guidelines.md); this project never changes your host, it only tells you what to check.

```sh
git clone https://github.com/amagyar/cloom.git && cd cloom
cp .env.example .env          # optional; check the group ids with: getent group render video
mkdir -p data                 # as your user, before anything writes to it
```

Use a published image, or build your own:

```sh
# published (set LOOM_IMAGE in .env to <dockerhub-user>/cloom-runner)
docker compose pull
# or build both SDK versions locally
scripts/build.sh
```

Check the machine, fetch a model, serve it:

```sh
docker compose run --rm loom preflight
docker compose run --rm loom fetch huggingface:loom-fun/unsloth-Qwen3-0.6B-loom --preset chat
# the fetch prints the line to use, for example:
LOOM_PACKAGES=<printed by fetch> docker compose up -d
```

Cards can ship several presets (ready-made serving configurations), and the fetch then needs one named. For loom-fun cards on Strix Halo that is `chat`; `--list` shows what a card offers. Name it with `--preset`: the SDK's documented `SOURCE:PRESET` shorthand gets the repository name wrong on SDK 0.2.0 and 0.3.0.

From any machine on the LAN:

```sh
curl http://<box>:8080/v1/models
curl http://<box>:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"<model id>","messages":[{"role":"user","content":"Hello"}]}'
```

To prove the whole box end to end in one command (it restarts the stack with a small model):

```sh
./scripts/smoke.sh
```

## The two ports

| Port | Where | What |
|---|---|---|
| `8080` | LAN | The proxy. Chat completions, embeddings, audio and image endpoints, model list, health. Everything else is a `403`, because `loom-serve` has no authentication and its other endpoints can register models and compile uploaded code |
| `8170` | This host only (`127.0.0.1`) | The server itself: the full API, including model registration, status and the built-in dashboard (`/dashboard/chat.html`) |

To let the LAN reach more, edit `Caddyfile`; no rebuild needed.

## Choosing the SDK version

The image tag is the Loom SDK version. `0.2.0` is the default because the published model cards and their Quick start commands assume it; `0.3.0` is the newest release. Set it in `.env`:

```
LOOM_SDK=0.3.0
```

A card's own serve flags go in `LOOM_SERVE_ARGS` and are passed to `loom-serve` verbatim.

If the server log says `selected service requires text ABI 2; this host implements ABI 1 through 1`, the package was built for a newer SDK than the one you are running: switch `LOOM_SDK` to that version and run `docker compose up -d` again.

## Where things live

Everything stateful is under the data directory, `./data` by default: `models/` (the packages) and `hf-cache/` (the Hugging Face cache), on one filesystem so weights are shared rather than copied.

| Path | What |
|---|---|
| `Dockerfile`, `docker/entrypoint.sh` | The image: the Loom SDK and a small wrapper with `preflight`, `fetch` and `serve` |
| `compose.yaml` | The server and the proxy |
| `compose.cpu.yaml` | Removes the GPU grants, for machines without an AMD GPU (CI) |
| `Caddyfile` | What the LAN may reach |
| `scripts/build.sh` | Builds every SDK tag |
| `scripts/smoke.sh` | End-to-end test on a real GPU |
| `openspec/` | The project's specs and plans ([OpenSpec](https://github.com/Fission-AI/OpenSpec)) |

## Documentation

- [Host guidelines](docs/host-guidelines.md): what the host needs and how to check it
- [Manual acceptance](docs/manual-acceptance.md): the GPU checks that CI cannot run
- [CI](docs/ci.md): what CI covers, how to run it locally, how releases are published
