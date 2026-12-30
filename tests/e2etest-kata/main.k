import base64
import file
import datetime
import math
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# ==============================================================================
# E2E Test for KataStack
#
# Stands up hops-ops/aws-eks-cluster (OSS Karpenter on Fargate), applies
# KataStack with nested-virtualization nodes enabled, then proves a pod with
# runtimeClassName kata-qemu-runtime-rs boots inside a Kata microVM.
#
# The verification Job fails if the guest kernel matches the host node kernel,
# which is what happens when the runtime falls back to runc.
#
# Run: make e2e
# ==============================================================================
_creds = file.read("secrets/aws-creds")
_base64_creds = base64.encode(_creds)
_aws_access_key_id = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_access_key_id")][0]
_aws_secret_access_key = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_secret_access_key")][0]
_aws_session_token = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_session_token")][0]
_region = file.read("env/AWS_REGION").strip()
_account_id = file.read("env/AWS_ACCOUNT_ID").strip()
_admin_role_arn = file.read("env/ADMIN_ROLE_ARN").strip()
_github_run_id = file.read("env/GITHUB_RUN_ID").strip()
_private_subnet_ids = [
    file.read("env/PRIVATE_SUBNET_ID_A").strip()
    file.read("env/PRIVATE_SUBNET_ID_B").strip()
]

_now = str(int(math.floor(datetime.ticks())))
_test_name = "e2e-kata-" + _now
_namespace = "default"
_probe_ns = "kata-e2e"
_runtime_class = "kata-qemu-runtime-rs"
_node_pool = "hops-kata"

