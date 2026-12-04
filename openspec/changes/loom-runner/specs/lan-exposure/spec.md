# Spec Delta

## Purpose

Defines how the runner's inference API is published to the LAN through a reverse proxy, keeping the server's unauthenticated administration API off the LAN.

## ADDED Requirements

### Requirement: Only the proxy listens on the LAN
The server container SHALL NOT publish a port to the LAN. The proxy SHALL be the only service with a LAN-facing port, forwarding to the server over the internal network. The published port SHALL be configurable.

#### Scenario: One LAN listener
- **WHEN** the deployment is running and the host's listening sockets are inspected
- **THEN** only the proxy holds a LAN-facing port for the runner

### Requirement: The proxy forwards inference routes only
The proxy SHALL forward the inference endpoints (chat completions, the model list, embeddings, audio and image endpoints) and SHALL reject the administration endpoints (model registration and removal, executable variant management, pool and device trimming). The set of forwarded routes SHALL be configurable without rebuilding the runner image.

#### Scenario: A LAN client chats
- **WHEN** a LAN client posts a chat completion through the proxy
- **THEN** the request is forwarded and the reply arrives

#### Scenario: A LAN client cannot administer
- **WHEN** a LAN client posts to a model registration or variant endpoint through the proxy
- **THEN** the proxy rejects the request without forwarding it

### Requirement: Administration stays reachable from the box
The server's full API SHALL remain reachable from the Strix Halo host itself, through a listener that only the host can reach, so the operator can register models, read status and use the dashboard while the LAN sees only inference routes.

#### Scenario: Registering a model from the box
- **WHEN** the operator posts a model registration from the host itself
- **THEN** it reaches the server and the model appears in the status endpoint

#### Scenario: The same call fails from the LAN
- **WHEN** the same registration call is made from a LAN client through the proxy
- **THEN** it is rejected by the proxy
