#!/usr/bin/env bash
set -eux

# Chart defaults: istiod creates istio-ca-root-cert only in labeled namespaces,
# and istio-ca-crl in none.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/utils.sh"

PLAIN_NS=discovery-plain
MESH_NS=discovery-mesh
CREATED=()

cleanup() {
  [ "${#CREATED[@]}" -eq 0 ] || kubectl delete namespace "${CREATED[@]}" --ignore-not-found
}
trap cleanup EXIT

expect_absent() {  # namespace configmap
  local names
  names=$(kubectl get configmap -n "$1" -o name)
  ! grep -qx "configmap/$2" <<<"${names}" || fail "istiod created $2 in $1"
  ok "no $2 in $1"
}

# The unlabeled namespace comes first: istiod has handled it by the time the
# labeled one gets its ConfigMap.
for ns in "${PLAIN_NS}" "${MESH_NS}"; do
  kubectl create namespace "${ns}"
  CREATED+=("${ns}")
done
kubectl label namespace "${MESH_NS}" istio.io/dataplane-mode=ambient
kubectl wait --for=create configmap/istio-ca-root-cert -n "${MESH_NS}" --timeout=60s
# istiod writes istio-ca-crl right after istio-ca-root-cert.
sleep 5

expect_absent "${PLAIN_NS}" istio-ca-root-cert
expect_absent "${PLAIN_NS}" istio-ca-crl
expect_absent "${MESH_NS}" istio-ca-crl
