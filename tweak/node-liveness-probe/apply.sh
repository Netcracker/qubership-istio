#!/usr/bin/env bash
# Adds livenessProbe to the cni and ztunnel DaemonSets, which upstream gives a readiness
# probe only. Runs after the tweaks that replace daemonset.yaml and wraps whatever template
# they left:
#   - wrap that daemonset.yaml in a define, so its output can be parsed, not patched
#   - delete the original, which would otherwise render a second DaemonSet
#   - copy the replacement daemonset.yaml, keeping the upstream name and render order
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHARTS_DIR="${1:?usage: apply.sh <charts-dir>}"

for chart in cni ztunnel; do
  TPL_DIR="${CHARTS_DIR}/${chart}/templates"
  if ! grep -q "include \"qubership.${chart}-daemonset-" "${TPL_DIR}/daemonset.yaml"; then
    echo "node-liveness-probe: ${TPL_DIR}/daemonset.yaml is still the upstream template; the tweaks that replace it must run first" >&2
    exit 1
  fi
  {
    echo "{{- define \"qubership.${chart}-daemonset-probe-upstream\" -}}"
    cat "${TPL_DIR}/daemonset.yaml"
    echo '{{- end -}}'
  } > "${TPL_DIR}/_daemonset-probe-upstream.tpl"
  rm "${TPL_DIR}/daemonset.yaml"
  sed "s/@CHART@/${chart}/g" "${SCRIPT_DIR}/daemonset.yaml" > "${TPL_DIR}/daemonset.yaml"
done
