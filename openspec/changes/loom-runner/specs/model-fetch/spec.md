# Spec Delta

## Purpose

Defines how a published Loom model package becomes a self-contained installation in the runner's models storage, independent of Hugging Face credentials once installed.

## ADDED Requirements

### Requirement: Fetching uses the SDK's own fetcher
Models SHALL be installed with `loom-fetch`, so publisher locks are honored (size and SHA-256 verification) and preset selection behaves as documented. Ad-hoc downloads into the models storage SHALL NOT be part of the runner's interface.

#### Scenario: A corrupted source file is rejected
- **WHEN** a package's source file fails the publisher's lock verification during fetch
- **THEN** the fetch fails and no model card is published for it

### Requirement: Fetch runs in a short-lived runner container
Fetching SHALL run as a one-off container from the runner image with the models storage and the Hugging Face cache mounted, so it does not depend on the host's Python or tooling. Hugging Face credentials SHALL be supplied to that container only, and only for the duration of the fetch.

#### Scenario: Serving needs no credentials
- **GIVEN** a package was fetched while a token was available to the fetch container
- **WHEN** the server container starts later, with no token and no network
- **THEN** it loads the fetched package from the models storage

#### Scenario: A gated package says what it needs
- **WHEN** a fetch targets a gated package the account has not been granted
- **THEN** the fetch fails with the access instructions rather than waiting silently

### Requirement: Weight files are shared, not duplicated
The models storage and the Hugging Face cache SHALL be placed on the same filesystem, so `loom-fetch` can share weight files between the cache and installations instead of copying them.

#### Scenario: A repeated fetch downloads nothing
- **WHEN** a package is fetched again after its weights are already in the cache
- **THEN** the fetch completes without downloading those weights again

### Requirement: The data directory is checked before use
Before fetching or serving, the runner SHALL verify that the data directory exists and is writable by the container user, and SHALL refuse to start, naming the fix, when it is not. A missing directory is created by the operator, because a container runtime would otherwise create it owned by root.

#### Scenario: Missing data directory
- **WHEN** a fetch or serve starts and the data directory does not exist
- **THEN** the runner refuses to start and names the directory to create and who should own it

#### Scenario: Directory not writable by the container user
- **GIVEN** the data directory exists but is not writable by the container user
- **WHEN** a fetch starts
- **THEN** the runner refuses to start and names the ownership fix
