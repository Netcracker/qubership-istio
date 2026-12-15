#!/usr/bin/env bash
set -euo pipefail

# Renders the chart and checks what tweak/agent-node-affinity/ does to the node affinity of the
# istio-cni-node and ztunnel DaemonSets: nothing by default, and with
# global.nodeAgents.excludeControlPlane two DoesNotExist expressions in every non-empty node
# selector term, whether the user wrote the affinity or not. An empty term matches no node and
# stays as it is.

WORK="$(mktemp -d)"
RENDER="${WORK}/render.yaml"
trap 'rm -rf "${WORK}"' EXIT

CP="node-role.kubernetes.io/control-plane DoesNotExist"
MASTER="node-role.kubernetes.io/master DoesNotExist"
ARCH_AMD64="kubernetes.io/arch In amd64"
ARCH_ARM64="kubernetes.io/arch In arm64"

# A yq expression on the pod spec of a DaemonSet: <daemonset> <expression>. The DaemonSet is
# selected first, because an expression that builds an array prints a line for every document.
pod_spec() {
  yq "select(.kind == \"DaemonSet\" and .metadata.name == \"$1\") | .spec.template.spec" "${RENDER}" | yq -r "$2"
}

expect() {
  local what="$1" got="$2" want="$3"
  [[ "${got}" == "${want}" ]] || fail "${what}: expected '${want}', got '${got}'"
}

render() {
  helm template "${HELM_RELEASE}" "${1}" --namespace "${ISTIO_NAMESPACE}" "${@:2}" > "${RENDER}"
}

