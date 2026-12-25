#!/usr/bin/env bash
set -euo pipefail

# Checks that no Role or ClusterRole of the distribution grants a wildcard in apiGroups, resources
# or verbs, and that the explicit lists that replaced them are still complete:
#   - the source of the templates, base, cni, istiod and ztunnel included, because RBAC scanners
#     read the templates without rendering them;
#   - the render, with the default values, with enableAnalysis and on OpenShift;
#   - every Istio CRD of the chart is readable by istiod and by the reader role;
#   - istiod reads the known Gateway API types and every one it has a status rule for.

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

ISTIOD_ROLE="istiod-clusterrole-${ISTIO_NAMESPACE}"
READER_ROLE="istio-reader-clusterrole-${ISTIO_NAMESPACE}"
export ISTIO_NAMESPACE ISTIOD_ROLE READER_ROLE

# Prints "<file>:<line>: <role name>: <line text>" for every wildcard in apiGroups, resources or
# verbs of a Role or ClusterRole document. Documents are split by "---", other kinds are skipped.
read -r -d '' SCAN <<'EOF' || true
function flush(   i) {
  if (isrole) {
    for (i = 1; i <= nhits; i++) print hit[i] ": " name ": " text[i]
  }
  isrole = 0; nhits = 0; cur = ""; name = ""
}
function record() {
  nhits++
  hit[nhits] = FILENAME ":" FNR
  text[nhits] = $0
}
FNR == 1 { flush() }
/^---/ { flush(); next }
/^kind:[ \t]*(Role|ClusterRole)[ \t]*$/ { isrole = 1 }
/^[ \t]+name:/ { if (name == "") { name = $0; sub(/^[ \t]+name:[ \t]*/, "", name) } }
{
  if (match($0, /^[ \t]*(-[ \t]+)?(apiGroups|resources|verbs):/)) {
    rest = substr($0, RLENGTH + 1)
    cur = "list"
    if (rest ~ /["']\*["']/ || rest ~ /\[[ \t]*\*[ \t]*\]/) record()
  } else if ($0 ~ /^[ \t]*(-[ \t]+)?[A-Za-z]+:/) {
    cur = ""
  } else if (cur != "" && $0 ~ /^[ \t]*-[ \t]*["']?\*["']?[ \t]*(#.*)?$/) {
    record()
  }
}
END { flush() }
EOF

# --- Source: the templates of the chart and of every subchart --------------------------------

mkdir -p "${WORK}/src"
for archive in "${HELM_CHART_PATH}"/charts/*.tgz; do
  tar -xzf "${archive}" -C "${WORK}/src"
done
ls "${WORK}/src" > "${WORK}/subcharts"
for chart in base cni istiod ztunnel; do
  grep -qx "${chart}" "${WORK}/subcharts" || fail "subchart ${chart} is not in ${HELM_CHART_PATH}/charts"
done

find "${WORK}/src" "${HELM_CHART_PATH}/templates" -path '*/templates/*' \( -name '*.yaml' -o -name '*.tpl' \) -type f | sort > "${WORK}/files"
[[ -s "${WORK}/files" ]] || fail "no templates found"
xargs awk "${SCAN}" < "${WORK}/files" > "${WORK}/source-hits"
if [[ -s "${WORK}/source-hits" ]]; then
  cat "${WORK}/source-hits" >&2
  fail "wildcards in the source of Role or ClusterRole templates, see above"
fi
echo "OK: no wildcards in the source of $(wc -l < "${WORK}/files") templates"

# --- Render ----------------------------------------------------------------------------------

render() {
  local out="$1"
  shift
  helm template "${HELM_RELEASE}" "${HELM_CHART_PATH}" --namespace "${ISTIO_NAMESPACE}" "$@" > "${out}"
}

# The rendered documents as JSON, one per line. yq reads "*" in an expression as a glob, so the
# conditions are written in jq.
docs() {
  yq -N -o=json -I=0 '.' "$1" | jq -c 'select(type == "object")'
}

check_render() {
  local name="$1" out="$2" hits
  hits="$(docs "${out}" | jq -r 'select(.kind == "Role" or .kind == "ClusterRole") | .kind as $k | .metadata.name as $n | .rules[] | ((.apiGroups // []) + (.resources // []) + (.verbs // [])) | select(index("*") != null) | $k + "/" + $n' | sort -u)"
  if [[ -n "${hits}" ]]; then
    echo "${hits}" >&2
    fail "${name}: wildcards in the rendered roles, see above"
  fi
  echo "OK: ${name}: no wildcards in the rendered roles"
}

# The verbs of the rules of a ClusterRole that name a resource, one line per rule.
verbs_of() {
  local out="$1" role="$2" resource="$3"
  docs "${out}" | jq -r --arg role "${role}" --arg res "${resource}" 'select(.kind == "ClusterRole" and .metadata.name == $role) | .rules[] | select((.resources // []) | index($res)) | .verbs | join(",")'
}

# The verbs a ClusterRole grants on one type: <file> <role> <group> <plural>, sorted, on one line.
verbs_on() {
  local out="$1" role="$2" group="$3" plural="$4"
  docs "${out}" | jq -r --arg role "${role}" --arg g "${group}" --arg p "${plural}" 'select(.kind == "ClusterRole" and .metadata.name == $role) | .rules[] | select(((.apiGroups // []) | index($g)) and ((.resources // []) | index($p))) | .verbs[]' | sort -u | tr '\n' ' '
}

render "${WORK}/default.yaml"
render "${WORK}/analysis.yaml" --set global.istiod.enableAnalysis=true
render "${WORK}/openshift.yaml" --set global.platform=openshift
check_render "defaults" "${WORK}/default.yaml"
check_render "enableAnalysis" "${WORK}/analysis.yaml"
check_render "openshift" "${WORK}/openshift.yaml"

# enableAnalysis adds a second ingresses/status rule: this shows that the value reached the role.
got="$(verbs_of "${WORK}/default.yaml" "${ISTIOD_ROLE}" ingresses/status)"
[[ "${got}" == "update,patch" ]] || fail "defaults: verbs of ingresses/status: expected 'update,patch', got '${got}'"
got="$(verbs_of "${WORK}/analysis.yaml" "${ISTIOD_ROLE}" ingresses/status | tr '\n' ' ')"
[[ "${got}" == "update,patch update,patch " ]] || fail "enableAnalysis: verbs of the two ingresses/status rules: expected 'update,patch update,patch', got '${got}'"

# --- Completeness: Istio ---------------------------------------------------------------------

helm template "${HELM_RELEASE}" "${HELM_CHART_PATH}" --namespace "${ISTIO_NAMESPACE}" --include-crds > "${WORK}/with-crds.yaml"
docs "${WORK}/with-crds.yaml" | jq -r 'select(.kind == "CustomResourceDefinition" and (.spec.group | endswith(".istio.io"))) | .spec.group + " " + .spec.names.plural' | sort -u > "${WORK}/istio-crds"
[[ -s "${WORK}/istio-crds" ]] || fail "no *.istio.io CRDs found in the render with --include-crds"

missing=""
while read -r group plural; do
  for role in "${ISTIOD_ROLE}" "${READER_ROLE}"; do
    verbs="$(verbs_on "${WORK}/default.yaml" "${role}" "${group}" "${plural}")"
    for verb in get list watch; do
      [[ " ${verbs}" == *" ${verb} "* ]] || missing+="${role}: ${verb} ${plural}.${group}"$'\n'
    done
  done
done < "${WORK}/istio-crds"
if [[ -n "${missing}" ]]; then
  echo "${missing}" >&2
  fail "istiod or the reader role cannot read an Istio CRD of the chart, see above"
fi
echo "OK: both roles read all $(wc -l < "${WORK}/istio-crds") Istio CRDs of the chart"

# --- Completeness: Gateway API ---------------------------------------------------------------

# A new type does not change the text of the wildcard rule that the tweak replaces. Upstream names
# the types it writes the status of one by one, so those are taken from the rendered role. A type
# without a status rule is not detected.
docs "${WORK}/default.yaml" | jq -r --arg role "${ISTIOD_ROLE}" 'select(.kind == "ClusterRole" and .metadata.name == $role) | .rules[] | .apiGroups[]? as $g | select($g == "gateway.networking.k8s.io" or $g == "gateway.networking.x-k8s.io") | .resources[]? | select(endswith("/status")) | $g + "/" + rtrimstr("/status")' | sort -u > "${WORK}/status-types"
[[ -s "${WORK}/status-types" ]] || fail "no Gateway API status rules found in ${ISTIOD_ROLE}"

# The fixed list keeps the known types checked even if upstream drops their status rule.
printf '%s\n' gateway.networking.k8s.io/{backendtlspolicies,gatewayclasses,gateways,grpcroutes,httproutes,listenersets,referencegrants,tcproutes,tlsroutes,udproutes} \
  gateway.networking.x-k8s.io/{xbackends,xbackendtrafficpolicies} | sort -u - "${WORK}/status-types" > "${WORK}/gateway-types"

missing=""
while read -r type; do
  group="${type%/*}"
  plural="${type#*/}"
  verbs="$(verbs_on "${WORK}/default.yaml" "${ISTIOD_ROLE}" "${group}" "${plural}")"
  for verb in get list watch; do
    [[ " ${verbs}" == *" ${verb} "* ]] || missing+="${ISTIOD_ROLE}: ${verb} ${plural}.${group}"$'\n'
  done
done < "${WORK}/gateway-types"
if [[ -n "${missing}" ]]; then
  echo "${missing}" >&2
  fail "istiod cannot read a Gateway API type, see above"
fi
echo "OK: istiod reads all $(wc -l < "${WORK}/gateway-types") Gateway API types"
