# systemd-cri (Go rewrite)

This is the Go rewrite of systemd-cri. It is a CRI implementation that depends only on systemd at runtime and manages pods/containers via systemd D-Bus.

## Layout
- `cmd/systemd-cri` - main binary
- `internal/cri` - CRI gRPC services
- `internal/systemd` - systemd D-Bus wrapper
- `internal/store` - embedded KV store (bbolt)
- `legacy-zig/` - previous Zig implementation (archived)

## Build (WIP)
```
go build ./cmd/systemd-cri
```

## Integration tests

GitHub Actions runs the CRI integration test in a NixOS VM. The test uses a
VM-local registry and a BusyBox image built by Nix. It exercises pod creation,
image pull, state recovery after restarting the daemon, and container startup
and cleanup through `crictl` and systemd.

Run the same check on an x86_64 Linux host with Nix and KVM:

```sh
nix build -L .#checks.x86_64-linux.integration
```
