# AGENTS

- Avoid Upbound-hosted configuration packages (paid-account restrictions). Favor crossplane-contrib packages.
- Target Crossplane 2+: do not set deletionPolicy on managed resources; use managementPolicies and defaults.
- KataStack installs Kata Containers 4.x via the official `kata-deploy` OCI Helm chart. Keep RuntimeClass ownership with the chart unless custom classes are requested.
- Optional Karpenter nested-virtualization capacity requires self-managed OSS Karpenter v1.13+ and `EC2NodeClass.spec.cpuOptions.nestedVirtualization: enabled`. EKS Auto Mode is unsupported.
