# Spec Delta

## Purpose

Defines how the runner serves fetched packages: process lifecycle, readiness, health and the passing-through of a model card's own serving flags.

## ADDED Requirements

### Requirement: A fetched package is served on the AMD GPU
Given a fetched package directory in the models storage, the server SHALL start on the AMD GPU device, or on the device the caller supplies, and serve the package's retained preset over its OpenAI-compatible HTTP API on an internal listener. Readiness SHALL be observable through the status endpoints before the first request.

#### Scenario: The model becomes ready
- **WHEN** the server starts with a fetched package
- **THEN** the status endpoint reports the model's registration as ready and a chat completion request succeeds

#### Scenario: A preparation failure stays visible
- **WHEN** a package fails to prepare, for example a missing program file
- **THEN** the status endpoint reports the failure and its diagnostic while the server keeps running

### Requirement: A card's serve flags pass through unchanged
When serve arguments accompany a model (the card's documented Quick start), the runner SHALL pass them to `loom-serve` verbatim. The runner's own defaults SHALL apply only where the caller supplied none.

#### Scenario: Card flags override runner defaults
- **WHEN** a card's Quick start specifies fixed pool backing and the runner default would differ
- **THEN** the running server uses fixed backing and the recorded command line shows the card's flags verbatim

#### Scenario: A flag the pinned SDK rejects fails loudly
- **WHEN** a card's flags include an option the pinned SDK version no longer accepts, for example `--parameter_mode=preload` on 0.3.0
- **THEN** startup fails with the SDK's own diagnostic and the documented remedy is to drop the flag or switch image tags

### Requirement: Shutdown drains accepted work
On SIGTERM the server SHALL stop admission and let accepted requests finish before exiting. The run recipe SHALL NOT impose a kill timeout that frees device memory while requests are in flight.

#### Scenario: Stopping during a request
- **WHEN** SIGTERM arrives while a chat request is streaming
- **THEN** the request completes, the process exits afterwards, and no device teardown error is logged

### Requirement: The server reports health for supervision
The runner SHALL expose the SDK's health and readiness endpoints to its supervisor, so the service can be health-checked and restarted automatically.

#### Scenario: The health check turns healthy
- **WHEN** the server finishes startup
- **THEN** the readiness endpoint returns success and the run recipe's health check reports healthy
