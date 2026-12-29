# kata-stack

Installs [Kata Containers](https://katacontainers.io/) 4.x microVM runtimes on
Kubernetes with the official `kata-deploy` Helm chart, and optionally provisions
Karpenter nested-virtualization nodes on AWS EKS.

**API group:** `hops.ops.com.ai`

## What it creates

| Resource | When | Purpose |
|---|---|---|
| Namespace `kata-system` | Always | kata-deploy Helm release namespace |
| Helm Release `kata-deploy` | Always | OCI chart `4.5.0` from `oci://ghcr.io/kata-containers/kata-deploy-charts` |
| RuntimeClass objects | `runtimeClasses.custom` | Stack-managed classes with scheduling and overhead overrides |
| Karpenter `EC2NodeClass` | `karpenter.enabled` | Nested virtualization (`cpuOptions.nestedVirtualization: enabled`) |
| Karpenter `NodePool` | `karpenter.enabled` | Intel `*7i` / `*8i` families for Kata nodes |

By default the chart creates one RuntimeClass per enabled shim. Kata 4.0 made
`runtime-rs` the default: `defaultShim` is `qemu-runtime-rs` on every
architecture that ships a runtime-rs build. The Go runtime remains selectable
(`kata-qemu`) and is deprecated.

## Prerequisites

1. Crossplane with `provider-helm` and `provider-kubernetes`.
2. Nodes that expose hardware virtualization (`/dev/kvm` or `/dev/mshv`).
3. For EKS nested virtualization: **self-managed OSS Karpenter v1.13+**.
   Karpenter added `EC2NodeClass.spec.cpuOptions.nestedVirtualization` in
   v1.13. **EKS Auto Mode is not supported** — Auto Mode `NodeClass` objects
   do not expose `cpuOptions`. Run OSS Karpenter on the cluster, typically via
   [`aws-eks-cluster`](https://github.com/hops-ops/aws-eks-cluster).

## Usage

```yaml
apiVersion: hops.ops.com.ai/v1alpha1
kind: KataStack
metadata:
  name: kata
  namespace: default
spec:
  clusterName: my-cluster
```

This installs kata-deploy `4.5.0` in `kata-system` with chart-default shims and
RuntimeClasses. Workloads opt in with `runtimeClassName: kata-qemu-runtime-rs`
(or another enabled class such as `kata-clh-runtime-rs` or `kata-dragonball`).

## RuntimeClasses

kata-deploy creates RuntimeClasses when `spec.runtimeClasses.enabled` is true
(the default). Set `spec.runtimeClasses.custom` to manage classes from this
stack instead. Custom classes disable chart creation so names do not conflict,
and they can set handler, overhead, and scheduling.

```yaml
spec:
  clusterName: my-cluster
  shims:
    enabled:
    - qemu-runtime-rs
    - clh-runtime-rs
    - dragonball
  defaultShim:
    amd64: clh-runtime-rs
  runtimeClasses:
    custom:
    - name: kata-clh-runtime-rs
      handler: kata-clh-runtime-rs
      overhead:
        podFixed:
          memory: "160Mi"
      scheduling:
        nodeSelector:
          kubernetes.io/arch: amd64
```

## EKS Karpenter nested virtualization

Enable `spec.karpenter` to compose an `EC2NodeClass` with
`cpuOptions.nestedVirtualization: enabled` and a NodePool that targets Intel
`c8i`, `m8i`, `r8i`, `c7i`, `m7i`, and `r7i`. `.metal` sizes stay excluded
unless `includeMetal: true`.

```yaml
spec:
  clusterName: production-cluster
  karpenter:
    enabled: true
    role: production-cluster-node
    instanceFamilies: [c8i, m8i, r8i, c7i, m7i, r7i]
    includeMetal: false
    taint:
      key: kata.hops.ops.com.ai/enabled
      value: "true"
      effect: NoSchedule
```

When Karpenter is enabled the stack:

- labels nodes `kata.hops.ops.com.ai/enabled=true`,
  `katacontainers.io/kata-runtime=true`, and
  `kata-deploy.katacontainers.io/default=true` so Karpenter can satisfy Kata
  RuntimeClass scheduling. kata-deploy 4.5 requires that instance marker, and
  Karpenter will not launch a node unless the NodePool template already has it
- taints them `NoSchedule` with `kata.hops.ops.com.ai/enabled=true`, and uses a
  separate startup taint `kata.hops.ops.com.ai/enabled-not-ready=true:NoSchedule`.
  Karpenter rejects a NodePool that repeats the same taint key and effect in
  both `taints` and `startupTaints`, and then ignores that pool
- loads `kvm` / `kvm_intel` with default EC2NodeClass userData so `/dev/kvm`
  exists on AL2023 nested-virt nodes
- scopes kata-deploy with that node selector and toleration
- defaults `deploymentMode` to `daemonset` so nodes that join after the Helm
  release still receive the runtime

`spec.karpenter.role` is required. Subnet and security-group discovery default
to the tag `karpenter.sh/discovery=<clusterName>`. [`aws-eks-cluster`](https://github.com/hops-ops/aws-eks-cluster)
selects subnets by ID on its own `EC2NodeClass` objects and does not apply that
discovery tag, so set `spec.karpenter.subnetSelectorTerms` and
`spec.karpenter.securityGroupSelectorTerms` when targeting those clusters.

Workloads that use a Kata RuntimeClass must tolerate the nested-virt node
taint (`kata.hops.ops.com.ai/enabled=true:NoSchedule` by default).

## Overrides

`spec.values` merges on top of stack defaults. `spec.overrideAllValues` replaces
them. `spec.nodeSelector`, `spec.tolerations`, `spec.startupTaints`,
`spec.namespace`, and `spec.shims` cover the common kata-deploy knobs.

## Spec reference

| Field | Default | Description |
|---|---|---|
| `clusterName` | required | Target cluster; default ProviderConfig name |
| `namespace` | `kata-system` | Helm release namespace |
| `chartVersion` | `4.5.0` | kata-deploy chart version |
| `deploymentMode` | `job` (`daemonset` with Karpenter) | kata-deploy install mode |
| `defaultShim.amd64` | `qemu-runtime-rs` | Kata 4.x runtime-rs default |
| `runtimeClasses.enabled` | `true` | Chart-created RuntimeClasses |
| `karpenter.enabled` | `false` | Nested-virt EC2NodeClass + NodePool |
| `karpenter.role` | required when enabled | EC2NodeClass IAM node role |
| `karpenter.instanceFamilies` | `c8i,m8i,r8i,c7i,m7i,r7i` | Nested-virt Intel families |
| `karpenter.includeMetal` | `false` | Allow `.metal` instance sizes |

## Status

```yaml
status:
  ready: true
  namespace: kata-system
  releaseName: kata-deploy
  chartVersion: 4.5.0
  deploymentMode: job
  defaultShim: qemu-runtime-rs
  runtimeClassesManagedBy: kata-deploy
  kata:
    ready: true
    namespace: kata-system
    releaseName: kata-deploy
```

## Development

```bash
make render
make validate
make test
```

## E2E

CI creates a real EKS cluster with [`aws-eks-cluster`](https://github.com/hops-ops/aws-eks-cluster)
`v0.10.1` and self-managed OSS Karpenter, applies KataStack with
`karpenter.enabled: true`, and waits for a verification Job. That Job:

1. Starts a pod with `runtimeClassName: kata-qemu-runtime-rs`. The pending pod
   is what asks Karpenter to provision a nested-virt node from NodePool
   `hops-kata` (Intel `*7i` / `*8i`, `cpuOptions.nestedVirtualization: enabled`).
2. Requires the pod to complete on that node.
3. Compares the guest `uname -r` to the host node's `status.nodeInfo.kernelVersion`.

The test fails if the pod never schedules, if Karpenter does not create the
nested-virt node, or if the guest kernel matches the host kernel (the runc
fallback case). Kata guest kernels are distinct from the AL2023 host kernel;
that difference is the microVM isolation evidence.

The `hops-github-actions` role session lasts 2 hours, so the e2e test and
ordered cleanup are capped to finish inside that window. The e2e gives
`provider-helm` the same AWS credentials through a `DeploymentRuntimeConfig`
so the Karpenter chart pull from `public.ecr.aws` is authenticated. A
leftover-cleanup job then re-assumes the role and deletes any remaining
`e2e-kata-<digits>` clusters and nodes, skipping a cluster whose workflow run
is still in progress, and retries the cluster list for up to 2 minutes.

```bash
make e2e
```

## License

Apache-2.0
