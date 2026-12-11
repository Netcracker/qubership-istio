#!/usr/bin/env bash
# Adds the control-plane exclusion template to the cni and ztunnel subcharts.
# Helm renders templates in reverse lexical order, so the zzx prefix places this one after
# zzz_profile.yaml and zzy_descope_legacy.yaml, which lifts cni.cni.affinity to the top level,
# and before daemonset.yaml, which reads .Values.affinity.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHARTS_DIR="${1:?usage: apply.sh <charts-dir>}"

for chart in cni ztunnel; do
  cp "${SCRIPT_DIR}/zzx_agent_node_affinity.yaml" "${CHARTS_DIR}/${chart}/templates/"
done
