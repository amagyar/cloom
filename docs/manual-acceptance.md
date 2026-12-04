# Manual acceptance

CI has no GPU. The checks below are run by hand on the Strix Halo box, against an image CI published (or a local build), and they are the evidence for every GPU-dependent scenario in the specs. In the OpenSpec change they are tasks 7.1 to 7.7; tick each one when its expected result holds.

Run everything from the repository root on the box.

## 0. Setup

```sh
git clone https://github.com/amagyar/cloom.git && cd cloom
cp .env.example .env                      # then check the group ids: getent group render video
mkdir -p data                             # as your user, before anything writes to it
```

For a published image, set two values in `.env`: `LOOM_IMAGE=<dockerhub-user>/cloom-runner` and `LOOM_SDK=0.2.0-edge` (or a stable tag such as `0.2.0`). Then:

```sh
docker compose pull
```

Or build locally instead (the default image name in `compose.yaml` then fits as it is):

```sh
scripts/build.sh
```

## 1. Host guideline checks (task 7.1)

Run the read-only checks in [host-guidelines.md](host-guidelines.md) and note each result: kernel version, firmware, the TTM limit and `mem_info_gtt_total`, `getenforce` and any denials on `/dev/kfd`, and whether the LAN port is reachable.

**Expected:** every check has a recorded result. Anything that falls short is a host-side follow-up that is yours to decide; the project does not change the host.

## 2. Preflight on the GPU (task 7.2)

```sh
docker compose run --rm loom preflight
```

**Expected:**
- Under discovery, the AMD GPU is listed (a gfx1151 device).
- `ok    device amdgpu opened: an empty server reached ready`.
- `ok    locked memory (memlock): unlimited` and `ok    NUMA memory placement (set_mempolicy): allowed`. The second matters: without it the first request fails with `PERMISSION_DENIED [memory_create]` (see the host guidelines).
- The host facts equal the box's own values: `uname -r`, and the TTM limit and GTT total you get from the commands in the host guidelines.
- `ok    preflight passed`, exit status 0.

Specs: gpu-passthrough (discovery verified as access; host facts reported).

## 3. Fetch, then serve without credentials (task 7.3)

```sh
docker compose run --rm loom fetch huggingface:loom-fun/unsloth-Qwen3-0.6B-loom --preset chat
```

(Without `--preset chat`, this card opens a picker with three presets, or fails without a terminal. The SDK's `SOURCE:PRESET` shorthand for the same thing gets the repository name wrong on SDK 0.2.0 and 0.3.0.)

**Expected:** the progress ends with `Complete`, and the last line is `serve it with:  LOOM_PACKAGES=<dir> docker compose up -d`. The package is under `data/models/<dir>/` with a `model.json`.

Run the same fetch again: it completes without downloading weights again (the files are shared from the cache).

Then, with the printed directory:

```sh
LOOM_PACKAGES=<dir> docker compose up -d --wait
docker compose exec loom sh -c 'env | grep -c HF_TOKEN'    # prints 0
curl -fsS http://127.0.0.1:8170/v1/models                   # lists the model
```

**Expected:** no `HF_TOKEN` in the server container, and the model is listed and ready.

Specs: model-fetch (credential-free serving; weight files shared), lan-exposure (administration from the box).

## 4. Serve on the GPU, and the smoke test (task 7.4)

```sh
./scripts/smoke.sh
docker compose exec loom sh -c 'id && ulimit -l'
```

**Expected:** `smoke.sh` ends with `PASS ... answered through the proxy`. Inside the container `id` shows a non-root user, and `ulimit -l` prints `unlimited`.

Specs: model-serve (a fetched package is served on the AMD GPU), gpu-passthrough (non-root, unlimited locked memory).

## 5. LAN exposure (task 7.5)

From a second machine on the LAN, with `<box>` the Strix Halo host:

```sh
curl -fsS http://<box>:8080/v1/models
curl -fsS http://<box>:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"<model id from /v1/models>","messages":[{"role":"user","content":"Hi"}],"max_tokens":16}'
curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' \
  -d '{"model":"x"}' http://<box>:8080/v1/models/register
```

**Expected:** the first two succeed; the registration prints `403`.

From the box itself:

```sh
curl -fsS -X POST -H 'Content-Type: application/json' -d '{}' http://127.0.0.1:8170/v1/models/register -o /dev/null -w '%{http_code}\n'
ss -ltnp | grep -E ':8080|:8170'
```

**Expected:** the registration reaches the server through the admin port (any status but a proxy `403`: a malformed body is rejected by the server itself). `ss` shows the proxy on `0.0.0.0:8080` and the server on `127.0.0.1:8170` only.

Specs: lan-exposure (only the proxy listens on the LAN; inference routes only; administration from the box).

## 6. Card flags, and a graceful stop (task 7.6)

Serve a card with the flags its Quick start prints (for example `--pool_backing=fixed`):

```sh
LOOM_PACKAGES=<dir> LOOM_SERVE_ARGS="<the card's flags>" docker compose up -d
docker compose exec loom sh -c "tr '\0' ' ' < /proc/1/cmdline"
```

**Expected:** the card's flags appear verbatim in the command line, before the runner's own defaults, and `/v1/status` on the admin port reflects them.

On the `0.3.0` tag, a flag that SDK rejects must fail loudly: with `LOOM_SDK=0.3.0` and `LOOM_SERVE_ARGS="--parameter_mode=preload"`, startup fails with the SDK's own diagnostic.

The same goes for a package built for another SDK's text ABI: serving a 0.3.0 package on the `0.2.0` tag fails at startup with `selected service requires text ABI 2; this host implements ABI 1 through 1`, and switching `LOOM_SDK` fixes it.

For the stop: start a long streaming request through the proxy and, while it streams, run `docker compose stop loom` in a second terminal.

**Expected:** the stream completes, the container exits afterwards, and `docker compose logs loom` shows no device teardown error.

Specs: model-serve (card flags pass through unchanged; a rejected flag fails loudly; shutdown drains accepted work).

## 7. JIT compile cache (task 7.7)

Serve a package, note the time between start and the model reporting ready, stop the stack (`docker compose down`), start it again, and compare.

**Expected:** if the second start is not faster, the compiled programs are not surviving the container. Find where the SDK writes them (`docker compose diff loom` before stopping shows every file changed inside the container) and, if it is inside the container filesystem, add a cache volume to `compose.yaml` so restarts stay fast; confirm CI stays green after the change.

## 8. Failure behavior (no GPU needed; any machine)

These need a file or a package to be wrong on purpose, which CI does not stage.

A corrupted source file is rejected by the fetch step:

```sh
# damage a cached file, then fetch the same source again
ls data/hf-cache   # pick any large file, append a byte to it, then:
docker compose run --rm --no-deps loom fetch <the same source>
```

**Expected:** the fetch fails on verification and no new card is published. Restore the file (or delete the damaged cache entry) afterwards.

A broken package is reported, and the server keeps running:

```sh
mkdir -p data/models/broken && echo '{}' > data/models/broken/model.json
LOOM_PACKAGES=broken docker compose up -d
curl -fsS http://127.0.0.1:8170/v1/status
```

**Expected:** the server starts and stays up; `/v1/status` reports the failed registration and its diagnostic.

Specs: model-fetch (a corrupted source file is rejected), model-serve (a preparation failure stays visible).

If you have access to a gated card, also check that fetching it without approval fails with the access instructions rather than waiting (spec: model-fetch, a gated package says what it needs).