_verify_script = "KARPENTER_NS=" + _test_name + "\n" + """
set -eu

dump_diagnostics() {
  {
    echo "=== verify job pod ==="
    kubectl get pod -n kata-e2e -l batch.kubernetes.io/job-name=kata-microvm-verify -o wide || true
    kubectl describe pod -n kata-e2e -l batch.kubernetes.io/job-name=kata-microvm-verify || true
    kubectl logs -n kata-e2e -l batch.kubernetes.io/job-name=kata-microvm-verify --tail=200 || true
    echo "=== probe pod ==="
    kubectl get pod kata-microvm-probe -n kata-e2e -o wide || true
    kubectl describe pod kata-microvm-probe -n kata-e2e || true
    kubectl logs kata-microvm-probe -n kata-e2e || true
    echo "=== events ==="
    kubectl get events -n kata-e2e --sort-by=.lastTimestamp || true
    echo "=== nodes ==="
    kubectl get nodes -L kata-deploy.katacontainers.io/default,katacontainers.io/kata-runtime,kata.hops.ops.com.ai/enabled,karpenter.sh/nodepool,kubernetes.io/arch -o wide || true
    echo "=== nodepool ==="
    kubectl get nodepool hops-kata -o yaml || true
    kubectl describe nodepool hops-kata || true
    echo "=== nodeclaims ==="
    kubectl get nodeclaim -o wide || true
    kubectl get nodeclaim -l karpenter.sh/nodepool=hops-kata -o yaml || true
    echo "=== karpenter logs ==="
    kubectl get pods -n "$KARPENTER_NS" -o wide || true
    kubectl logs -n "$KARPENTER_NS" -l app.kubernetes.io/name=karpenter --tail=200 || true
  } | tee /tmp/kata-e2e-diagnostics.txt
  kubectl create configmap kata-e2e-diagnostics -n kata-e2e --from-file=report=/tmp/kata-e2e-diagnostics.txt --dry-run=client -o yaml | kubectl apply -f - || true
}

echo "waiting for RuntimeClass kata-qemu-runtime-rs"
i=0
while [ "$i" -lt 240 ]; do
  if kubectl get runtimeclass kata-qemu-runtime-rs >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
  sleep 5
done
if ! kubectl get runtimeclass kata-qemu-runtime-rs; then
  echo "FAIL: RuntimeClass kata-qemu-runtime-rs was not created"
  dump_diagnostics
  exit 1
fi

# Create the Kata pod first. kata-deploy runs as a DaemonSet and does not
# create pending pods until a matching node exists, so Karpenter will not
# provision a hops-kata node until this unschedulable pod asks for one.
echo "creating Kata microVM probe pod"
kubectl delete pod kata-microvm-probe -n kata-e2e --ignore-not-found --wait=true >/dev/null 2>&1 || true
cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: kata-microvm-probe
  namespace: kata-e2e
  labels:
    app: kata-microvm-probe
spec:
  restartPolicy: Never
  runtimeClassName: kata-qemu-runtime-rs
  nodeSelector:
    kata.hops.ops.com.ai/enabled: "true"
  tolerations:
  - key: kata.hops.ops.com.ai/enabled
    operator: Equal
    value: "true"
    effect: NoSchedule
  containers:
  - name: probe
    image: docker.io/library/busybox:1.37.0
    imagePullPolicy: IfNotPresent
    command:
    - sh
    - -c
    - |
      set -eu
      echo "GUEST_UNAME=$(uname -a)"
      echo "GUEST_KERNEL=$(uname -r)"
      echo "GUEST_VERSION=$(cat /proc/version)"
    resources:
      requests:
        cpu: 100m
        memory: 128Mi
      limits:
        cpu: 500m
        memory: 256Mi
EOF

echo "waiting for Kata probe pod to complete"
i=0
PHASE=""
while [ "$i" -lt 360 ]; do
  PHASE=$(kubectl get pod kata-microvm-probe -n kata-e2e -o jsonpath='{.status.phase}' 2>/dev/null || true)
  if [ "$PHASE" = "Succeeded" ] || [ "$PHASE" = "Failed" ]; then
    break
  fi
  if [ "$i" -eq 120 ]; then
    CLAIMS=$(kubectl get nodeclaim -l karpenter.sh/nodepool=hops-kata --no-headers 2>/dev/null | wc -l | tr -d ' ')
    if [ "$CLAIMS" = "0" ]; then
      echo "FAIL: no hops-kata NodeClaim 10 minutes after the probe pod was created"
      dump_diagnostics
      exit 1
    fi
  fi
  if [ $((i % 12)) -eq 0 ]; then
    echo "probe phase=$PHASE"
    kubectl get runtimeclass kata-qemu-runtime-rs -o jsonpath='{.scheduling}' || true
    echo
    kubectl get nodeclaim -l karpenter.sh/nodepool=hops-kata -o wide || true
    kubectl get events -n kata-e2e --sort-by=.lastTimestamp | tail -n 20 || true
  fi
  i=$((i + 1))
  sleep 5
done

dump_diagnostics

if [ "$PHASE" != "Succeeded" ]; then
  echo "FAIL: Kata probe pod did not complete successfully (phase=$PHASE)"
  kubectl get pods -n kata-system -o wide || true
  kubectl get ds,jobs -n kata-system || true
  exit 1
fi

RUNTIME_CLASS=$(kubectl get pod kata-microvm-probe -n kata-e2e -o jsonpath='{.spec.runtimeClassName}')
POD_NODE=$(kubectl get pod kata-microvm-probe -n kata-e2e -o jsonpath='{.spec.nodeName}')
GUEST_KERNEL=$(kubectl logs kata-microvm-probe -n kata-e2e | sed -n 's/^GUEST_KERNEL=//p' | tail -n 1)
HOST_KERNEL=$(kubectl get node "$POD_NODE" -o jsonpath='{.status.nodeInfo.kernelVersion}')
NODE_POOL=$(kubectl get node "$POD_NODE" -o jsonpath='{.metadata.labels.karpenter\\.sh/nodepool}')
INSTANCE_TYPE=$(kubectl get node "$POD_NODE" -o jsonpath='{.metadata.labels.node\\.kubernetes\\.io/instance-type}')

echo "RUNTIME_CLASS=$RUNTIME_CLASS"
echo "POD_NODE=$POD_NODE"
echo "NODE_POOL=$NODE_POOL"
echo "INSTANCE_TYPE=$INSTANCE_TYPE"
echo "HOST_KERNEL=$HOST_KERNEL"
echo "GUEST_KERNEL=$GUEST_KERNEL"

if [ "$NODE_POOL" != "hops-kata" ]; then
  echo "FAIL: probe pod did not land on a hops-kata nested-virt node"
  exit 1
fi

if [ "$RUNTIME_CLASS" != "kata-qemu-runtime-rs" ]; then
  echo "FAIL: probe pod runtimeClassName is not kata-qemu-runtime-rs"
  exit 1
fi
if [ -z "$GUEST_KERNEL" ] || [ -z "$HOST_KERNEL" ]; then
  echo "FAIL: missing guest or host kernel version"
  exit 1
fi
if [ "$GUEST_KERNEL" = "$HOST_KERNEL" ]; then
  echo "FAIL: guest kernel matches host kernel; pod fell back to runc"
  exit 1
fi
case "$GUEST_KERNEL" in
  *amzn*)
    echo "FAIL: guest kernel looks like the AL2023 host kernel; pod fell back to runc"
    exit 1
    ;;
esac

echo "PASS: Kata microVM isolation confirmed"
echo "EVIDENCE host=$HOST_KERNEL guest=$GUEST_KERNEL runtimeClass=$RUNTIME_CLASS node=$POD_NODE pool=$NODE_POOL instance=$INSTANCE_TYPE"
"""

