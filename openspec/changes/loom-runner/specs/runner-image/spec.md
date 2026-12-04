# Spec Delta

## Purpose

Defines the versioned container image that carries the Loom SDK, so serving is reproducible and independent of the host's Python, system libraries or ROCm installation.

## ADDED Requirements

### Requirement: The image installs exactly one pinned SDK version
The image SHALL install one version of the `hrx-loom` SDK, selected by a build argument, and the built image SHALL be tagged with that version. Rebuilding with the same argument SHALL produce an image whose `loom-serve`, `loom-fetch` and `loom-run` all report that same version.

#### Scenario: Default build carries 0.2.0
- **WHEN** the image is built with no version argument and tagged `cloom-runner:0.2.0`
- **THEN** the installed package version inside the image is 0.2.0 and `loom-serve --help` succeeds

#### Scenario: Both tags build from one Dockerfile
- **WHEN** the same Dockerfile is built with version arguments 0.2.0 and 0.3.0
- **THEN** both builds succeed, producing `cloom-runner:0.2.0` and `cloom-runner:0.3.0`

### Requirement: The image targets the platforms the SDK supports
The image SHALL be built for linux/amd64 with Python 3.12 or newer on a base whose glibc satisfies the SDK's baseline (Ubuntu 24.04 or newer).

#### Scenario: The image runs on the Strix Halo host
- **WHEN** `cloom-runner:<tag>` runs `loom-serve --help` on the Fedora 45 host
- **THEN** usage is printed with no glibc or dynamic-loader error

### Requirement: The image carries no models
The image SHALL NOT contain model packages or weights. Model installations SHALL live only in the mounted models storage.

#### Scenario: A second model needs no rebuild
- **WHEN** a second package is fetched into the mounted models storage
- **THEN** the same image serves it without being rebuilt

### Requirement: The SDK stays at a stable path
The SDK's virtual environment location inside the image SHALL be identical across SDK versions, so other images and scripts can build on the runner image without per-version changes.

#### Scenario: A script referencing the SDK path works on both tags
- **WHEN** a script invokes the SDK through the image's stable virtual environment path on `cloom-runner:0.2.0` and on `cloom-runner:0.3.0`
- **THEN** it resolves the SDK on both tags without changes
