<!-- TOC -->
- [Prerequisites](#prerequisites)
  - [Common](#common)
  - [Kubernetes](#kubernetes)
    - [Gateway API](#gateway-api)
    - [Pod Security Admission](#pod-security-admission)
  - [OpenShift](#openshift)
    - [Gateway API](#gateway-api-1)
    - [Pod Security Admission](#pod-security-admission-1)
    - [Network](#network)
  - [GKE](#gke)
  - [RBAC](#rbac)
    - [Runtime roles](#runtime-roles)
    - [Hook role](#hook-role)
  - [Monitoring](#monitoring)
- [Best practices and recommendations](#best-practices-and-recommendations)
  - [HWE](#hwe)
- [Parameters](#parameters)
  - [General parameters](#general-parameters)
  - [Istio parameters](#istio-parameters)
    - [What the distribution presets](#what-the-distribution-presets)
    - [Gateway cluster filtering](#gateway-cluster-filtering)
    - [CA ConfigMaps only in mesh namespaces](#ca-configmaps-only-in-mesh-namespaces)
- [Installation](#installation)
  - [Before you begin](#before-you-begin)
  - [On-prem](#on-prem)
  - [Post-deployment check](#post-deployment-check)
- [Upgrade](#upgrade)
- [Rollback](#rollback)
- [Uninstall](#uninstall)
<!-- /TOC -->

# Prerequisites
## Common
This is Qubership Istio Ambient Mesh Distribution. It includes vanilla Istio Ambient Mode helm charts with minimal modifications.

This distribution Helm chart has the following structure:

- `qubership-istio` - the chart you install. On top of the Istio charts below it adds monitoring resources, the Pod Security Admission hook, the node inotify tuning, the platform defaults for GKE and OpenShift, a narrower `istiod` ClusterRole, and the values listed in [What the distribution presets](#what-the-distribution-presets).
  - `base` - resources shared by all Istio revisions. This includes Istio CRDs.
  - `cni` - Istio CNI Plugin.
  - `ztunnel` - Istio ztunnel.
  - `istiod` - istiod (pilot) - Istio control plane.

The published chart carries the Istio subcharts with this distribution's changes from `tweak/` built into them, such as the image registry and the narrower `istiod` ClusterRole. Install and upgrade it as it is. `helm dependency update` and `helm dependency build` download the vanilla Istio subcharts again and replace the ones in the chart, so these changes are lost. This also applies to a deployment tool that runs either command before it installs.

A chart that wraps this one can supply the image registry by defining the template `custom.docker.registry`. That registry replaces `global.hub` and the `hub` of `cni`, `istiod`, and `ztunnel`, including hubs set in the values, so with such a parent chart the registry cannot be changed through values.

Qubership Istio should be installed under the service account with cluster-admin permissions in kubernetes.

## Kubernetes
Supported k8s versions: 1.33, 1.34, 1.35, 1.36, 1.37, the versions [Istio 1.32 supports](https://istio.io/latest/docs/releases/supported-releases/).

### Gateway API
The Kubernetes Gateway API CRDs are not part of this distribution. Install them on the cluster before the chart: without them no `Gateway` or `HTTPRoute` can exist, and a namespace labeled `istio.io/use-waypoint` gets no waypoint, because a waypoint is itself a `Gateway`.

Install Gateway API v1.7.0, the version Istio 1.32.1 is built against, and apply `standard-install.yaml`:

```bash
kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml
```

The [Istio 1.32 ambient install guide](https://istio.io/v1.32/docs/ambient/install/helm/) installs the experimental channel, a superset that this distribution does not need.

The CRDs are cluster-scoped, so check whether the cluster already has them:

```bash
kubectl get crd gateways.gateway.networking.k8s.io
```

Applying a `Gateway` without them fails with:

```text
no matches for kind "Gateway" in version "gateway.networking.k8s.io/v1"
```

### Pod Security Admission
Istio Ambient Mesh requires privileged pods: `istio-cni` and `ztunnel` need `hostNetwork` together with the `NET_ADMIN` and `SYS_ADMIN` capabilities.
If Pod Security Admission enforces `baseline` or `restricted` on `istio-system`, both DaemonSets are created but their pods are rejected at admission.
To be able to install the distro you need to provide `privileged` policy to `istio-system` namespace as prerequisite step.

It can be performed with the following command:

```bash
kubectl label --overwrite ns istio-system pod-security.kubernetes.io/enforce=privileged
```

This is what the chart does by default: `ENABLE_PRIVILEGED_PSS` is `true`, and a pre-install hook Job applies the label. Set it to `false` to opt out and label the namespace yourself.
It requires the following cluster rights for deployment user:

```yaml
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["get", "patch"]
    resourceNames:
    - istio-system
```

The property runs a pre-install hook Job with the `kubectl` image. The node tuning init
container runs that same image, so a cluster that cannot reach `ghcr.io` redirects the
registry once; the repository and the tag stay as shipped, and a chart upgrade still moves
the version:

```yaml
global:
  kubectl:
    registry: <registry>
```

### Container hardening
The chart hardens the main containers of the node agents:

| Container | What the chart sets |
|---|---|
| `install-cni` | `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true` and an `emptyDir` on `/run`, where legacy iptables creates its lock file |
| `istio-proxy` (`ztunnel`) | `allowPrivilegeEscalation: false`, `seccompProfile: RuntimeDefault` |

A hardening check still reports what ambient cannot work without. It needs exceptions for:

| What stays | Why |
|---|---|
| Added capabilities: `SYS_ADMIN`, `NET_ADMIN` and `NET_RAW` in both agents, `SYS_PTRACE` and `DAC_OVERRIDE` in `install-cni` | The agents enter the network namespaces of pods. `install-cni` sets up the traffic redirection there and writes to directories of the node that belong to other users. `ztunnel` opens its sockets there |
| Root in both agents | They need these capabilities. A process that is not root gets none of them: Kubernetes puts added capabilities into the bounding set only, not into the [ambient set](https://github.com/kubernetes/enhancements/issues/2763). File capabilities do not help either, because `allowPrivilegeEscalation: false` sets `no_new_privs`, and the kernel then ignores them |
| `hostPath` volumes in both agents | They hold the CNI plugin with its configuration, the network namespaces of pods and the sockets of the agents |
| Root and the `/proc/sys/fs/inotify` volume in `node-inotify-tuning` | It raises the inotify limits of the node. Where they are already set, `global.nodeTuning.enabled: false` removes it, see [General parameters](#general-parameters) |

For privilege escalation, `allowPrivilegeEscalation: false` passes the check without closing the risk. It sets `no_new_privs` on the agent process, but the process still has `cap_sys_admin`, and with `SYS_ADMIN` [Kubernetes](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/) treats privilege escalation as allowed.

## OpenShift
Supported versions: 4.20 to 4.22, the OpenShift releases built on the [supported Kubernetes versions](#kubernetes), from 1.33 in 4.20 to 1.35 in 4.22. OpenShift 4.19 runs Kubernetes 1.32, which is outside this window.

To run the mesh on Red Hat OpenShift Service Mesh 3 instead of this distribution, see [Installing Red Hat OpenShift Service Mesh 3 in Ambient Mode](openshift-istio.md).

Set this value:

```yaml
global:
  platform: openshift
```

A deployer that passes `PAAS_PLATFORM: OPENSHIFT` needs no such value: the chart sets `global.platform: openshift` from it wherever no platform is set.

This value does three things:

- The Istio [OpenShift profile](https://github.com/istio/istio/blob/1.32.2/manifests/helm-profiles/platform-openshift.yaml) puts the CNI plugin on the Multus paths, gives the agents the `spc_t` SELinux type, and makes the `cni` and `ztunnel` charts grant their service accounts the `privileged` SecurityContextConstraints. The profile also sets `cni.provider: multus`, which makes the `cni` chart render the `istio-cni` NetworkAttachmentDefinition in the `default` namespace. This distribution sets `cni.cni.provider: default`, so that object is not rendered: ambient mode does not use it, and a GitOps project that does not allow the `default` namespace would reject the whole sync because of it. Setting `cni.cni.provider: multus` renders it again. Keep the key nested, because the profile overwrites a flat `cni.provider`.
- istiod trusts ztunnel in `istio-system`. The profile points it at `kube-system`, where Istio installs ztunnel on OpenShift, and istiod issues no certificates to a ztunnel outside the trusted namespace. This distribution installs ztunnel in `istio-system`, so it sets `istiod.trustedZtunnelNamespace` to the release namespace itself. A value you set explicitly still takes precedence.
- The Pod Security Admission hook is skipped, see [Pod Security Admission](#pod-security-admission-1).

### Gateway API
OpenShift installs and manages the Gateway API CRDs itself, from the `standard` channel, and rejects changes to them. Do not install them as described in [Gateway API](#gateway-api).

Do not create the `openshift-default` GatewayClass on a cluster with this distribution: OpenShift then brings its own Istio CRDs, and two Istio installations share them.

### Pod Security Admission
OpenShift admits the agents by SecurityContextConstraints, not by the namespace label, and the `cni` and `ztunnel` charts already grant them `privileged`. The hook Job that `ENABLE_PRIVILEGED_PSS` adds runs as UID `1001`, which is outside the UID range OpenShift assigns to the namespace, so it would never be admitted. That is why the chart skips the hook on `openshift`, whatever `ENABLE_PRIVILEGED_PSS` says.

### Network
This step applies only when the cluster network is OVN-Kubernetes, the OpenShift default. Check the network type:

```bash
oc get network.config cluster -o jsonpath='{.status.networkType}'
```

With another network type, such as `Calico`, the setting below does not exist: skip this step.

With `OVNKubernetes`, the network has to route egress through the host. With the default `routingViaHost: false`, the reply to a kubelet probe leaves the node without reaching kubelet, and every pod in ambient stays not ready. Check the value:

```bash
oc get networks.operator.openshift.io cluster \
  -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.gatewayConfig}'
```

If it is not `true`, the cluster administrator switches it. The change applies to the egress of every pod in the cluster:

```bash
oc patch networks.operator.openshift.io cluster --type=merge \
  -p '{"spec":{"defaultNetwork":{"ovnKubernetesConfig":{"gatewayConfig":{"routingViaHost":true}}}}}'
```

## GKE
Supported versions: GKE clusters on the [supported Kubernetes versions](#kubernetes). A GKE version is the Kubernetes version with a `-gke` suffix, for example `1.35.6-gke.1250000`.

Set this value:

```yaml
global:
  platform: gke
```

This value does two things:

- The Istio [GKE profile](https://github.com/istio/istio/blob/1.32.2/manifests/helm-profiles/platform-gke.yaml) makes the `cni` and `ztunnel` charts render ResourceQuotas for the `system-node-critical` priority class, which both agents run with. GKE admits such pods only into a namespace with that quota. Without it the DaemonSets create no pods: `insufficient quota to match these scopes`.
- The CNI plugin goes to `/home/kubernetes/bin`, where GKE looks for it. The upstream chart picks that directory only when the Kubernetes version it renders for contains `-gke`. A render that does not see the real cluster version misses the suffix, such as `helm template` or a deployment tool that drops vendor suffixes from the version, so this distribution sets the directory for `gke` itself. To use another directory, set `cni.cni.cniBinDir`: the `gke` profile overrides the shorter `cni.cniBinDir`.

Gateway API and Pod Security Admission need nothing beyond [Kubernetes](#kubernetes).

## RBAC
No cluster entity has to be created by hand. The chart creates every identity and permission it needs, which is what the cluster-admin service account in [Common](#common) is for.

The release reaches past its namespace: Istio's CRDs, the ClusterRoles and bindings for istiod and the CNI, and the validating and mutating webhook configurations are all cluster-scoped.

This distribution narrows the upstream `istiod` ClusterRole and the Istio reader ClusterRole:

- Write verbs on webhook configurations are restricted by `resourceNames` to istiod's own webhooks, while `list` and `watch` stay cluster-wide.
- No Role or ClusterRole of the release has `*` in `apiGroups`, `resources` or `verbs`. Istio's configuration types and the Gateway API types are listed one by one, and `ingresses/status` allows `update` and `patch` only.
- The groups `config.istio.io`, `authentication.istio.io` and `rbac.istio.io` are not granted for reading. They hold no resource that Istio 1.32 defines.

A new Istio version can add a type. A test of the rendered roles stops when the chart carries an Istio CRD that istiod cannot read, or when upstream gives a new Gateway API type a status rule. A Gateway API type without a status rule is not detected, so the list has to be compared with the upstream types by hand on an Istio update.

The cluster-admin service account is needed only to install the chart: it creates the cluster-scoped roles, and an account can grant only the permissions it holds itself or may escalate to. The roles below are what the release itself runs with.

The names are those of a release in `istio-system`. In the tables, "read" stands for `get`, `list` and `watch`, and `core` for the core API group.

### Runtime roles
| Role | Used by | API groups | Resources | Verbs |
|------|---------|------------|-----------|-------|
| `istiod-clusterrole-istio-system` | istiod | `networking.istio.io` | `destinationrules`, `envoyfilters`, `gateways`, `proxyconfigs`, `serviceentries`, `sidecars`, `virtualservices`, `workloadentries`, `workloadgroups` | read |
| | | `security.istio.io` | `authorizationpolicies`, `peerauthentications`, `requestauthentications` | read |
| | | `telemetry.istio.io` | `telemetries` | read |
| | | `extensions.istio.io` | `trafficextensions`, `wasmplugins` | read |
| | | `networking.istio.io` | `workloadentries`, `workloadentries/status`, `serviceentries/status` | read, `update`, `patch`, `create`, `delete` |
| | | `security.istio.io` | `authorizationpolicies/status` | read, `update`, `patch`, `create`, `delete` |
| | | `core` | `services/status` | read, `update`, `patch`, `create`, `delete` |
| | | `apiextensions.k8s.io` | `customresourcedefinitions` | read |
| | | `core` | `pods`, `nodes`, `services`, `namespaces`, `endpoints` | read |
| | | `discovery.k8s.io` | `endpointslices` | read |
| | | `networking.k8s.io` | `ingresses`, `ingressclasses` | read |
| | | `networking.k8s.io` | `ingresses/status` | `update`, `patch` |
| | | `core` | `configmaps` | `get`, `list`, `watch`, `create`, `update` |
| | | `core` | `secrets` | read |
| | | `authentication.k8s.io` | `tokenreviews` | `create` |
| | | `authorization.k8s.io` | `subjectaccessreviews` | `create` |
| | | `gateway.networking.k8s.io` | `backendtlspolicies`, `gatewayclasses`, `gateways`, `grpcroutes`, `httproutes`, `listenersets`, `referencegrants`, `tcproutes`, `tlsroutes`, `udproutes` | read |
| | | `gateway.networking.x-k8s.io` | `xbackends`, `xbackendtrafficpolicies` | read |
| | | `gateway.networking.k8s.io` | `backendtlspolicies/status`, `gatewayclasses/status`, `gateways/status`, `grpcroutes/status`, `httproutes/status`, `listenersets/status`, `referencegrants/status`, `tcproutes/status`, `tlsroutes/status`, `udproutes/status` | `update`, `patch` |
| | | `gateway.networking.x-k8s.io` | `xbackends/status`, `xbackendtrafficpolicies/status` | `update`, `patch` |
| | | `gateway.networking.k8s.io` | `gatewayclasses` | `create`, `update`, `patch`, `delete` |
| | | `inference.networking.k8s.io` | `inferencepools` | read |
| | | `inference.networking.k8s.io` | `inferencepools/status` | `update`, `patch` |
| | | `multicluster.x-k8s.io` | `serviceexports` | read, `create`, `delete` |
| | | `multicluster.x-k8s.io` | `serviceimports` | read |
| `istiod-webhook-rbac` | istiod | `admissionregistration.k8s.io` | `mutatingwebhookconfigurations`, `validatingwebhookconfigurations` | `list`, `watch` |
| | | `admissionregistration.k8s.io` | `mutatingwebhookconfigurations`: `istio-sidecar-injector` only | `get`, `update`, `patch` |
| | | `admissionregistration.k8s.io` | `validatingwebhookconfigurations`: `istiod-default-validator` and `istio-validator-istio-system` only | `get`, `update` |
| `istiod-gateway-controller-istio-system` | istiod, creates the Deployment and Service of a `Gateway` | `apps` | `deployments` | read, `update`, `patch`, `create`, `delete` |
| | | `autoscaling` | `horizontalpodautoscalers` | read, `update`, `patch`, `create`, `delete` |
| | | `policy` | `poddisruptionbudgets` | read, `update`, `patch`, `create`, `delete` |
| | | `core` | `services`, `serviceaccounts` | read, `update`, `patch`, `create`, `delete` |
| `istio-reader-clusterrole-istio-system` | multicluster reader, a remote istiod | `networking.istio.io` | the same nine types as istiod | read |
| | | `security.istio.io`, `telemetry.istio.io`, `extensions.istio.io` | the same types as istiod | read |
| | | `core` | `endpoints`, `pods`, `services`, `nodes`, `replicationcontrollers`, `namespaces`, `secrets`, `configmaps` | read |
| | | `networking.x-k8s.io`, `gateway.networking.k8s.io` | `gateways` | read |
| | | `apiextensions.k8s.io` | `customresourcedefinitions` | read |
| | | `discovery.k8s.io` | `endpointslices` | read |
| | | `apps` | `replicasets` | read |
| | | `multicluster.x-k8s.io` | `serviceexports` | read, `create`, `delete` |
| | | `multicluster.x-k8s.io` | `serviceimports` | read |
| | | `authentication.k8s.io` | `tokenreviews` | `create` |
| | | `authorization.k8s.io` | `subjectaccessreviews` | `create` |
| Role `istiod`, in the release namespace | istiod | `networking.istio.io` | `gateways` | `create` |
| | | `core` | `secrets` | `get`, `list`, `watch`, `create`, `update`, `delete` |
| | | `core` | `configmaps` | `delete` |
| | | `coordination.k8s.io` | `leases` | `get`, `create`, `update`, `patch` |
| `istio-cni` | `istio-cni-node` | `core` | `pods`, `nodes`, `namespaces` | read |
| `istio-cni-repair-role` | `istio-cni-node` | `core` | `events` | `create`, `patch` |
| | | `core` | `pods` | read |
| `istio-cni-ambient` | `istio-cni-node` | `core` | `pods/status` | `update`, `patch` |
| | | `apps` | `daemonsets`: `istio-cni-node` only | `get` |

Some rules exist only for some values:

| Condition | Role | Added rule |
|-----------|------|------------|
| `global.istiod.enableAnalysis: true` | `istiod-clusterrole-istio-system` | `config.istio.io`, `security.istio.io`, `networking.istio.io`, `authentication.istio.io`, `rbac.istio.io`, `telemetry.istio.io` and `extensions.istio.io`: `update`, `patch` on the `/status` of the fourteen Istio types that have one. `extensions` and `networking.k8s.io`: read on `ingresses`, `update` and `patch` on `ingresses/status` |
| `global.platform: openshift` | `istiod-clusterrole-istio-system`, `istio-reader-clusterrole-istio-system` | `security.openshift.io`: read `securitycontextconstraints` |
| `global.platform: openshift` | `istio-cni` | `security.openshift.io`: `use` of the `privileged` SecurityContextConstraints |
| `global.platform: openshift` | `ztunnel`, created only here | `security.openshift.io`: `use` of the `privileged` SecurityContextConstraints |
| `global.pilotCertProvider` other than `istiod`, `custom` or `none`, or `istiod.env.EXTERNAL_CA` set | `istiod-clusterrole-istio-system` | `certificates.k8s.io`: `certificatesigningrequests` and their `/approval`, `/status`: `update`, `create`, `get`, `delete`, `watch`. `approve` on the signers of `global.certSigners` |
| `istiod.env.ENABLE_CLUSTER_TRUST_BUNDLE_API: true` | `istiod-clusterrole-istio-system` | `certificates.k8s.io`: `clustertrustbundles`, all verbs but `patch`. `attest` on the signer `istio.io/istiod-ca` |
| `istiod.taint.enabled: true` | `istiod-clusterrole-istio-system` | `core`: `patch` on `nodes` |

### Hook role
| Role | Used by | API groups | Resources | Verbs |
|------|---------|------------|-----------|-------|
| Role `istio-patch-pss`, in the release namespace | the `pre-install` and `pre-upgrade` hook Job that labels the namespace, see `ENABLE_PRIVILEGED_PSS` | `core` | `namespaces`: the release namespace only | `get`, `patch` |

The Role is not created on OpenShift, where the hook is not used.

To check a release against this section, read the installed roles and look for `*`. The command has to print nothing. A role left from an earlier version stays on the cluster, so read the roles themselves and not the chart:

```bash
{ kubectl get clusterrole istio-cni istio-cni-ambient istio-cni-repair-role istio-reader-clusterrole-istio-system \
    istiod-clusterrole-istio-system istiod-gateway-controller-istio-system istiod-webhook-rbac ztunnel --ignore-not-found -o json
  kubectl get role istiod istio-patch-pss -n istio-system --ignore-not-found -o json; } \
  | jq -r '.items[]? // . | select(any(.rules[]?; ((.apiGroups // []) + (.resources // []) + (.verbs // [])) | index("*"))) | .kind + "/" + .metadata.name'
```

If istiod does not become Ready and its log has `forbidden`, see [Troubleshooting](troubleshooting.md#istiod-is-not-ready-and-its-log-says-forbidden).

## Monitoring
`MONITORING_ENABLED` defaults to `true`, and the release then carries a `ServiceMonitor`, two `PodMonitor`s, and two `GrafanaDashboard`s. Their CRDs have to be on the cluster first, otherwise the sync fails:

- `monitoring.coreos.com/v1`, from the Prometheus Operator
- `integreatly.org/v1alpha1`, from grafana-operator v4. Version 5 serves `grafana.integreatly.org/v1beta1` and does not satisfy this

For how to install them, see [the qubership-monitoring-operator deployment guide](https://github.com/Netcracker/qubership-monitoring-operator/blob/main/docs/installation/deploy.md).

Set `MONITORING_ENABLED=false` if you do not need monitoring.

# Best practices and recommendations
## HWE
### Small
Recommended for development purposes, PoC and demos

| Module    | CPU req  | CPU lim   | RAM req, Mi | RAM lim, Mi |
|-----------|----------|-----------|-------------|-------------|
| cni       | 100m     | 200m      | 100         | 500         |
| istiod    | 500m     | 1000m     | 2048        | 2048        |
| ztunnel   | 100m     | 1000m     | 256         | 1024        |
| **Total** | **700m** | **2200m** | **2404**    | **3572**    |

### Medium
Recommended for deployments with average load.

| Module    | CPU req   | CPU lim   | RAM req, Mi | RAM lim, Mi |
|-----------|-----------|-----------|-------------|-------------|
| cni       | 100m      | 400m      | 256         | 1024        |
| istiod    | 500m      | 1000m     | 2048        | 3072        |
| ztunnel   | 4000m     | 8000m     | 1024        | 3072        |
| **Total** | **4600m** | **9400m** | **3328**    | **7168**    |

### Large
Recommended for deployments with high workload and large amount of data.

| Module    | CPU req   | CPU lim    | RAM req, Mi | RAM lim, Mi |
|-----------|-----------|------------|-------------|-------------|
| cni       | 100m      | 400m       | 256         | 1024        |
| istiod    | 500m      | 4000m      | 2048        | 5120        |
| ztunnel   | 4000m     | 8000m      | 1024        | 3072        |
| **Total** | **4600m** | **12400m** | **3328**    | **9216**    |

From Istio 1.31, ztunnel takes its worker threads from the CPU limit, rounded up. `1000m` is 1 thread and `8000m` is 8; on 1.30 every ztunnel ran 2. The CPU a request costs is unchanged. What changes is how much of the limit the pod can actually use. The chart default is `400m`, one thread, and the [hardware sizing model](../internal/hardware-sizing-model.md#cpu-per-node) keeps the 1.30.4 coefficients for that limit.

# Parameters
Every parameter on this page, the Istio ones included, is a top-level key of the values passed to this chart.

## General parameters
| Parameter                                  | Type    | Mandatory | Default value                                                                  | Description                                                                                                                                                                                                                                                                                                                                         |
|--------------------------------------------|---------|-----------|--------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| MONITORING_ENABLED                         | boolean | no        | true                                                                           | Flag to install custom resources (PodMonitor and grafana dashboard) for prometheus monitoring                                                                                                                                                                                                                                                       |
| ENABLE_PRIVILEGED_PSS                      | boolean | no        | true                                                                           | Label the release namespace `pod-security.kubernetes.io/enforce=privileged` from a pre-install/pre-upgrade hook Job, for clusters where Pod Security Admission would otherwise reject the Ambient Mesh pods. Needs `get` and `patch` on the namespace. Ignored with `global.platform: openshift`, where SecurityContextConstraints admit the agents |
| PAAS_PLATFORM                              | string  | no        | unset                                                                          | The platform of the cloud as a deployer passes it. `OPENSHIFT` sets `global.platform: openshift` wherever no platform is set, see [OpenShift](#openshift). Other values change nothing |
| global.kubectl.registry                    | string  | no        | `ghcr.io`                                                                      | Registry the kubectl image is pulled from, shared by the PSS patch Job and the node tuning init container. Redirect this alone for a private registry: the repository and the tag stay as shipped                                                                                                                                                   |
| global.kubectl.repository                  | string  | no        | `netcracker/qubership-docker-kubectl`                                          | Repository of the kubectl image. Not an Istio image, so it is not derived from `global.hub`                                                                                                                                                                                                                                                         |
| global.kubectl.tag                         | string  | no        | `0.0.13`                                                                       | Tag of that image. Used only when `global.kubectl.digest` is unset                                                                                                                                                                                                                                                                                  |
| global.kubectl.digest                      | string  | no        | unset                                                                          | Digest of that image (`sha256:...`). When set, the image is pinned by digest and the tag is ignored                                                                                                                                                                                                                                                 |
| global.kubectl.image                       | string  | no        | unset                                                                          | Whole reference, replacing registry, repository, tag and digest at once. For an image that does not follow the shipped naming                                                                                                                                                                                                                       |
| patchPss.resources                         | object  | no        | 75m/75Mi requests, 150m/150Mi limits                                           | Resources for the PSS patch Job container                                                                                                                                                                                                                                                                                                           |
| patchPss.podSecurityContext                | object  | no        | `runAsNonRoot: true`, `runAsUser: 1001`, `seccompProfile.type: RuntimeDefault` | Pod security context of the PSS patch Job. Must stay compliant with the policy currently enforced on the namespace, otherwise the Job cannot be admitted in order to relax it                                                                                                                                                                       |
| patchPss.containerSecurityContext          | object  | no        | no privilege escalation, drop `ALL`, read-only root filesystem                 | Container security context of the PSS patch Job                                                                                                                                                                                                                                                                                                     |
| global.nodeTuning.enabled                  | boolean | no        | `true`                                                                         | Run an init container in the `cni` and `ztunnel` DaemonSets that raises the node inotify limits before the agent starts. Set it to `false` where the platform already tunes these limits, through `/etc/sysctl.d` or a `Tuned` profile                                                                                                              |
| global.nodeTuning.inotify.maxUserInstances | integer | no        | `8192`                                                                         | Target value for `fs.inotify.max_user_instances`. The kernel default of 128 is a per-UID budget shared with kubelet and containerd, and the agents fail to start with `Too many open files` once it runs out                                                                                                                                        |
| global.nodeTuning.inotify.maxUserWatches   | integer | no        | `65536`                                                                        | Target value for `fs.inotify.max_user_watches`                                                                                                                                                                                                                                                                                                      |

The init container writes to `/proc/sys/fs/inotify` through a `hostPath` mount, so it runs as root
on the node. The `privileged` policy this distribution already requires on `istio-system` covers that.

A limit is raised only when the node sits below the target, so a node tuned higher keeps its own
value. The container never fails the pod. Neither DaemonSet sets `updateStrategy`, so both roll at
the Kubernetes default of `maxSurge: 0`: a pod that cannot start leaves the node without its agent.

## Istio parameters
Every value of the vanilla Istio charts `base`, `cni`, `istiod`, and `ztunnel` can be set under the top-level key of the same name. Read the full list from the pinned chart itself, so the version always matches the one this distribution ships:

```bash
helm dependency build helm-templates/qubership-istio
helm show values helm-templates/qubership-istio/charts/istiod-*.tgz
```

For example, to set `connectTimeout` for `istiod`:

```yaml
istiod:
  meshConfig:
    defaultConfig:
      connectTimeout: 5s
```

### What the distribution presets
The values below are set by this chart; everything else keeps the vanilla default. Each can be overridden.

| Value                                                                                              | Set to                                                                 | Effect of changing it                                                                                                                                                                                                                                                                                                                                    |
|----------------------------------------------------------------------------------------------------|------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `global.profile`                                                                                   | `ambient`                                                              | Ambient mode is the only mode this distribution ships and tests                                                                                                                                                                                                                                                                                          |
| `global.proxy.privileged`                                                                          | `false`                                                                | Proxies run unprivileged. `istio-cni-node` and `ztunnel` are privileged regardless, see [Pod Security Admission](#pod-security-admission)                                                                                                                                                                                                                |
| `global.operatorManageWebhooks` | `true` | The `istio-sidecar-injector` webhook configuration is left out, because the ambient profile has nothing to inject. On AKS the admissions enforcer rewrites every webhook, and Argo CD reports it as OutOfSync. The validating webhooks and the `istio-sidecar-injector` ConfigMap stay. `false` installs the webhook again |
| `base.base.validationFailurePolicy`, `istiod.base.validationFailurePolicy`                         | `Fail`                                                                 | The validating webhook rejects invalid Istio config from the start. The vanilla `Ignore` lets istiod flip the policy once it is ready, which server-side apply tools see as a change on every run                                                                                                                                                        |
| `istiod.meshConfig.accessLogFile`                                                                  | `/dev/stdout`                                                          | Proxy access logs go to the pod log. Empty turns them off                                                                                                                                                                                                                                                                                                |
| `istiod.meshConfig.defaultConfig.gatewayTopology.numTrustedProxies`                                | `1`                                                                    | How many proxies sit in front of a gateway, which decides the client address a gateway reads from `X-Forwarded-For`. Set it to the real number of hops, otherwise the address is wrong                                                                                                                                                                   |
| `istiod.gatewayClasses.istio.service.spec.type`                                                    | `ClusterIP`                                                            | Gateways created from the `istio` class get no cloud load balancer. Set `LoadBalancer` where one is wanted                                                                                                                                                                                                                                               |
| `istiod.env.ISTIO_DUAL_STACK` and `istiod.meshConfig.defaultConfig.proxyMetadata.ISTIO_DUAL_STACK` | `"false"`                                                              | Dual-stack support. Both have to be changed together: the mesh config carries the flag into gateway pods, and only a restarted istiod reconciles existing gateways with it                                                                                                                                                                               |
| `istiod.env.PILOT_FILTER_GATEWAY_CLUSTER_CONFIG`                                                   | `"true"`                                                               | `"true"` sends each gateway only the Envoy clusters of the Services it references, so gateway memory no longer grows with the number of Services in the cluster. An `EnvoyFilter` that calls a Service by cluster name needs the Service in its `envoyfilter.istio.io/referenced-services` annotation, see [Gateway cluster filtering](#gateway-cluster-filtering) |
| `istiod.meshConfig.discoverySelectors` | `istio.io/dataplane-mode: ambient`, and the chart adds the release namespace | istiod sees only the namespaces that match a selector, and creates `istio-ca-root-cert` only there. A Gateway in another namespace is not served. A list set in the values replaces the default one, an empty list selects every namespace, see [CA ConfigMaps only in mesh namespaces](#ca-configmaps-only-in-mesh-namespaces) |
| `istiod.env.PILOT_ENABLE_CA_CRL` | `"false"` | istiod does not create `istio-ca-crl`. Set `"true"` if the mesh uses a plugged-in CA with a certificate revocation list |
| `istiod.deploymentLabels`, `istiod.podLabels`                                                      | `name: istiod`, `app.kubernetes.io/component: controller`, `app.kubernetes.io/technology: go` | Labels on the istiod Deployment and its pods for deployment validators that require them. The pod selector does not use them |
| `istiod.serviceLabels`                                                                             | `name: istiod`                                                         | Labels on the istiod Service. The vanilla chart has no such value; this chart adds it |
| `istiod.livenessProbe`                                                                             | TCP check of port `8080`, 5 failures 10 s apart                        | Liveness probe of the `discovery` container, which the vanilla chart gives a readiness probe only. istiod opens port `8080` before it loads its configuration from the cluster, so a slow start does not trigger a restart. The vanilla chart has no such value; this chart adds it. `null` removes the probe |
| `cni.cni.provider`                                                                                 | `default`                                                              | No `istio-cni` NetworkAttachmentDefinition in the `default` namespace, which the OpenShift profile would render with `multus`. Ambient mode does not use it. `multus` renders it again. Keep the key nested: the profile overwrites a flat `cni.provider` |
| `cni.livenessProbe`                                                                                | TCP check of port `8000`, 5 failures 10 s apart                        | Liveness probe of the `install-cni` container of `istio-cni-node`, which the vanilla chart gives a readiness probe only. It checks the port of the readiness probe, not readiness itself. The vanilla chart has no such value; this chart adds it. Another handler, such as `httpGet`, replaces the TCP check. `null` removes the probe |
| `ztunnel.livenessProbe`                                                                            | TCP check of port `15021`, 5 failures 10 s apart                       | Liveness probe of the `istio-proxy` container of `ztunnel`, which the vanilla chart gives a readiness probe only. ztunnel answers on port `15021` while it waits for istiod, so a ztunnel that is not ready yet is not restarted. The vanilla chart has no such value; this chart adds it. Another handler, such as `httpGet`, replaces the TCP check. `null` removes the probe |
| `ztunnel.meshConfig.defaultConfig.proxyMetadata`                                                   | `ISTIO_META_DNS_CAPTURE: "true"`, `ISTIO_META_ROUTER_MODE: "sni-dnat"` | Proxy metadata the chart sets for ztunnel                                                                                                                                                                                                                                                                                                                |
| `cni.excludeNamespaces`                                                                            | `kube-system`, and the chart adds the release namespace                | The CNI plugin lets pods of these namespaces through without asking the Kubernetes API. The chart always adds the release namespace to the list, so the pre-install hook starts even on a node where a stopped agent with this list left the plugin behind, see [Troubleshooting](troubleshooting.md#installation-hangs-on-the-pre-install-hook). A list set in the values replaces `kube-system`, so keep it |
| `seccompProfile.type` on `global.proxy`, `cni`, `istiod`, and `istiod.gateways`                    | `RuntimeDefault`                                                       | Keeps the istiod and gateway pods admissible under `restricted`. No effect on the admission of `istio-cni-node` or `ztunnel`, which need `privileged` regardless                                                                                                                                                                                         |
| `resources` on `cni`, `istiod`, `ztunnel`                                                          | see [HWE](#hwe)                                                        | Requests and limits for the three components                                                                                                                                                                                                                                                                                                             |


### Keep the node agents off control-plane nodes
By default `istio-cni-node` and `ztunnel` run on every node, control-plane nodes included, because the upstream DaemonSets tolerate any taint. Where no pod of the mesh runs on the control-plane nodes, the agents there serve nothing, and `istio-cni-node` is a privileged pod with host paths on the nodes that run etcd and the API server.

To keep them off, give both agents the same required node affinity:

```yaml
cni:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - key: node-role.kubernetes.io/control-plane
                operator: DoesNotExist
              - key: node-role.kubernetes.io/master
                operator: DoesNotExist
ztunnel:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - key: node-role.kubernetes.io/control-plane
                operator: DoesNotExist
              - key: node-role.kubernetes.io/master
                operator: DoesNotExist
```

* **Both agents, one rule.** An `istio-cni-node` without a `ztunnel` on a node with mesh pods sends their traffic to a `ztunnel` that is not there.
* **You already set an affinity.** Add the two expressions to each of its non-empty node selector terms, the ones with `matchExpressions` or `matchFields`. Leave an empty term as it is: it matches no node, and with the expressions it would match every node without the control-plane labels.
* **Only the affinity.** Do not use the tolerations or a `nodeSelector`: `istio-cni-node` removes its CNI plugin from a node only when the node stops matching its required node affinity, and otherwise new pods on the node fail with `failed (add): Unauthorized`, see [Troubleshooting](troubleshooting-scenarios/cni_plugin_left_on_node.md).

Leave the agents on the control-plane nodes when:

* pods run on them, as on single-node, compact and kind clusters: with the affinity no agent is left, the DaemonSets want to run on 0 nodes, and `kubectl rollout status` still succeeds;
* a pod of the mesh runs on them. When `ztunnel` leaves, such a pod loses its network and DNS, and a pod that starts there later runs outside the mesh, without mTLS and policies, with no error. The proxy that istiod creates for a `Gateway` is a pod of the mesh only when the `Gateway` has the label `istio.io/dataplane-mode: ambient`; without it, istiod sets the label to `none` on the proxy.

Check before you set it. The command prints the pods of the mesh on the control-plane nodes, and has to print nothing:

```bash
for node in $( { kubectl get nodes -l node-role.kubernetes.io/control-plane -o name; \
                 kubectl get nodes -l node-role.kubernetes.io/master -o name; } | sort -u ); do
  kubectl get pods -A --field-selector "spec.nodeName=${node#node/}" \
    -o jsonpath='{range .items[?(@.metadata.annotations.ambient\.istio\.io/redirection)]}{.metadata.namespace}{"\t"}{.metadata.name}{"\n"}{end}'
done
```

To apply it to an installed release, upgrade it with these values as usual. The `istio-cni-node` agent on each control-plane node logs `will not schedule to Node <node> due to NodeAffinity rules, shutting down normally` and removes its plugin before it leaves. The pod template of both DaemonSets changes, so the agents on the other nodes roll as in any upgrade that changes the template. To roll back, remove these values.

Check the result:

```bash
kubectl get daemonset istio-cni-node ztunnel -n istio-system
kubectl get pods -n istio-system -l 'k8s-app=istio-cni-node' -o wide
kubectl get pods -n istio-system -l app=ztunnel -o wide
```

`DESIRED` equals the number of nodes without the control-plane labels, and no agent pod is on a control-plane node. The plugin is gone from such a node when this prints nothing and `/var/run/istio-cni/` holds no `istio-cni-kubeconfig`:

```bash
kubectl debug node/<control-plane node> -it -n istio-system --image=<image> --profile=sysadmin -- chroot /host
grep -l istio-cni /etc/cni/net.d/*
ls /var/run/istio-cni/
```

### Gateway cluster filtering
Without `istiod.env.PILOT_FILTER_GATEWAY_CLUSTER_CONFIG`, the istiod default, istiod sends every gateway the Envoy cluster of every port of every Service in the cluster, whether its routes use it or not. Gateway memory then grows with the cluster: see [the hardware sizing model](../internal/hardware-sizing-model.md#5-gateway-sizing).

The chart sets the flag to `"true"`, and a gateway gets only the clusters of:

- the backends of the routes attached to it,
- the services of `meshConfig.extensionProviders`,
- the JWKS hosts of the `RequestAuthentication` policies that apply to it,
- the Services listed in the `envoyfilter.istio.io/referenced-services` annotation of the `EnvoyFilter`s that apply to it, see [EnvoyFilters that name a cluster](#envoyfilters-that-name-a-cluster).

Waypoints are not affected: they get only the Services bound to them either way. The flag applies to every gateway this istiod serves, and is experimental upstream.

When the flag comes on in a running cluster, for example on an upgrade from a release without it, the running gateways drop the clusters, but Envoy gives back only part of their memory. Restart the gateway pods afterwards to get the full effect:

```bash
kubectl rollout restart deployment <gateway>-istio -n <gateway namespace>
```

#### EnvoyFilters that name a cluster
An `EnvoyFilter` that refers to an Envoy cluster by name, for example an HTTP filter that calls a service through `grpc_service.envoy_grpc.cluster_name`, works because istiod sends the gateway all clusters. No route of the gateway points at that Service, so with the flag on the cluster is no longer sent. Depending on the filter, Envoy either rejects the listener update, or accepts it and every call of the filter fails at request time; the filter's failure mode then decides whether requests pass without the filter or are rejected. The `EnvoyFilter` itself shows no error.

If a route of one gateway already points at the same Service, that gateway still gets the cluster, and the problem shows only on the other gateways the `EnvoyFilter` targets.

List the Service in the `envoyfilter.istio.io/referenced-services` annotation of the `EnvoyFilter`, and the gateway keeps the cluster with the flag on; size it as referencing that Service (see [the hardware sizing model](../internal/hardware-sizing-model.md#5-gateway-sizing)).

The annotation lists the Service the cluster belongs to as `<namespace>/<hostname>`, several separated by commas:

```yaml
apiVersion: networking.istio.io/v1alpha3
kind: EnvoyFilter
metadata:
  name: request-check
  namespace: istio-gateways
  annotations:
    # The Service behind cluster_name below: <namespace>/<hostname>
    envoyfilter.istio.io/referenced-services: checker/request-checker.checker.svc.cluster.local
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: public-gateway
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: private-gateway
  configPatches:
    - applyTo: HTTP_FILTER
      match:
        context: GATEWAY
        listener:
          filterChain:
            filter:
              name: envoy.filters.network.http_connection_manager
              subFilter:
                name: envoy.filters.http.router
      patch:
        operation: INSERT_BEFORE
        value:
          name: envoy.filters.http.ext_proc
          typed_config:
            "@type": type.googleapis.com/envoy.extensions.filters.http.ext_proc.v3.ExternalProcessor
            grpc_service:
              envoy_grpc:
                # outbound|<port>||<hostname>: a cluster istiod builds for the Service
                cluster_name: outbound|9000||request-checker.checker.svc.cluster.local
```

The annotation has to be on the `EnvoyFilter` that applies to the gateway, through `targetRefs` or `workloadSelector`, and name the same Service as `cluster_name`. istiod adds the Service to those gateways only.

Services in `meshConfig.extensionProviders` need no annotation: istiod adds them by itself.

To find the `EnvoyFilter`s that name a cluster:

```bash
kubectl get envoyfilter -A -o yaml | grep -n -E 'cluster_name|cluster: |outbound\|'
```

Only a name of a cluster istiod builds for a Service, `outbound|<port>|<subset>|<hostname>`, is affected. A cluster that the `EnvoyFilter` adds itself (`applyTo: CLUSTER` with `operation: ADD`) is inserted into every update, full or incremental, and the flag does not filter it: such a filter needs no annotation. Its connections do not go through the mesh, though: they carry no mTLS, and the target rejects them where a `PeerAuthentication` puts it in `STRICT` mode.

To check a gateway, the cluster has to be in its config, also after a route change:

```bash
istioctl proxy-config cluster deploy/<gateway>-istio -n <gateway namespace> | grep '<hostname>'
```

### CA ConfigMaps only in mesh namespaces
istiod creates two ConfigMaps in the namespaces it sees: `istio-ca-root-cert`, the root certificate that `ztunnel`, gateways and waypoints mount from their own namespace, and `istio-ca-crl`, the revocation list of a plugged-in CA. Vanilla Istio creates both in almost every namespace. This chart limits them to the mesh:

* **`istiod.meshConfig.discoverySelectors`** selects the namespaces labeled `istio.io/dataplane-mode: ambient`. The chart always adds the release namespace, where `ztunnel` mounts `istio-ca-root-cert`. A namespace that gets the label later gets the ConfigMap then. If the label is removed, the ConfigMap stays, but istiod no longer sees the namespace, with its Gateways and routes.
* **`istiod.env.PILOT_ENABLE_CA_CRL: "false"`** stops `istio-ca-crl` in all namespaces. Set it to `"true"` if the mesh uses a [plugged-in CA with a CRL](https://istio.io/v1.32/docs/tasks/security/cert-management/plugin-ca-cert/#revoking-certificates-with-a-crl): otherwise the proxies do not get the list of revoked certificates.

The selectors cover more than these ConfigMaps: istiod [ignores the other namespaces entirely](https://istio.io/v1.32/docs/ops/configuration/mesh/configuration-scoping/#discoveryselectors), with their Services, routes, Gateways and Istio resources. A new Gateway there gets no Deployment, changes to an existing one are not applied, and a Service there cannot be a route backend or an extension provider.

Label such a namespace, or add a selector if its pods must stay out of the mesh. Do the same for a namespace where only single pods have the label: the selectors read the labels of the namespace. A list in the values replaces the default one, so keep the first selector:

```yaml
istiod:
  meshConfig:
    discoverySelectors:
      - matchLabels:
          istio.io/dataplane-mode: ambient
      - matchLabels:
          kubernetes.io/metadata.name: <namespace>
```

To go back to the vanilla behavior, with both ConfigMaps in every namespace:

```yaml
istiod:
  env:
    PILOT_ENABLE_CA_CRL: "true"
  meshConfig:
    discoverySelectors: []
```

#### Upgrade from 1.8.1 or earlier
These releases do not limit istiod. A running Gateway outside the mesh namespaces stops answering after the upgrade: its existing listeners go down too, and a restart of its pod does not bring them back. It answers again once its namespace matches a selector. Prepare the cluster before the upgrade:

1. Find the namespaces that need the label or a selector:

   ```bash
   kubectl get namespaces -l 'istio.io/dataplane-mode!=ambient'
   kubectl get gateways.gateway.networking.k8s.io -A
   kubectl get httproutes.gateway.networking.k8s.io,grpcroutes.gateway.networking.k8s.io -A
   kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\t"}{.spec.volumes[*].configMap.name}{"\n"}{end}' | grep istio-ca-root-cert
   ```

   The first command lists the namespaces without the label. If one of them, other than `istio-system`, has a Gateway of an Istio class, a route attached to one, or a pod that mounts the root certificate, label it or add a selector. The list of Gateways also shows those without running pods. Check the backends of the routes, the extension providers and the Istio resources separately.

2. Upgrade and wait for the rollout:

   ```bash
   kubectl rollout status deployment/istiod -n istio-system
   ```

   Run the commands of step 1 again. If they show a namespace that matches no selector, fix it before you delete anything.

3. istiod does not delete the ConfigMaps it created before. Delete both ConfigMaps from the namespaces outside the selectors. If you added selectors, exclude their namespaces in `-l` as well:

   ```bash
   for ns in $(kubectl get namespaces -l 'istio.io/dataplane-mode!=ambient,kubernetes.io/metadata.name!=istio-system' -o jsonpath='{.items[*].metadata.name}'); do
     kubectl delete configmap istio-ca-root-cert istio-ca-crl -n "$ns" --ignore-not-found
   done
   ```

4. Only with `PILOT_ENABLE_CA_CRL: "false"`, delete `istio-ca-crl` from the selected namespaces too. Gateways and waypoints mount it as optional and start without it:

   ```bash
   kubectl delete configmap -A --field-selector metadata.name=istio-ca-crl
   ```

   If CRL distribution is on, skip this step: the proxies read the list from the ConfigMap in their own namespace.

Check the result, also after a new namespace is created:

```bash
kubectl get configmap -A --field-selector metadata.name=istio-ca-root-cert
kubectl get configmap -A --field-selector metadata.name=istio-ca-crl
```

The first command lists only the selected namespaces. With `PILOT_ENABLE_CA_CRL: "false"` the second finds nothing. If CRL distribution is on, it lists the same namespaces as the first.

# Installation
## Before you begin
Qubership Istio distro should always be installed into `istio-system` namespace. No other applications should be installed in this namespace. Only single instance of Qubership Istio must be installed on kubernetes cluster.

### Install the release
Install the chart into the `istio-system` namespace with any deployment tool, for example Helm:

```bash
helm upgrade --install qubership-istio <chart> --namespace istio-system --create-namespace -f values.yaml
```

`<chart>` is the published chart, or a chart built from the repository as in the [Quick Start](../../README.md#quick-start). See [OpenShift](#openshift) or [GKE](#gke) for the values those platforms need.

## On-prem
### HA scheme
Not applicable
### DR scheme
Not applicable
### Non-HA scheme
Not applicable

## Post-deployment check
The release brings up three workloads, and all three have to report a completed rollout:

```bash
kubectl rollout status deployment/istiod -n istio-system
kubectl rollout status daemonset/istio-cni-node -n istio-system
kubectl rollout status daemonset/ztunnel -n istio-system
```

`istio-cni-node` and `ztunnel` are DaemonSets, so each command returns only once the pod is ready on every node the DaemonSet targets. Workloads on a node that carries neither pod stay outside the mesh.

A DaemonSet that stays at 0 ready pods is usually Pod Security Admission rejecting them. The DaemonSet status does not say so; the rejection is in the events:

```bash
kubectl get events -n istio-system --field-selector reason=FailedCreate
```

See [Pod Security Admission](#pod-security-admission) for the fix.

With `MONITORING_ENABLED` left at `true`, the release also creates the monitoring resources:

```bash
kubectl get servicemonitor istiod-monitor -n istio-system
kubectl get podmonitor ztunnel-monitor istio-cni-node-monitor -n istio-system
kubectl get grafanadashboard istio-control-plane-dashboard istio-ztunnel-dashboard -n istio-system
```

A healthy release carries no traffic on its own. Workloads reach the mesh only after their namespace is enrolled, see [Namespace Enrollment into Istio Ambient Mesh](namespace-enrollment.md).

# Upgrade
Install and upgrade procedures are identical. Before an upgrade from 1.8.1 or earlier, prepare the namespaces with Gateways outside the mesh, see [Upgrade from 1.8.1 or earlier](#upgrade-from-181-or-earlier).

# Rollback
Install the previous chart version, for example:

```bash
helm rollback qubership-istio <revision> -n istio-system
```

# Uninstall
Remove Istio in this order. Do not start by deleting the `istio-system` namespace or its pods: a CNI agent that stops while its DaemonSet still exists leaves its plugin on the node, and new pods stop starting there, see [Troubleshooting](troubleshooting.md#pods-do-not-start-with-istio-cni-unauthorized).

1. Take every namespace and pod out of the mesh. The pods leave the mesh within seconds, without a restart:

   ```bash
   kubectl get namespaces -l istio.io/dataplane-mode=ambient
   kubectl label namespace <namespace> istio.io/dataplane-mode- istio.io/use-waypoint-
   ```

   A pod labeled `istio.io/dataplane-mode=ambient` is in the mesh regardless of its namespace. Remove the label from the pod, and from the pod template of the Deployment, StatefulSet, or DaemonSet that runs it, or its new pods join the mesh again. A template change restarts the pods:

   ```bash
   kubectl get pods -A -l istio.io/dataplane-mode=ambient
   kubectl label pod <pod> -n <namespace> istio.io/dataplane-mode-
   kubectl patch <kind> <name> -n <namespace> --type=json \
     -p '[{"op":"remove","path":"/spec/template/metadata/labels/istio.io~1dataplane-mode"}]'
   ```

   Go to the next step once this command prints nothing. A pod it lists still sends its traffic through `ztunnel`, and loses DNS and outbound connections when `ztunnel` stops:

   ```bash
   kubectl get pods -A -o jsonpath='{range .items[?(@.metadata.annotations.ambient\.istio\.io/redirection)]}{.metadata.namespace}{"\t"}{.metadata.name}{"\n"}{end}'
   ```

2. Remove the Istio gateways and waypoints. Redeploy the applications that run in Istio mode without it, or delete their `Gateway` resources of the `istio` and `istio-waypoint` classes. Those left running answer 503 once Istio is installed again, see [Troubleshooting](troubleshooting.md#gateways-answer-503-after-istio-is-reinstalled):

   ```bash
   kubectl get gateways.gateway.networking.k8s.io -A
   kubectl delete gateways.gateway.networking.k8s.io <name> -n <namespace>
   ```

3. Delete the DaemonSets and wait until their pods are gone. Each `istio-cni-node` agent removes the plugin from its node before it exits. A `ztunnel` pod takes up to 30 seconds to close its connections:

   ```bash
   kubectl delete daemonset istio-cni-node ztunnel -n istio-system
   kubectl wait --for=delete pod -l k8s-app=istio-cni-node -n istio-system --timeout=120s
   kubectl wait --for=delete pod -l app=ztunnel -n istio-system --timeout=120s
   ```

   If Argo CD manages the release with self-heal turned on, first delete its Application with `--cascade=false`, or Argo CD creates the DaemonSets again.

4. Remove the rest of the release with the tool that installed it, for example `helm uninstall qubership-istio -n istio-system`, which also removes the cluster-scoped objects. Without such a tool, delete the namespace and then the cluster-scoped objects by name. Delete the webhook configurations right after the namespace: while they point at the deleted `istiod`, every write of an Istio resource in the cluster fails:

   ```bash
   kubectl delete namespace istio-system
   kubectl delete validatingwebhookconfiguration istio-validator-istio-system istiod-default-validator
   kubectl delete mutatingwebhookconfiguration istio-sidecar-injector
   kubectl delete clusterrole istio-cni istio-cni-ambient istio-cni-repair-role istio-reader-clusterrole-istio-system \
     istiod-clusterrole-istio-system istiod-gateway-controller-istio-system istiod-webhook-rbac
   kubectl delete clusterrolebinding istio-cni istio-cni-ambient istio-cni-repair-rolebinding istio-reader-clusterrole-istio-system \
     istiod-clusterrole-istio-system istiod-gateway-controller-istio-system istiod-webhook-rbac
   ```

   These are the names of a release in `istio-system`. Another Istio installation in the cluster has webhook configurations with the same names that call its own namespace, so first list the ones that call `istio-system`:

   ```bash
   kubectl get validatingwebhookconfigurations,mutatingwebhookconfigurations \
     -o jsonpath='{range .items[?(@.webhooks[0].clientConfig.service.namespace=="istio-system")]}{.kind}/{.metadata.name}{"\n"}{end}'
   ```

   Deleting the ClusterRoles and ClusterRoleBindings takes cluster administrator rights. Left in place, they bind only the service accounts of `istio-system`, which are gone with the namespace.

5. If Istio is not coming back, delete its CRDs. This deletes every Istio resource in the cluster:

   ```bash
   kubectl get crd -o name | grep '\.istio\.io$' | xargs kubectl delete
   ```

# See also

* [Namespace Enrollment into Istio Ambient Mesh](namespace-enrollment.md)
* [Troubleshooting](troubleshooting.md)
