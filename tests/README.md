# Tests

## Unit Tests (test-render)

Validates composition logic without deploying resources.

```bash
make render
make validate
make test
```

## E2E Tests (e2etest-kata)

Creates an EKS cluster with OSS Karpenter, installs KataStack with nested-virt
nodes enabled, and proves a `kata-qemu-runtime-rs` pod boots in a Kata microVM.
The verification Job fails if Karpenter does not provision a `hops-kata` node
or if the guest kernel (`uname -r`) matches the host node kernel.

```bash
make e2e
```
