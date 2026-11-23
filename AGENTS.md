# AGENTS.md

## Purpose and scope

This repository is a Go playground for understanding gRPC-Go and preparing for upstream contributions. Build small, observable experiments around public gRPC extension points, then trace the behavior into `grpc-go` source. The project uses gRPC-Go for Protobuf, HTTP/2, transport, flow control, and connection management; it does not reimplement them.

The completed project covers all four RPC shapes, a custom resolver, two custom load balancers, an xDS mode, interceptors, service config, deadlines, cancellation, retry, health checking, metadata, rich errors, TLS, reflection, custom message compression, streaming backpressure, and graceful shutdown. Hedging is out of scope.

This file is an implementation guide, not a request to scaffold every planned directory at once. Keep each change focused and runnable. Maintain a human-facing README with setup, commands, and observed behavior.

## Repository map

Create these areas as the work requires them:

- `api/v1/`: source `.proto` files; generated Go code belongs in `gen/` and is committed.
- `pkg/resolver/`: the `playground:///` resolver and dynamic endpoint updates.
- `pkg/balancer/`: static weighted round robin and power-of-two-choices policies.
- `pkg/interceptor/`: client and server logging, metadata, recovery, and bounded request handling.
- `pkg/compression/`: a custom `encoding.Compressor` for message compression.
- `pkg/errors/`: status codes and safe rich error details.
- `cmd/server/`, `cmd/client/`: runnable data-plane demos.
- `cmd/management/`: a local xDS management server; use a maintained Go xDS control-plane library rather than implementing xDS wire protocols.
- `test/integration/`: cross-component tests. Keep narrow unit tests beside their packages.
- `docs/`: concise source-tracing notes and experiment results.

Keep this playground separate from the `grpc-go` source checkout. Do not modify gRPC-Go internals as part of playground features. Read the version of gRPC-Go selected by this module; API examples from other revisions may differ.

## Architecture and experiment modes

The service exposes:

1. `UnaryPing`: routing, identity, metadata, status, latency, deadlines, and retry.
2. `StreamTokens`: server streaming, slow readers, flow control, and cancellation.
3. `UploadTelemetry`: client streaming and aggregation.
4. `BiDiChannel`: concurrent send/receive and mid-stream cancellation.

Each backend returns a stable node ID. The client reports per-node request counts, errors, latency, and retry attempts where applicable. Inject delay and failures through explicit demo controls, not by changing the transport implementation.

Support two independent discovery modes:

- `playground:///worker-cluster`: a custom resolver publishes endpoint addresses and typed attributes such as weight, zone, and node ID. Adding or removing a node updates the running client.
- `xds:///worker-service`: a local management server supplies bootstrap-backed xDS resources and dynamic backend/routing updates. Demonstrate resource changes without restarting the client. Keep management-plane and data-plane connections distinguishable in logs and tests. Cover the LDS/RDS/CDS/EDS resources used by the demo rather than implementing the xDS protocol.

For the custom resolver mode, compare built-in `round_robin` with these policies:

- `playground_weighted_rr`: fixed resolver-provided weights; a 3:1:1 configuration should distribute approximately 60:20:20 over a sufficiently large sample. Use an immutable picker schedule and an atomic index if that fits the implementation.
- `p2c_least_loaded`: sample two distinct ready choices, compare in-flight RPCs, and use observed latency as a tie-breaker or a documented part of the score. Make startup exploration and latency updates explicit. Count a streaming RPC as in flight until it ends.

Do not require the custom policies to run inside the xDS policy tree unless a specific experiment needs and tests that composition. xDS already controls its own routing and balancing behavior.

## gRPC behavior to demonstrate

- Observe channel connectivity states and compare fail-fast calls with WaitForReady.
- Propagate deadlines and cancellation through a client -> server A -> server B call; stop application work when its context is canceled.
- Configure built-in gRPC retry for a safe unary method through service config. Record call count separately from server attempt count. Avoid stacking an interceptor retry policy on the same method. Do not retry non-idempotent work automatically.
- Register the gRPC health service and enable client-side health checking in a test. Verify that `NOT_SERVING` changes routing without deleting the endpoint.
- Exercise incoming/outgoing metadata, response headers, trailers, status codes, and rich error details. Do not return server stack traces or sensitive implementation details to clients.
- Provide TLS with test certificates and a per-RPC credential example. Verify successful authentication and a server-name mismatch.
- Register server reflection. Verify service discovery and a call made without supplying the `.proto` file to the client tool.
- Support identity, built-in gzip, and a custom message compressor. Implement the `encoding.Compressor` contract, register it at startup on both peers, and select it with `grpc.UseCompressor`. Test unary and streaming round trips, unsupported encoding, and compressible versus incompressible payloads. Keep Protobuf as the message codec.
- Demonstrate graceful shutdown: reject new work, drain existing RPCs, then force stop after a bounded timeout if needed. An in-progress stream need not fail merely because draining begins.

