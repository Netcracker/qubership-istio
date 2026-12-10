#!/usr/bin/env bash
set -euo pipefail

# Verifies that OpenShift does not render the NetworkAttachmentDefinition istio-cni, from rendered manifests only:
#   - PAAS_PLATFORM=OPENSHIFT and global.platform=openshift render no NetworkAttachmentDefinition,
#     which the upstream cni chart would put into the default namespace for provider: multus;
#   - the same render keeps the OpenShift paths of the cni agent: /etc/cni/multus/net.d, /var/lib/cni/bin
#     and chained: false;
#   - cni.cni.provider=multus brings the single NetworkAttachmentDefinition back, in default,
#     which shows that this test sees the object and that the nested key controls it;
#   - no platform keeps the upstream defaults and renders no NetworkAttachmentDefinition either.

RENDER_DIR="$(mktemp -d)"
trap 'rm -rf "${RENDER_DIR}"' EXIT

render() {
  local out="$1"
  shift
  helm template "${HELM_RELEASE}" "${HELM_CHART_PATH}" --namespace "${ISTIO_NAMESPACE}" "$@" > "${RENDER_DIR}/${out}.yaml"
}

nad_count() {
  yq -r 'select(.kind == "NetworkAttachmentDefinition") | .metadata.name' "${RENDER_DIR}/$1.yaml" | grep -c . || true
}

nad_namespaces() {
  yq -r 'select(.kind == "NetworkAttachmentDefinition") | .metadata.namespace' "${RENDER_DIR}/$1.yaml"
}

cni_volume_path() {
  yq -r "select(.kind == \"DaemonSet\" and .metadata.name == \"istio-cni-node\")
    | .spec.template.spec.volumes[] | select(.name == \"$2\") | .hostPath.path" "${RENDER_DIR}/$1.yaml"
}

cni_config() {
  yq -r "select(.kind == \"ConfigMap\" and .metadata.name == \"istio-cni-config\") | .data.$2" "${RENDER_DIR}/$1.yaml"
}

expect() {
  local what="$1" got="$2" want="$3"
  [[ "${got}" == "${want}" ]] || fail "${what}: expected '${want}', got '${got}'"
}

# --- 1. PAAS_PLATFORM=OPENSHIFT: no NetworkAttachmentDefinition, the OpenShift paths stay ---
render paas-openshift --set PAAS_PLATFORM=OPENSHIFT
expect "PAAS_PLATFORM=OPENSHIFT NetworkAttachmentDefinition count" "$(nad_count paas-openshift)" "0"
expect "PAAS_PLATFORM=OPENSHIFT CNI binary directory" "$(cni_volume_path paas-openshift cni-bin-dir)" "/var/lib/cni/bin"
expect "PAAS_PLATFORM=OPENSHIFT CNI config directory" "$(cni_volume_path paas-openshift cni-net-dir)" "/etc/cni/multus/net.d"
expect "PAAS_PLATFORM=OPENSHIFT chained CNI plugin" "$(cni_config paas-openshift CHAINED_CNI_PLUGIN)" "false"
expect "PAAS_PLATFORM=OPENSHIFT CNI config file name" "$(cni_config paas-openshift CNI_CONF_NAME)" "istio-cni.conf"

# --- 2. global.platform=openshift: the same ---
render openshift --set global.platform=openshift
expect "global.platform=openshift NetworkAttachmentDefinition count" "$(nad_count openshift)" "0"

# --- 3. cni.cni.provider=multus: the NetworkAttachmentDefinition is rendered again ---
render openshift-multus --set PAAS_PLATFORM=OPENSHIFT --set cni.cni.provider=multus
expect "cni.cni.provider=multus NetworkAttachmentDefinition count" "$(nad_count openshift-multus)" "1"
expect "cni.cni.provider=multus NetworkAttachmentDefinition namespace" "$(nad_namespaces openshift-multus)" "default"

# --- 4. No platform: the upstream defaults, no NetworkAttachmentDefinition ---
render none
expect "default NetworkAttachmentDefinition count" "$(nad_count none)" "0"
expect "default CNI binary directory" "$(cni_volume_path none cni-bin-dir)" "/opt/cni/bin"
expect "default CNI config directory" "$(cni_volume_path none cni-net-dir)" "/etc/cni/net.d"
expect "default chained CNI plugin" "$(cni_config none CHAINED_CNI_PLUGIN)" "true"
