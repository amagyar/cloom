# Spec Delta

## Purpose

Defines how the runner images are built, checked and published without any GPU, and where the line sits between what CI verifies and what only manual acceptance on hardware can verify.

## ADDED Requirements

### Requirement: Every change builds both SDK tags
On every push and pull request, CI SHALL build `cloom-runner:0.2.0` and `cloom-runner:0.3.0` from the one Dockerfile for linux/amd64, on GitHub-hosted runners only, and the run SHALL fail if either build fails.

#### Scenario: A broken Dockerfile fails the run
- **WHEN** a pull request contains a Dockerfile change that breaks the 0.3.0 build
- **THEN** the CI run fails and names the tag that failed

#### Scenario: No GPU and no self-hosted runner is requested
- **WHEN** CI runs on a GitHub-hosted runner with no GPU
- **THEN** both images build and no job in the workflow requests a self-hosted runner

### Requirement: Images pass CPU-only checks
CI SHALL verify, inside each built image, that `loom-serve --help` runs, that the compiled-in drivers include `amdgpu`, and that the installed `hrx-loom` version matches the image tag. CI SHALL also validate that the compose project parses.

#### Scenario: Version matches the tag
- **WHEN** CI checks `cloom-runner:0.3.0`
- **THEN** the installed `hrx-loom` version inside the image is 0.3.0

#### Scenario: The GPU driver is present without a GPU
- **WHEN** CI runs `loom-run --list_drivers` inside an image on a GPU-less runner
- **THEN** the output includes `amdgpu`

### Requirement: An end-to-end test runs on CPU
CI SHALL start the full stack (server and proxy) on the CPU device with the SDK's tiny CPU model, and SHALL assert, through the proxy, that a chat completion returns the model's documented reply and that an administration endpoint is rejected.

#### Scenario: Chat through the proxy on CPU
- **WHEN** CI sends the tiny model's documented chat request through the proxy
- **THEN** the reply is the documented two-token answer

#### Scenario: Administration is rejected through the proxy
- **WHEN** CI posts a model registration through the proxy on the same stack
- **THEN** the proxy rejects it without forwarding

#### Scenario: Only the proxy publishes a LAN port
- **WHEN** CI inspects the running stack's published ports
- **THEN** only the proxy has a LAN-facing port and the server's published port is bound to host loopback

### Requirement: Images are published to Docker Hub
CI SHALL publish to the configured Docker Hub repository: every push to `main` as `<sdk version>-edge` tags, and every version tag as stable tags, one per SDK version, plus an immutable per-build tag. Pull requests SHALL NOT publish.

#### Scenario: A push to main publishes edge tags
- **WHEN** CI succeeds on a push to `main`
- **THEN** `0.2.0-edge` and `0.3.0-edge` are pullable from the Docker Hub repository

#### Scenario: A version tag publishes stable tags
- **WHEN** CI succeeds on a version tag
- **THEN** `0.2.0`, `0.3.0` and the per-build tags carrying that version are pullable

#### Scenario: A pull request publishes nothing
- **WHEN** CI runs on a pull request
- **THEN** no image is pushed

### Requirement: GPU behavior is verified by manual acceptance
The repository SHALL include a manual acceptance checklist covering the GPU-dependent scenarios, and CI SHALL NOT present its results as GPU verification.

#### Scenario: CI names its coverage
- **WHEN** a CI run finishes
- **THEN** its summary states that coverage is CPU-only and names the manual acceptance checklist for hardware verification

### Requirement: Planning artifacts validate in CI
CI SHALL validate the OpenSpec artifacts strictly on every change, so a change with a malformed requirement cannot merge.

#### Scenario: A requirement without a scenario fails CI
- **WHEN** a change adds a requirement that has no scenario
- **THEN** the CI run fails at the validation step
