# CI

CI runs on GitHub-hosted runners only. There is no self-hosted runner, so nothing in CI can reach a private machine, and there is no GPU: the jobs below never request one.

## What runs

On every push and every pull request (`.github/workflows/ci.yml`):

| Job | What it proves |
|---|---|
| Lint and validate | The OpenSpec artifacts validate (`--strict`, for every change that has specs), `shellcheck` passes on the shell scripts, `actionlint` passes on the workflow |
| Build and check image (SDK 0.2.0 and 0.3.0) | Each tag builds through `scripts/build.sh`, the same script as locally; the installed `hrx-loom` version equals the tag; the process is not root; `loom-serve --help` runs; the `amdgpu` driver is compiled in; the entrypoint prints usage |
| CPU end-to-end (SDK 0.2.0 and 0.3.0) | The compose project parses without GPU grants and grants the `SYS_NICE` capability; the preflight fails without a GPU naming the device nodes, passes on the CPU device, reports the host's own numbers, unlimited locked memory and allowed NUMA memory placement, and refuses a missing or unwritable data directory; the smoke script stops at the preflight; the SDK's tiny CPU model is fetched, served through the full stack, and answers through the proxy with its documented reply; the proxy rejects administration; the host keeps administrative access; only the proxy publishes a LAN port |

The end-to-end job is the reason the project has a `compose.cpu.yaml`: it clears the GPU grants so the same compose files run on a machine without an AMD GPU.

On a push to `main` or a `v*` tag, additionally:

| Job | What it does |
|---|---|
| Publish to Docker Hub | Builds each SDK tag for linux/amd64 and pushes it. Skipped with a notice when the credentials or the repository variable are missing |

## What CI cannot verify

Anything the GPU path changes: the device grants, the active completion wait, real model sizes and speeds. CI's own summary says so on every run. Those scenarios are verified by hand: [manual-acceptance.md](manual-acceptance.md).

## Running the checks yourself

With Docker, the image build and its version check:

```sh
scripts/build.sh
```

The rest of the end-to-end job is plain `docker compose`, on a machine with an AMD GPU or without one (add `-f compose.cpu.yaml` and the CPU device):

```sh
mkdir -p data
docker compose -f compose.yaml -f compose.cpu.yaml run --rm --no-deps loom preflight --device=task
docker compose -f compose.yaml -f compose.cpu.yaml run --rm --no-deps loom fetch \
  "https://raw.githubusercontent.com/ROCm/hrx-system/v0.2.0/loom/docs/examples/serving/model-publication/model/tiny-text/model.json" --output=tiny-text
LOOM_PACKAGES=tiny-text LOOM_SERVE_ARGS="--device=task --pool_backing=fixed" \
  docker compose -f compose.yaml -f compose.cpu.yaml up -d --wait
curl -sS http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"example/tiny-text","messages":[{"role":"user","content":"abxa"}],"max_tokens":2}'
```

The reply is `"content":"bx"`. Podman works too (`DOCKER=podman scripts/build.sh`; `podman compose` needs a Compose provider such as `docker-compose`), including on Apple Silicon with Rosetta. One difference: a rootless Podman cannot raise the locked-memory limit, so its preflight reports `locked memory (memlock)` as a number instead of `unlimited`, and CI's memlock assertion only holds on the rootful Docker of the GitHub runners.

CI runs actionlint in a container, with its own shellcheck, which reports more than a local actionlint may. To run exactly what CI runs:

```sh
docker run --rm -i rhysd/actionlint:latest - < .github/workflows/ci.yml
```

## Publishing

Three repository settings on GitHub, two variables and one secret:

| Setting | Value |
|---|---|
| Variable `DOCKERHUB_USERNAME` | The Docker Hub user name |
| Secret `DOCKERHUB_TOKEN` | A Docker Hub access token for that user (Read & Write) |
| Variable `DOCKERHUB_REPO` | The repository to push to, `<dockerhub-user>/cloom-runner`. A personal account can push only into its own namespace, so the user name in the repository must match `DOCKERHUB_USERNAME` |

Until they exist, the publish job is skipped with a notice and the rest of CI is unaffected.

Tags, computed by `scripts/ci-tags.sh`:

| Git ref | Image tags |
|---|---|
| Push to `main` | `<sdk>-edge` for each SDK version |
| Tag `vX.Y.Z` | `<sdk>`, `<sdk>-X.Y.Z`, `<sdk>-X.Y.Z-<sha>`; `latest` for the default SDK (0.2.0) |

Pull requests never publish, and the publish job cannot be reached from one.

## Cutting a release

```sh
git tag -a v0.1.0 -m "v0.1.0"
git push origin v0.1.0
```

CI builds, runs every check, then publishes the stable tags. Run the manual acceptance checklist on the published `0.2.0` and `0.3.0` tags before announcing the version.

## Commit style

Conventional Commits, one type and scope per commit (`feat(runner): ...`, `fix(proxy): ...`, `docs: ...`). Not enforced in CI yet.