_items = [
    metav1alpha1.E2ETest {
        metadata.name = "kata-e2e"
        spec = {
            crossplane = {
                autoUpgrade.channel = "Rapid"
            }
            defaultConditions = ["Ready"]
            timeoutSeconds = 3600
            cleanupTimeoutSeconds = 1500
            setupTimeoutSeconds = 900
            skipDelete = False
            initResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {
                        name = "provider-helm-aws"
                        namespace = "crossplane-system"
                    }
                    data = {
                        AWS_ACCESS_KEY_ID = base64.encode(_aws_access_key_id)
                        AWS_SECRET_ACCESS_KEY = base64.encode(_aws_secret_access_key)
                        AWS_SESSION_TOKEN = base64.encode(_aws_session_token)
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "provider-helm-public-ecr"
                    spec.deploymentTemplate.spec = {
                        selector.matchLabels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.metadata.labels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.spec.containers = [
                        {
                            name = "package-runtime"
                            env = [
                                {
                                    name = "AWS_ACCESS_KEY_ID"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_ACCESS_KEY_ID"}
                                }
                                {
                                    name = "AWS_SECRET_ACCESS_KEY"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SECRET_ACCESS_KEY"}
                                }
                                {
                                    name = "AWS_SESSION_TOKEN"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SESSION_TOKEN"}
                                }
                                {name = "AWS_REGION", value = "us-east-1"}
                                {name = "AWS_DEFAULT_REGION", value = "us-east-1"}
                                {name = "AWS_EC2_METADATA_DISABLED", value = "true"}
                            ]
                        }
                        ]
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "aws-eks-cluster"
                    spec.package = "ghcr.io/hops-ops/aws-eks-cluster:v0.10.1"
                }
            ]
            extraResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {
                        name = "aws-creds"
                        namespace = _namespace
                    }
                    data = {
                        creds = _base64_creds
                    }
                }
                {
                    apiVersion = "aws.m.upbound.io/v1beta1"
                    kind = "ProviderConfig"
                    metadata = {
                        name = "default"
                        namespace = _namespace
                    }
                    spec = {
                        credentials = {
                            source = "Secret"
                            secretRef = {
                                namespace = _namespace
                                name = "aws-creds"
                                key = "creds"
                            }
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "ProviderConfig"
                    metadata = {
                        name = "default"
                        namespace = "default"
                    }
                    spec = {
                        credentials = {
                            source = "InjectedIdentity"
                        }
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec.serviceAccountTemplate.metadata.name = "crossplane-contrib-provider-kubernetes"
                }
                {
                    apiVersion = "v1"
                    kind = "ServiceAccount"
                    metadata = {
                        name = "crossplane-contrib-provider-kubernetes"
                        namespace = "crossplane-system"
                    }
                }
                {
                    apiVersion = "rbac.authorization.k8s.io/v1"
                    kind = "ClusterRoleBinding"
                    metadata.name = "crossplane-contrib-provider-kubernetes-admin"
                    roleRef = {
                        apiGroup = "rbac.authorization.k8s.io"
                        kind = "ClusterRole"
                        name = "cluster-admin"
                    }
                    subjects = [
                        {
                            kind = "ServiceAccount"
                            name = "crossplane-contrib-provider-kubernetes"
                            namespace = "crossplane-system"
                        }
                    ]
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-kubernetes:v1.2.0"
                        runtimeConfigRef.name = "crossplane-contrib-provider-kubernetes"
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-helm"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-helm:v1.6.0"
                        runtimeConfigRef.name = "provider-helm-public-ecr"
                    }
                }
                {
                    apiVersion = "aws.hops.ops.com.ai/v1alpha1"
                    kind = "EKSCluster"
                    metadata = {
                        name = _test_name
                        namespace = _namespace
                    }
                    spec = {
                        adminRoleArn = _admin_role_arn
                        clusterName = _test_name
                        region = _region
                        accountId = _account_id
                        version = "1.36"
                        subnetIds = _private_subnet_ids
                        providerConfigRef = {
                            name = "default"
                            kind = "ProviderConfig"
                        }
                        kubernetesProviderConfigRef = {
                            name = "default"
                            kind = "ProviderConfig"
                        }
                        tags = {
                            e2etest = "true"
                            "test-run" = _now
                            "github-run-id" = _github_run_id
                            repo = "https://github.com/hops-ops/kata-stack"
                        }
                        publicAccess = True
                        oidc.enabled = True
                        fargate = {
                            enabled = True
                            profileName = "a-bootstrap"
                            subnetIds = [_private_subnet_ids[0]]
                        }
                        karpenter = {
                            enabled = True
                            nodePools.default.limits = {
                                cpu = "4"
                                memory = "16Gi"
                            }
                        }
                    }
                }
            ]
            manifests = [
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "KataStack"
                    metadata = {
                        name = "kata"
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        namespace = "kata-system"
                        labels = {
                            "hops.ops.com.ai/e2etest" = "true"
                            "hops.ops.com.ai/test-run" = _now
                        }
                        karpenter = {
                            enabled = True
                            role = _test_name + "-node"
                            clusterName = _test_name
                            nodePoolName = _node_pool
                            instanceFamilies = ["c8i", "m8i", "r8i", "c7i", "m7i", "r7i"]
                            includeMetal = False
                            capacityTypes = ["on-demand"]
                            minCPU = 2
                            limits = {
                                cpu = "8"
                                memory = "32Gi"
                            }
                            subnetSelectorTerms = [
                                {id = _private_subnet_ids[0]}
                                {id = _private_subnet_ids[1]}
                            ]
                            securityGroupSelectorTerms = [
                                {
                                    tags = {
                                        "aws:eks:cluster-name" = _test_name
                                    }
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "kata-e2e-namespace"
                        namespace = _namespace
                    }
                    spec = {
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "Namespace"
                            metadata.name = _probe_ns
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "kata-e2e-sa"
                        namespace = _namespace
                    }
                    spec = {
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ServiceAccount"
                            metadata = {
                                name = "kata-e2e"
                                namespace = _probe_ns
                            }
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "kata-e2e-role"
                        namespace = _namespace
                    }
                    spec = {
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRole"
                            metadata.name = "kata-e2e"
                            rules = [
                                {
                                    apiGroups = [""]
                                    resources = ["pods", "pods/log", "nodes", "namespaces", "events", "configmaps"]
                                    verbs = ["get", "list", "watch", "create", "delete"]
                                }
                                {
                                    apiGroups = ["node.k8s.io"]
                                    resources = ["runtimeclasses"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["karpenter.sh"]
                                    resources = ["nodepools", "nodeclaims"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["karpenter.k8s.aws"]
                                    resources = ["ec2nodeclasses"]
                                    verbs = ["get", "list"]
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "kata-e2e-rolebinding"
                        namespace = _namespace
                    }
                    spec = {
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRoleBinding"
                            metadata.name = "kata-e2e"
                            roleRef = {
                                apiGroup = "rbac.authorization.k8s.io"
                                kind = "ClusterRole"
                                name = "kata-e2e"
                            }
                            subjects = [
                                {
                                    kind = "ServiceAccount"
                                    name = "kata-e2e"
                                    namespace = _probe_ns
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "kata-e2e-verify"
                        namespace = _namespace
                    }
                    spec = {
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        readiness = {
                            policy = "DeriveFromCelQuery"
                            celQuery = "has(object.status.succeeded) && object.status.succeeded >= 1"
                        }
                        forProvider.manifest = {
                            apiVersion = "batch/v1"
                            kind = "Job"
                            metadata = {
                                name = "kata-microvm-verify"
                                namespace = _probe_ns
                            }
                            spec = {
                                backoffLimit = 0
                                activeDeadlineSeconds = 4200
                                template = {
                                    spec = {
                                        serviceAccountName = "kata-e2e"
                                        restartPolicy = "Never"
                                        containers = [
                                            {
                                                name = "verify"
                                                image = "docker.io/alpine/k8s:1.33.4"
                                                imagePullPolicy = "IfNotPresent"
                                                command = ["sh", "-c", _verify_script]
                                                resources = {
                                                    requests = {
                                                        cpu = "100m"
                                                        memory = "128Mi"
                                                    }
                                                    limits = {
                                                        cpu = "500m"
                                                        memory = "256Mi"
                                                    }
                                                }
                                            }
                                        ]
                                    }
                                }
                            }
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "kata-e2e-diagnostics"
                        namespace = _namespace
                    }
                    spec = {
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        managementPolicies = ["Observe"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ConfigMap"
                            metadata = {
                                name = "kata-e2e-diagnostics"
                                namespace = _probe_ns
                            }
                        }
                    }
                }
            ]
        }
    }
]

items = _items
