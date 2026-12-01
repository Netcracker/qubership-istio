#!/usr/bin/env bash
set -euo pipefail

# Renders the chart and checks what tweak/agent-security-context/ sets on install-cni and
# istio-proxy, and that the capabilities and the platform keys around it are still there.

RENDER="$(mktemp)"
trap 'rm -f "${RENDER}"' EXIT

# A yq expression on the pod spec of a DaemonSet: <daemonset> <expression>. The DaemonSet is
# selected first, because an expression that builds an array prints a line for every document.
pod_spec() {
  yq "select(.kind == \"DaemonSet\" and .metadata.name == \"$1\") | .spec.template.spec" "${RENDER}" | yq -r "$2"
}

expect() {
  local what="$1" got="$2" want="$3"
  [[ "${got}" == "${want}" ]] || fail "${what}: expected '${want}', got '${got}'"
}

check() {
  local name="$1"
  shift
  helm template "${HELM_RELEASE}" "${HELM_CHART_PATH}" --namespace "${ISTIO_NAMESPACE}" "$@" > "${RENDER}"

  local keys='.securityContext | [.allowPrivilegeEscalation, .readOnlyRootFilesystem, .seccompProfile.type, (.capabilities.add | length)] | join(" ")'
  expect "${name}: install-cni" \
    "$(pod_spec istio-cni-node ".containers[] | select(.name == \"install-cni\") | ${keys}")" "false true RuntimeDefault 5"
  expect "${name}: istio-proxy" \
    "$(pod_spec ztunnel ".containers[] | select(.name == \"istio-proxy\") | ${keys}")" "false true RuntimeDefault 3"

  expect "${name}: first mount of install-cni" \
    "$(pod_spec istio-cni-node '.containers[] | select(.name == "install-cni") | .volumeMounts[0] | .name + " " + .mountPath')" "run /run"
  expect "${name}: run volume" \
    "$(pod_spec istio-cni-node '.volumes[] | select(.name == "run") | .emptyDir.sizeLimit')" "1Mi"
}

check "defaults"
check "no node tuning" --set global.nodeTuning.enabled=false
check "openshift" --set global.platform=openshift
for ds in istio-cni-node ztunnel; do
  expect "openshift: seLinuxOptions of ${ds}" "$(pod_spec "${ds}" '.containers[0].securityContext.seLinuxOptions.type')" "spc_t"
done
