# Tests

## Unit Tests (test-render)

Validates composition logic without deploying resources.

```bash
make render
make validate
make test
```

## E2E Tests (e2etest-kata)

Kubernetes-only install of KataStack with Karpenter disabled. Nested
virtualization is not required for the Helm release to become Ready on a
cluster that can schedule privileged kata-deploy pods.

```bash
make e2e
```
