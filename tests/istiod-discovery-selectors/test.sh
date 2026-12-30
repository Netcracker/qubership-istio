#!/usr/bin/env bash
set -euo pipefail

# Verifies, from rendered manifests only, what limits istiod to the mesh:
#   - by default discoverySelectors selects the ambient namespaces and the release namespace,
#     and istiod does not distribute the CA CRL;
#   - a list set by the user replaces the default one, and the release namespace is added to
#     it once;
#   - an empty list or null selects every namespace;
#   - the added selector follows the release namespace;
#   - CRL distribution can be switched back on.

RENDER_DIR="$(mktemp -d)"
trap 'rm -rf "${RENDER_DIR}"' EXIT

render() {
  local out="$1" namespace="$2"
  shift 2
  helm template "${HELM_RELEASE}" "${HELM_CHART_PATH}" --namespace "${namespace}" "$@" > "${RENDER_DIR}/${out}.yaml"
}

# mesh <render> <yq path in the mesh config>
mesh() {
  yq -r 'select(.kind == "ConfigMap" and .metadata.name == "istio") | .data.mesh' "${RENDER_DIR}/$1.yaml" | yq -r "$2"
}

# selectors <render>: one "<label>=<value>" per selector, in order, joined by commas.
selectors() {
  mesh "$1" '.discoverySelectors // [] | map(.matchLabels | to_entries | map(.key + "=" + .value) | join("&")) | join(",")'
}

ca_crl() {
  yq -r 'select(.kind == "Deployment" and .metadata.name == "istiod")
    | .spec.template.spec.containers[0].env[]
    | select(.name == "PILOT_ENABLE_CA_CRL") | .value' "${RENDER_DIR}/$1.yaml"
}

expect() {
  local what="$1" got="$2" want="$3"
  [[ "${got}" == "${want}" ]] || fail "${what}: expected '${want}', got '${got}'"
}

AMBIENT="istio.io/dataplane-mode=ambient"
OWN="kubernetes.io/metadata.name=${ISTIO_NAMESPACE}"

# --- 1. Defaults ---
render default "${ISTIO_NAMESPACE}"
expect "default selectors" "$(selectors default)" "${AMBIENT},${OWN}"
expect "default PILOT_ENABLE_CA_CRL" "$(ca_crl default)" "false"
expect "accessLogFile" "$(mesh default '.accessLogFile')" "/dev/stdout"
expect "numTrustedProxies" "$(mesh default '.defaultConfig.gatewayTopology.numTrustedProxies')" "1"

# --- 2. A list of the user's own replaces the default one ---
USER_SELECTOR='istiod.meshConfig.discoverySelectors=[{"matchLabels":{"team":"edge"}}]'
render own-list "${ISTIO_NAMESPACE}" --set-json "${USER_SELECTOR}"
expect "selectors with a list of the user's own" "$(selectors own-list)" "team=edge,${OWN}"

# --- 3. The release namespace is not added twice ---
render own-listed "${ISTIO_NAMESPACE}" --set-json \
  "istiod.meshConfig.discoverySelectors=[{\"matchLabels\":{\"kubernetes.io/metadata.name\":\"${ISTIO_NAMESPACE}\"}}]"
expect "selectors that already name the release namespace" "$(selectors own-listed)" "${OWN}"

# --- 4. An empty list or null selects every namespace ---
render empty "${ISTIO_NAMESPACE}" --set-json 'istiod.meshConfig.discoverySelectors=[]'
expect "selectors with an empty list" "$(selectors empty)" ""
render null "${ISTIO_NAMESPACE}" --set-json 'istiod.meshConfig.discoverySelectors=null'
expect "selectors with null" "$(selectors null)" ""

# --- 5. The added selector follows the release namespace ---
render other-namespace other-mesh-ns
expect "selectors in another namespace" "$(selectors other-namespace)" "${AMBIENT},kubernetes.io/metadata.name=other-mesh-ns"

# --- 6. CRL distribution can be switched back on ---
render ca-crl "${ISTIO_NAMESPACE}" --set-string istiod.env.PILOT_ENABLE_CA_CRL=true
expect "PILOT_ENABLE_CA_CRL set by the user" "$(ca_crl ca-crl)" "true"

echo "All istiod-discovery-selectors checks passed"
