#!/usr/bin/env bash
# Adds the template that puts the release namespace into discoverySelectors to the istiod subchart.
# Helm renders templates in reverse lexical order, so the zzx prefix places this one after
# zzz_profile.yaml and zzy_descope_legacy.yaml, which build the values, and before
# configmap.yaml, which reads meshConfig.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHARTS_DIR="${1:?usage: apply.sh <charts-dir>}"

cp "${SCRIPT_DIR}/zzx_istiod_select_release_namespace.yaml" "${CHARTS_DIR}/istiod/templates/"
