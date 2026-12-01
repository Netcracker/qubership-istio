#!/usr/bin/env bash
# Hardens the main containers of the cni and ztunnel DaemonSets:
#   - wrap the current daemonset.yaml in a define, so its output can be parsed, not patched
#   - replace it with cni.yaml or ztunnel.yaml, which change that output
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHARTS_DIR="${1:?usage: apply.sh <charts-dir>}"

for chart in cni ztunnel; do
  TPL_DIR="${CHARTS_DIR}/${chart}/templates"
  {
    echo "{{- define \"qubership.${chart}-daemonset-unhardened\" -}}"
    cat "${TPL_DIR}/daemonset.yaml"
    echo '{{- end -}}'
  } > "${TPL_DIR}/_daemonset-unhardened.tpl"
  cp "${SCRIPT_DIR}/${chart}.yaml" "${TPL_DIR}/daemonset.yaml"
done
