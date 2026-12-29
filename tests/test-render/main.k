import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# ==============================================================================
# Unit tests for KataStack XRD
# ==============================================================================
_items = [
    # ==========================================================================
    # Test 1: minimal claim renders kata-deploy with runtime-rs defaults and
    # does not compose Karpenter resources.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "minimal-renders-kata-deploy"
        spec = {
            compositionPath = "apis/katastacks/composition.yaml"
            xrdPath = "apis/katastacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = {
                apiVersion = "hops.ops.com.ai/v1alpha1"
                kind = "KataStack"
                metadata.name = "test"
                spec.clusterName = "my-cluster"
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "test-namespace"
                    spec.forProvider.manifest.metadata.name = "kata-system"
                }
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "kata-deploy"
                    spec.forProvider = {
                        chart = {
                            name = "kata-deploy"
                            repository = "oci://ghcr.io/kata-containers/kata-deploy-charts"
                            # renovate: datasource=docker depName=kata-containers/kata-deploy-charts/kata-deploy registryUrl=ghcr.io
                            version = "4.5.0"
                        }
                        namespace = "kata-system"
                        values = {
                            deploymentMode = "job"
                            defaultShim.amd64 = "qemu-runtime-rs"
                            runtimeClasses = {
                                enabled = True
                                createDefault = False
                                overheadEnabled = True
                            }
                        }
                    }
                    spec.providerConfigRef.name = "my-cluster"
                }
            ]
        }
    }
    # ==========================================================================
    # Test 2: EKS Karpenter nested-virt example composes EC2NodeClass + NodePool
    # and scopes kata-deploy to the nested-virt nodes.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "eks-karpenter-nested-virt"
        spec = {
            compositionPath = "apis/katastacks/composition.yaml"
            xrdPath = "apis/katastacks/definition.yaml"
            xrPath = "examples/katastacks/eks-karpenter.yaml"
            timeoutSeconds = 60
            validate = False
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "kata-ec2nodeclass"
                    spec.forProvider.manifest = {
                        kind = "EC2NodeClass"
                        metadata.name = "hops-kata-nested-virt"
                        spec = {
                            role = "production-cluster-node"
                            cpuOptions.nestedVirtualization = "enabled"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "kata-nodepool"
                    spec.forProvider.manifest = {
                        kind = "NodePool"
                        metadata.name = "hops-kata"
                        spec.template = {
                            metadata.labels = {
                                "kata.hops.ops.com.ai/enabled" = "true"
                                "katacontainers.io/kata-runtime" = "true"
                                "kata-deploy.katacontainers.io/default" = "true"
                            }
                            spec.nodeClassRef = {
                                group = "karpenter.k8s.aws"
                                kind = "EC2NodeClass"
                                name = "hops-kata-nested-virt"
                            }
                            spec.taints = [
                                {
                                    key = "kata.hops.ops.com.ai/enabled"
                                    value = "true"
                                    effect = "NoSchedule"
                                }
                            ]
                            spec.startupTaints = [
                                {
                                    key = "kata.hops.ops.com.ai/enabled-not-ready"
                                    value = "true"
                                    effect = "NoSchedule"
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "kata-deploy"
                    spec.forProvider.values = {
                        deploymentMode = "daemonset"
                        nodeSelector = {
                            "kata.hops.ops.com.ai/enabled" = "true"
                        }
                        startupTaints = ["kata.hops.ops.com.ai/enabled-not-ready:NoSchedule"]
                    }
                }
            ]
        }
    }
    # ==========================================================================
    # Test 3: custom shims disable the unused runtimes and keep runtime-rs.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "custom-shims-and-runtimeclasses"
        spec = {
            compositionPath = "apis/katastacks/composition.yaml"
            xrdPath = "apis/katastacks/definition.yaml"
            xrPath = "examples/katastacks/custom-shims.yaml"
            timeoutSeconds = 60
            validate = False
            assertResources = [
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "kata-deploy"
                    spec.forProvider.values = {
                        defaultShim.amd64 = "clh-runtime-rs"
                        runtimeClasses.enabled = False
                        shims = {
                            disableAll = True
                            "clh-runtime-rs" = {enabled = True}
                            "qemu-runtime-rs" = {enabled = True}
                            dragonball = {enabled = True}
                        }
                        imagePullPolicy = "IfNotPresent"
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "kata-runtimeclass-kata-clh-runtime-rs"
                    spec.forProvider.manifest = {
                        kind = "RuntimeClass"
                        metadata.name = "kata-clh-runtime-rs"
                        handler = "kata-clh-runtime-rs"
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "kata-runtimeclass-kata-qemu-runtime-rs"
                    spec.forProvider.manifest.handler = "kata-qemu-runtime-rs"
                }
            ]
        }
    }
    # ==========================================================================
    # Test 4: Helm values merge keeps runtime-rs defaults when callers add keys.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "helm-values-merge-keeps-runtime-rs"
        spec = {
            compositionPath = "apis/katastacks/composition.yaml"
            xrdPath = "apis/katastacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = {
                apiVersion = "hops.ops.com.ai/v1alpha1"
                kind = "KataStack"
                metadata.name = "merge"
                spec = {
                    clusterName = "my-cluster"
                    values.imagePullPolicy = "IfNotPresent"
                }
            }
            assertResources = [
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "kata-deploy"
                    spec.forProvider.values = {
                        defaultShim.amd64 = "qemu-runtime-rs"
                        imagePullPolicy = "IfNotPresent"
                    }
                }
            ]
        }
    }
    # ==========================================================================
    # Test 5: includeMetal drops the metal size exclusion.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "karpenter-include-metal"
        spec = {
            compositionPath = "apis/katastacks/composition.yaml"
            xrdPath = "apis/katastacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = {
                apiVersion = "hops.ops.com.ai/v1alpha1"
                kind = "KataStack"
                metadata.name = "metal"
                spec = {
                    clusterName = "my-cluster"
                    karpenter = {
                        enabled = True
                        role = "my-cluster-node"
                        includeMetal = True
                    }
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "metal-nodepool"
                    spec.forProvider.manifest.spec.template.spec.requirements = [
                        {key = "kubernetes.io/arch", operator = "In", values = ["amd64"]}
                        {key = "kubernetes.io/os", operator = "In", values = ["linux"]}
                        {key = "karpenter.sh/capacity-type", operator = "In", values = ["on-demand"]}
                        {key = "karpenter.k8s.aws/instance-family", operator = "In", values = ["c8i", "m8i", "r8i", "c7i", "m7i", "r7i"]}
                        {key = "karpenter.k8s.aws/instance-cpu", operator = "Gte", values = ["2"]}
                    ]
                }
            ]
        }
    }
    # ==========================================================================
    # Test 6: provider config refs default to clusterName.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "provider-config-refs-default-to-cluster-name"
        spec = {
            compositionPath = "apis/katastacks/composition.yaml"
            xrdPath = "apis/katastacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = {
                apiVersion = "hops.ops.com.ai/v1alpha1"
                kind = "KataStack"
                metadata.name = "kata"
                spec.clusterName = "prod-cluster"
            }
            assertResources = [
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "kata-deploy"
                    spec.providerConfigRef = {
                        name = "prod-cluster"
                        kind = "ProviderConfig"
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "kata-namespace"
                    spec.providerConfigRef = {
                        name = "prod-cluster"
                        kind = "ProviderConfig"
                    }
                }
            ]
        }
    }
]

items = _items
