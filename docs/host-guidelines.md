# Host guidelines

The runner never changes the host it runs on. This page says what a host needs, how to check it (every command here is read-only), and what people usually do when a check comes up short. Applying a fix is your decision, on your machine.

The runner's own preflight repeats the checks that can be run from inside a container:

```sh
docker compose run --rm loom preflight
```

## What the host needs

| Need | Why | Check | If it falls short |
|---|---|---|---|
| Linux x86-64 and Docker Compose 2.24 or newer | The SDK ships x86-64 wheels; the project's compose files use `!override` | `docker compose version` | Install Docker; check `docker compose version` reports 2.24 or newer |
| Kernel 6.18.4 or newer | AMD requires it for Ryzen AI Max (gfx1151): older kernels have KFD queue-creation and memory-check bugs | `uname -r` | A distribution kernel update; Fedora 43 and newer include the fixes |
| Current AMD GPU firmware | The driver loads it at boot | `dmesg \| grep -i amdgpu \| head` (no errors or hangs) | Update `linux-firmware` and reboot |
| The GPU device nodes | Loom opens `/dev/kfd` and `/dev/dri/renderD*` directly, without ROCm | `ls -l /dev/kfd /dev/dri` | A driver or firmware problem; the preflight names the missing node |
| Your user can run Docker | Every command in the README goes through `docker compose` | `docker info > /dev/null` | Add yourself to the `docker` group and log in again |
| A rootful container runtime | The project asks for unlimited locked memory, which the 0.2.0 weight loader needs; a rootless runtime cannot grant it and silently keeps the user's limit | The preflight's `locked memory (memlock)` line | Use rootful Docker, or rootful Podman |
| The group ids of `render` and `video` | The container is given these groups so it can open the device nodes without root | `getent group render video` | Put each line's third field (`render:x:105:...` means `105`) in `.env` as `LOOM_RENDER_GID` and `LOOM_VIDEO_GID` |

## GPU-usable memory

On Strix Halo the GPU has no memory of its own: it maps system RAM, and the kernel caps how much. The cap is a boot-time setting, the TTM page limit, so it cannot be changed from inside a container.

```sh
# The ceiling, in 4 KiB pages
awk '{printf "%.1f GiB\n", $1 * 4096 / 2^30}' /sys/module/ttm/parameters/pages_limit
# What the GPU reports it can reach (the ground truth)
awk '{printf "%.1f GiB\n", $1 / 2^30}' /sys/class/drm/card*/device/mem_info_gtt_total
# Physical RAM
free -h
```

On a stock host the limit is about half of RAM. That is the most common reason a large model fails to load on a machine that plainly has enough memory. If a model needs more than the ceiling, the usual fix is AMD's helper, which writes a modprobe configuration and needs a reboot:

```sh
pipx install amd-debug-tools
amd-ttm            # shows the current limit
amd-ttm --set 96   # example: leave the rest of the RAM to the OS
```

Leave headroom for the OS. A GPU limit close to all of RAM has led to the OOM killer stopping other processes on 128 GB machines. Keep the BIOS "UMA frame buffer" or "VRAM" reservation small; AMD recommends raising the TTM limit instead.

## SELinux (Fedora, RHEL)

Depending on how the Docker daemon is configured, SELinux may stop the container from mapping `/dev/kfd`. The symptom is a server that fails to create its device while the preflight's node checks pass. Look for denials on the host:

```sh
getenforce
sudo ausearch -m avc -ts recent | grep -E '/dev/kfd|/dev/dri'
```

If there are denials, two one-time fixes are in common use. The first is host-wide: every container may use the devices passed to it.

```sh
sudo setsebool -P container_use_devices 1
```

The second is scoped to this one service, at the cost of SELinux no longer confining it: add this to the `loom` service in a compose override file of your own.

```yaml
services:
  loom:
    security_opt:
      - label=disable
```

## A first request fails with `PERMISSION_DENIED [memory_create]`

The server starts, the preflight's empty server passes, and the first real request fails with `PERMISSION_DENIED; [memory_create] libamdf ERRNO status 0x1`. That is not SELinux, and turning security labels off does not help: Loom places its GPU staging memory on a NUMA node, and Docker's default syscall filter refuses the placement calls (`set_mempolicy`, `mbind`) unless the container has the `SYS_NICE` capability.

The project's `compose.yaml` grants that capability, and the preflight tests the call directly (`NUMA memory placement (set_mempolicy): allowed`). If you run the image through your own compose file or override, or with plain `docker run`, add it yourself: `cap_add: [SYS_NICE]`, or `--cap-add SYS_NICE`.

## Firewalld

Docker adds its own rules for published ports, so the LAN port usually works without touching firewalld. If another machine cannot reach the proxy, open the port in the active zone:

```sh
sudo firewall-cmd --add-port=8080/tcp --permanent && sudo firewall-cmd --reload
```

## Two things the preflight cannot see

- **CPU placement.** Loom pins its device threads to NUMA node 0. Do not confine the container to a cpuset that has no node-0 CPUs (`--cpuset-cpus`, `cpuset:` in compose); device creation then fails with "cannot apply thread affinity".
- **Idle power.** On SDK 0.3.0 an idle server keeps the GPU at full clock and about 28 W (hrx-system #3589, open). If that matters, run the stack on demand rather than always on: startup is quick once a model has been compiled once.
