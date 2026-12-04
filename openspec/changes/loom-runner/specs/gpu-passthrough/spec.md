# Spec Delta

## Purpose

Defines how a runner container obtains AMD GPU access on the Docker host, and how it proves that access before any model work depends on it.

## ADDED Requirements

### Requirement: GPU access is passed explicitly and minimally
The run recipe SHALL grant the container the AMD GPU device nodes (`/dev/kfd` and the `/dev/dri` nodes), unlimited locked memory, and the `render` and `video` group memberships. The recipe SHALL NOT run the container as privileged or grant it any other devices.

#### Scenario: Serving works without privileges
- **WHEN** the server starts through the run recipe on the Strix Halo host
- **THEN** GPU device creation succeeds with only the listed grants

#### Scenario: Locked memory is unlimited inside the container
- **WHEN** the server container starts through the run recipe
- **THEN** the locked-memory limit inside the container is unlimited, so the 0.2.0 weight loader's memlock failure cannot occur

### Requirement: The runner process is not root
The server process inside the container SHALL run as a non-root user that belongs to the `render` and `video` groups, so device access comes from group membership rather than root privileges.

#### Scenario: A non-root process opens the GPU nodes
- **WHEN** the preflight or server process runs as the image's non-root user
- **THEN** it can open `/dev/kfd` and the `/dev/dri` render node for reading and writing

### Requirement: Discovery is verified as access before use
Before fetching a model or starting a real server, the runner SHALL verify that the GPU can be opened, not merely listed, by starting an empty server and waiting for its readiness record. If that fails, the runner SHALL report the device node involved and the likely host-side fix, and SHALL NOT continue to a model download.

#### Scenario: Listed but not openable
- **GIVEN** the GPU appears in `loom-run --list_devices=amdgpu` but the process cannot open `/dev/kfd`
- **WHEN** the preflight runs
- **THEN** it fails, naming `/dev/kfd` and the permission to fix, without downloading any model

#### Scenario: The empty server starts and stops
- **WHEN** the GPU is openable and the preflight starts an empty server
- **THEN** the readiness record is observed and the empty server stops cleanly

### Requirement: Host facts that bound the runner are reported
The preflight SHALL report the kernel version, the GPU-usable memory limit (the TTM pages limit) and available system memory, because those bound what the image can serve and the image cannot change them.

#### Scenario: The default TTM limit is surfaced
- **WHEN** the preflight runs on a stock 128 GB host whose TTM pages limit maps about half of RAM
- **THEN** the preflight prints that limit in GB so the operator can judge whether a planned model fits
