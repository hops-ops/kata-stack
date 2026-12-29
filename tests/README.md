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
The verification Job creates the Kata pod first so Karpenter provisions a
`hops-kata` node. The NodePool labels that node with the kata-deploy 4.5
RuntimeClass selectors, including `kata-deploy.katacontainers.io/default=true`.
The Job fails if no `hops-kata` NodeClaim exists 10 minutes after the probe
pod is created, or if the guest kernel (`uname -r`) matches the host node
kernel. Before it exits, the Job prints its own pod, the probe, events,
NodePool and NodeClaim status, and Karpenter controller logs. `provider-helm` receives the e2e
AWS credentials so chart pulls from `public.ecr.aws` are authenticated.

```bash
make e2e
```
