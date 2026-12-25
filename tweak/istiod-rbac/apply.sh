#!/usr/bin/env bash
# Narrows istiod RBAC:
#   - replace wildcard resources and verbs in the upstream ClusterRoles with explicit lists;
#     done in the template source, because RBAC scanners read it without rendering
#   - wrap upstream ClusterRole as a partial and subtract broad webhook rules
#   - inject the resourceNames-scoped istiod-webhook-rbac.yaml
set -euo pipefail

# In bash 5.2 an '&' in a replacement means the matched text; keep replacements literal.
# The replacement in replace_rule is deliberately not quoted: bash 3.2, the one macOS ships,
# keeps quotes around it as literal characters.
shopt -u patsub_replacement 2> /dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHARTS_DIR="${1:?usage: apply.sh <charts-dir>}"
TPL_DIR="${CHARTS_DIR}/istiod/templates"

# replace_rule <file> <rule name> <expected matches> <old text> <new text>
# Replaces the whole upstream text of a rule. Any other number of matches means the upstream
# template changed, so the build stops instead of leaving a wildcard or a rule half changed.
replace_rule() {
  local file="$1" rule="$2" want="$3" old="$4" new="$5"
  local content rest got
  content="$(cat "${file}"; printf x)"
  content="${content%x}"
  rest="${content//"${old}"/}"
  got=$(( (${#content} - ${#rest}) / ${#old} ))
  if [[ "${got}" -ne "${want}" ]]; then
    echo "istiod-rbac: ${file}: rule '${rule}' found ${got} times, expected ${want}: upstream template changed, re-review RBAC" >&2
    exit 1
  fi
  printf '%s' "${content//"${old}"/${new}}" > "${file}"
}

ISTIO_CONFIG="$(cat "${SCRIPT_DIR}/rules-istio-config.yaml")"
GATEWAY_API="$(cat "${SCRIPT_DIR}/rules-gateway-api.yaml")"

replace_rule "${TPL_DIR}/clusterrole.yaml" "istio configuration" 1 \
'  - apiGroups: ["config.istio.io", "security.istio.io", "networking.istio.io", "authentication.istio.io", "rbac.istio.io", "telemetry.istio.io", "extensions.istio.io"]
    verbs: ["get", "watch", "list"]
    resources: ["*"]' \
  "${ISTIO_CONFIG}"

replace_rule "${TPL_DIR}/clusterrole.yaml" "kubernetes service apis" 1 \
'  - apiGroups: ["gateway.networking.k8s.io", "gateway.networking.x-k8s.io"]
    resources: ["*"]
    verbs: ["get", "watch", "list"]' \
  "${GATEWAY_API}"

replace_rule "${TPL_DIR}/clusterrole.yaml" "ingresses/status" 2 \
'    resources: ["ingresses/status"]
    verbs: ["*"]' \
'    resources: ["ingresses/status"]
    verbs: ["update", "patch"]'

replace_rule "${TPL_DIR}/reader-clusterrole.yaml" "istio configuration" 1 \
'  - apiGroups:
      - "config.istio.io"
      - "security.istio.io"
      - "networking.istio.io"
      - "authentication.istio.io"
      - "rbac.istio.io"
      - "telemetry.istio.io"
      - "extensions.istio.io"
    resources: ["*"]
    verbs: ["get", "list", "watch"]' \
  "${ISTIO_CONFIG}"

for f in clusterrole.yaml reader-clusterrole.yaml; do
  if grep -qF -e '"*"' -e "'*'" "${TPL_DIR}/${f}"; then
    echo "istiod-rbac: ${TPL_DIR}/${f}: a wildcard is left after the replacement" >&2
    exit 1
  fi
done

{
  echo '{{- define "qubership.istiod-clusterrole-upstream" -}}'
  cat "${TPL_DIR}/clusterrole.yaml"
  echo '{{- end -}}'
} > "${TPL_DIR}/_clusterrole-upstream.tpl"
rm "${TPL_DIR}/clusterrole.yaml"
cp "${SCRIPT_DIR}/istiod-clusterrole.yaml" "${TPL_DIR}/clusterrole.yaml"
cp "${SCRIPT_DIR}/istiod-webhook-rbac.yaml" "${TPL_DIR}/"