# The matchExpressions of one node selector term, as "<key> <operator> <values>" joined by "; ".
term() {
  pod_spec "$1" ".affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[$2].matchExpressions
    | map(.key + \" \" + .operator + ((.values // []) | if length > 0 then \" \" + join(\",\") else \"\" end))
    | join(\"; \")"
}

term_raw() {
  pod_spec "$1" ".affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[$2] | tojson"
}

# The matchFields of one node selector term, as "<key> <operator> <values>" joined by "; ".
term_fields() {
  pod_spec "$1" ".affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[$2].matchFields
    | map(.key + \" \" + .operator + ((.values // []) | if length > 0 then \" \" + join(\",\") else \"\" end))
    | join(\"; \")"
}

term_count() {
  pod_spec "$1" '.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms | length'
}

# The affinity the user wrote, for both agents. The first term and the preferred and anti-affinity
# rules must come out as they went in.
cat > "${WORK}/one-term.yaml" <<'EOF'
cni:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - {key: kubernetes.io/arch, operator: In, values: [amd64]}
      preferredDuringSchedulingIgnoredDuringExecution:
        - weight: 7
          preference:
            matchExpressions:
              - {key: disktype, operator: In, values: [ssd]}
    podAntiAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        - topologyKey: kubernetes.io/hostname
          labelSelector:
            matchLabels: {app: other}
ztunnel:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - {key: kubernetes.io/arch, operator: In, values: [amd64]}
      preferredDuringSchedulingIgnoredDuringExecution:
        - weight: 7
          preference:
            matchExpressions:
              - {key: disktype, operator: In, values: [ssd]}
    podAntiAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        - topologyKey: kubernetes.io/hostname
          labelSelector:
            matchLabels: {app: other}
EOF

cat > "${WORK}/two-terms.yaml" <<'EOF'
cni:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - {key: kubernetes.io/arch, operator: In, values: [amd64]}
          - matchExpressions:
              - {key: kubernetes.io/arch, operator: In, values: [arm64]}
ztunnel:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - {key: kubernetes.io/arch, operator: In, values: [amd64]}
          - matchExpressions:
              - {key: kubernetes.io/arch, operator: In, values: [arm64]}
EOF

# An empty term next to a term of the dedicated pool. The empty term matches no node, and has to
# stay empty: with the expressions it would match every worker.
cat > "${WORK}/empty-term.yaml" <<'EOF'
cni:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - {}
          - matchExpressions:
              - {key: dedicated, operator: In, values: [mesh]}
ztunnel:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - {}
          - matchExpressions:
              - {key: dedicated, operator: In, values: [mesh]}
EOF

# A term of matchFields only: its fields and the expressions all have to hold.
cat > "${WORK}/fields-term.yaml" <<'EOF'
cni:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchFields:
              - {key: metadata.name, operator: In, values: [some-node]}
ztunnel:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchFields:
              - {key: metadata.name, operator: In, values: [some-node]}
EOF

# The same affinity under cni.cni, where an older deployment parameter put it.
cat > "${WORK}/nested.yaml" <<'EOF'
cni:
  cni:
    affinity:
      nodeAffinity:
        requiredDuringSchedulingIgnoredDuringExecution:
          nodeSelectorTerms:
            - matchExpressions:
                - {key: kubernetes.io/arch, operator: In, values: [amd64]}
EOF

# --- 1. By default there is no affinity ---
render "${HELM_CHART_PATH}"
for ds in istio-cni-node ztunnel; do
  expect "defaults: affinity of ${ds}" "$(pod_spec "${ds}" '.affinity // "none"')" "none"
done

# --- 2. The switch, as a boolean and as the string a deployer passes ---
for set_flag in "--set" "--set-string"; do
  render "${HELM_CHART_PATH}" "${set_flag}" global.nodeAgents.excludeControlPlane=true
  for ds in istio-cni-node ztunnel; do
    expect "${set_flag} true: terms of ${ds}" "$(term_count "${ds}")" "1"
    expect "${set_flag} true: term of ${ds}" "$(term "${ds}" 0)" "${CP}; ${MASTER}"
  done
done

# --- 3. The switch off leaves the default ---
render "${HELM_CHART_PATH}" --set global.nodeAgents.excludeControlPlane=false
for ds in istio-cni-node ztunnel; do
  expect "false: affinity of ${ds}" "$(pod_spec "${ds}" '.affinity // "none"')" "none"
done

# --- 4. An affinity of the user gets the expressions in its term ---
render "${HELM_CHART_PATH}" -f "${WORK}/one-term.yaml" --set global.nodeAgents.excludeControlPlane=true
for ds in istio-cni-node ztunnel; do
  expect "one term: terms of ${ds}" "$(term_count "${ds}")" "1"
  expect "one term: term of ${ds}" "$(term "${ds}" 0)" "${ARCH_AMD64}; ${CP}; ${MASTER}"
  expect "one term: preferred rule of ${ds}" \
    "$(pod_spec "${ds}" '.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution[0] | (.weight | tostring) + " " + .preference.matchExpressions[0].key')" \
    "7 disktype"
  expect "one term: anti-affinity of ${ds}" \
    "$(pod_spec "${ds}" '.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0] | .topologyKey + " " + .labelSelector.matchLabels.app')" \
    "kubernetes.io/hostname other"
done

render "${HELM_CHART_PATH}" -f "${WORK}/two-terms.yaml" --set global.nodeAgents.excludeControlPlane=true
for ds in istio-cni-node ztunnel; do
  expect "two terms: terms of ${ds}" "$(term_count "${ds}")" "2"
  expect "two terms: first term of ${ds}" "$(term "${ds}" 0)" "${ARCH_AMD64}; ${CP}; ${MASTER}"
  expect "two terms: second term of ${ds}" "$(term "${ds}" 1)" "${ARCH_ARM64}; ${CP}; ${MASTER}"
done

render "${HELM_CHART_PATH}" -f "${WORK}/empty-term.yaml" --set global.nodeAgents.excludeControlPlane=true
for ds in istio-cni-node ztunnel; do
  expect "empty term: terms of ${ds}" "$(term_count "${ds}")" "2"
  expect "empty term: first term of ${ds}" "$(term_raw "${ds}" 0)" "{}"
  expect "empty term: second term of ${ds}" "$(term "${ds}" 1)" "dedicated In mesh; ${CP}; ${MASTER}"
done

render "${HELM_CHART_PATH}" -f "${WORK}/fields-term.yaml" --set global.nodeAgents.excludeControlPlane=true
for ds in istio-cni-node ztunnel; do
  expect "fields term: terms of ${ds}" "$(term_count "${ds}")" "1"
  expect "fields term: fields of ${ds}" "$(term_fields "${ds}" 0)" "metadata.name In some-node"
  expect "fields term: expressions of ${ds}" "$(term "${ds}" 0)" "${CP}; ${MASTER}"
done

# --- 5. The switch off leaves the affinity of the user as it is ---
render "${HELM_CHART_PATH}" -f "${WORK}/one-term.yaml" --set global.nodeAgents.excludeControlPlane=false
for ds in istio-cni-node ztunnel; do
  expect "false with an affinity: term of ${ds}" "$(term "${ds}" 0)" "${ARCH_AMD64}"
done

# --- 6. cni.cni.affinity reaches the DaemonSet the same way ---
render "${HELM_CHART_PATH}" -f "${WORK}/nested.yaml" --set global.nodeAgents.excludeControlPlane=true
expect "nested: term of istio-cni-node" "$(term istio-cni-node 0)" "${ARCH_AMD64}; ${CP}; ${MASTER}"
expect "nested: term of ztunnel" "$(term ztunnel 0)" "${CP}; ${MASTER}"

# --- 7. The platforms render ---
render "${HELM_CHART_PATH}" --set global.platform=openshift --set global.nodeAgents.excludeControlPlane=true
for ds in istio-cni-node ztunnel; do
  expect "openshift: term of ${ds}" "$(term "${ds}" 0)" "${CP}; ${MASTER}"
done

# --- 8. The default of a parent chart ---
# A parent chart redefines custom.nodeAgents.excludeControlPlane in a template of its own. The
# copy of the chart gets one that returns true, the way the delivery chart does.
cp -r "${HELM_CHART_PATH}" "${WORK}/delivery-chart"
cat > "${WORK}/delivery-chart/templates/_override.tpl" <<'EOF'
{{- define "custom.nodeAgents.excludeControlPlane" -}}true{{- end -}}
EOF
render "${WORK}/delivery-chart"
for ds in istio-cni-node ztunnel; do
  expect "parent default: term of ${ds}" "$(term "${ds}" 0)" "${CP}; ${MASTER}"
done
render "${WORK}/delivery-chart" --set global.nodeAgents.excludeControlPlane=false
for ds in istio-cni-node ztunnel; do
  expect "parent default, switch off: affinity of ${ds}" "$(pod_spec "${ds}" '.affinity // "none"')" "none"
done

echo "OK: agent node affinity"