## Engineering rules

- Prefer public gRPC-Go APIs and standard Go patterns. Do not depend on `google.golang.org/grpc/internal` from this separate module.
- Use `grpc.NewClient` for clients. Remember that creating a client does not prove connectivity; tests must wait for an observed condition.
- Use typed keys for resolver attributes and context values. Treat resolver updates and picker snapshots as immutable after publication.
- `Picker.Pick` can run concurrently. Keep its state race-free and inexpensive, but do not force lock-free designs where they make correctness harder. Use a mutex for infrequent updates when appropriate.
- `balancer.DoneInfo` has no RTT field. Capture a start time at pick time and measure in `PickResult.Done`. For streaming RPCs, this measures whole-stream lifetime, not per-message latency.
- Keep retry, timeout, and status behavior in gRPC-native mechanisms where possible; interceptors should provide cross-cutting application behavior.
- Make goroutine ownership and shutdown explicit. `Close`, cancellation, and server shutdown must release resources. Never use fixed sleeps as a synchronization mechanism in tests.
- Use structured logs with method, node ID, request ID, status, and duration. Avoid logging tokens, credentials, or full message bodies by default.
- Register global resolvers, balancers, and compressors at startup. Avoid registering or replacing them concurrently with RPCs or tests.
- Keep dependencies focused. A local Go xDS management server may use a maintained control-plane library; Kubernetes, Docker, and an external control-plane service are not required.

## Build and verification

Keep `go.mod`, `buf.yaml`, `buf.gen.yaml`, and the Makefile accurate as the repository grows. Generated code is committed so `go build ./...` works after clone. Document required tool versions and exact setup in the README.

Run the checks relevant to a change, and run the full suite before declaring the project complete:

```sh
buf lint
go build ./...
go test ./...
go test -race -count=1 ./...
```

Use `bufconn` for ordinary in-process RPC tests. xDS integration tests may bind dynamically allocated loopback ports when separate management and data-plane connections require them; never hard-code ports in tests. Clean up listeners, clients, servers, and goroutines with `t.Cleanup` or equivalent. Use event-based synchronization or bounded polling instead of timing assumptions. Add leak checks where tests create background goroutines.

Test behavior rather than implementation details:

- Weighted distribution has a documented sample size and tolerance.
- P2C tests use enough concurrent traffic and a defined warm-up; sampling must not select the same slow node twice in one comparison.
- Resolver and xDS tests wait for an observed routing update rather than asserting that it occurs within an arbitrary 100 ms.
- Backpressure tests observe sender blocking or bounded progress; avoid platform-dependent memory assertions.
- Cancellation tests verify that handlers exit and no goroutine remains stuck.
- GOAWAY/graceful-stop tests distinguish existing streams from new RPCs.
- Compression tests check data integrity and negotiation, not a fixed compression ratio across all inputs.

## Source study and completion criteria

For each experiment, record: the observable result, the public API involved, and the gRPC-Go function or package that explains it. Start with `balancer/roundrobin`, `balancer/endpointsharding`, `balancer/base`, `resolver/resolver.go`, `clientconn.go`, `stream.go`, `internal/transport`, `reflection`, and `encoding`. Consult the source version in the module dependency.

The project is complete when the CLI can demonstrate both discovery modes, all four RPC shapes, all three compression modes, TLS, reflection, health-driven routing, deadline/cancellation propagation, gRPC retry, weighted distribution, P2C slow-node avoidance, streaming backpressure, and graceful shutdown; automated tests cover their core behavior and pass with the race detector. The README explains how to reproduce the demos and the docs connect the results to gRPC-Go source. Select an upstream issue only after the related internals are understood; contributing upstream is a subsequent task, not a hidden completion gate for this repository.
