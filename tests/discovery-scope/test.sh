#!/usr/bin/env bash
set -eux

# ---------------------------------------------------------------------------
# meshConfig.discoverySelectors and PILOT_ENABLE_CA_CRL of the chart, on a cluster.
#
# The label: a namespace gets istio-ca-root-cert while it has the ambient label and
# never istio-ca-crl. istiod does not delete the ConfigMap when the label goes, and
# does not create it again.
#
# An upgrade with live gateways: the release is switched to the vanilla behavior,
# with a gateway in a labelled and in an unlabelled namespace, and upgraded back to
# the chart defaults. The gateway of the labelled namespace keeps working. The one
# of the unlabelled namespace gets no changes until the label is there; what its old
# listener answers meanwhile is only logged.
#
# The test leaves the release with the values it had.
# ---------------------------------------------------------------------------

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${TEST_DIR}/../lib/utils.sh"

LABEL_NS=discovery-label
MESH_NS=discovery-mesh
PLAIN_NS=discovery-plain
GW_NAME=discovery-gw
NEW_PORT=8081
LOCAL_PORT=18084
AMBIENT_LABEL=istio.io/dataplane-mode

VALUES_FILE="$(mktemp)"
helm get values "${HELM_RELEASE}" -n "${ISTIO_NAMESPACE}" -o yaml > "${VALUES_FILE}"
CHANGED=""

upgrade() {
  helm upgrade "${HELM_RELEASE}" "${HELM_CHART_PATH}" \
    --namespace "${ISTIO_NAMESPACE}" \
    --timeout 3m \
    --wait \
    "$@"
  kubectl rollout status deployment/istiod -n "${ISTIO_NAMESPACE}" --timeout=180s
}

# The values the release had before the test, on top of the chart defaults.
restore_values() {
  upgrade --reset-values -f "${VALUES_FILE}"
}

cleanup() {
  local rc=$?
  if [ "${rc}" -ne 0 ]; then
    kubectl get pods,services,gateways.gateway.networking.k8s.io,httproutes -n "${MESH_NS}" -o wide || true
    kubectl get pods,services,gateways.gateway.networking.k8s.io,httproutes -n "${PLAIN_NS}" -o wide || true
    kubectl logs -n "${ISTIO_NAMESPACE}" deployment/istiod --tail=100 || true
  fi
  [ -z "${CHANGED}" ] || restore_values || true
  kubectl delete namespace "${LABEL_NS}" "${MESH_NS}" "${PLAIN_NS}" --ignore-not-found
  rm -f "${VALUES_FILE}"
}
trap cleanup EXIT

has_configmap() {
  kubectl get configmap "$2" -n "$1" >/dev/null 2>&1
}

wait_configmap() {
  for _ in $(seq 1 30); do
    has_configmap "$1" "$2" && { ok "$2 is in $1"; return 0; }
    sleep 2
  done
  fail "$2 did not appear in $1"
}

# expect_no_configmap <namespace> <name>: absent for 30 seconds.
expect_no_configmap() {
  for _ in $(seq 1 6); do
    sleep 5
    ! has_configmap "$1" "$2" || fail "$2 appeared in $1"
  done
  ok "no $2 in $1"
}

# http_code <namespace> <gateway port>: the status of GET /get through the gateway, 000 for no answer.
http_code() {
  local pid code
  kubectl port-forward -n "$1" "svc/${GW_NAME}-istio" "${LOCAL_PORT}:$2" >/dev/null 2>&1 &
  pid=$!
  sleep 2
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:${LOCAL_PORT}/get") || true
  kill "${pid}" 2>/dev/null || true
  wait "${pid}" 2>/dev/null || true
  echo "${code}"
}

# expect_200 <namespace> <gateway port> <attempts>
expect_200() {
  local code=""
  for _ in $(seq 1 "$3"); do
    code=$(http_code "$1" "$2")
    [ "${code}" = 200 ] && { ok "gateway of $1 answers 200 on port $2"; return 0; }
    sleep 3
  done
  fail "gateway of $1 on port $2: expected 200, got '${code}'"
}

service_ports() {
  kubectl get service "${GW_NAME}-istio" -n "$1" -o jsonpath='{.spec.ports[*].port}'
}

gateway_ready() {
  kubectl wait gateways.gateway.networking.k8s.io/"${GW_NAME}" -n "$1" --for=condition=Programmed --timeout=180s
  kubectl rollout status "deployment/${GW_NAME}-istio" -n "$1" --timeout=180s
}

# backend_and_gateway <namespace>
backend_and_gateway() {
  kubectl create deployment backend --image=mccutchen/go-httpbin:v2.15.0 --port=8080 -n "$1"
  kubectl expose deployment backend --port=80 --target-port=8080 -n "$1"
  kubectl rollout status deployment/backend -n "$1" --timeout=120s
  fixtures_apply --set-string "gateway.name=${GW_NAME},gateway.namespace=$1"
  fixtures_apply \
    --set-string "httpRoute.name=backend,httpRoute.namespace=$1" \
    --set-string "httpRoute.gateway=${GW_NAME},httpRoute.gatewayNamespace=$1" \
    --set-string "httpRoute.backend=backend"
  gateway_ready "$1"
}

add_listener() {
  kubectl patch gateways.gateway.networking.k8s.io "${GW_NAME}" -n "$1" --type=json -p \
    "[{\"op\":\"add\",\"path\":\"/spec/listeners/-\",\"value\":{\"name\":\"new\",\"protocol\":\"HTTP\",\"port\":${NEW_PORT}}}]"
}

# ---------------------------------------------------------------------------
# 1. The label
# ---------------------------------------------------------------------------
kubectl create namespace "${LABEL_NS}"
expect_no_configmap "${LABEL_NS}" istio-ca-root-cert
! has_configmap "${LABEL_NS}" istio-ca-crl || fail "istio-ca-crl in ${LABEL_NS}"

kubectl label namespace "${LABEL_NS}" "${AMBIENT_LABEL}=ambient"
wait_configmap "${LABEL_NS}" istio-ca-root-cert
expect_no_configmap "${LABEL_NS}" istio-ca-crl

kubectl label namespace "${LABEL_NS}" "${AMBIENT_LABEL}-"
sleep 10
has_configmap "${LABEL_NS}" istio-ca-root-cert || fail "istio-ca-root-cert was deleted with the label"
kubectl delete configmap istio-ca-root-cert -n "${LABEL_NS}"
expect_no_configmap "${LABEL_NS}" istio-ca-root-cert

kubectl label namespace "${LABEL_NS}" "${AMBIENT_LABEL}=ambient"
wait_configmap "${LABEL_NS}" istio-ca-root-cert

# ---------------------------------------------------------------------------
# 2. The vanilla behavior, with live gateways in both namespaces
# ---------------------------------------------------------------------------
CHANGED=true
upgrade --reuse-values \
  --set-json 'istiod.meshConfig.discoverySelectors=[]' \
  --set-string 'istiod.env.PILOT_ENABLE_CA_CRL=true'

kubectl create namespace "${MESH_NS}"
kubectl label namespace "${MESH_NS}" "${AMBIENT_LABEL}=ambient"
kubectl create namespace "${PLAIN_NS}"

for ns in "${MESH_NS}" "${PLAIN_NS}"; do
  wait_configmap "${ns}" istio-ca-crl
  backend_and_gateway "${ns}"
  expect_200 "${ns}" 80 12
done

kubectl run client --image=curlimages/curl:8.5.0 --restart=Never -n "${MESH_NS}" -- sleep 900
kubectl wait pod/client -n "${MESH_NS}" --for=condition=Ready --timeout=120s

# ---------------------------------------------------------------------------
# 3. Upgrade to the chart defaults
# ---------------------------------------------------------------------------
restore_values
CHANGED=""

# The labelled namespace: no interruption, also after a restart of the gateway.
expect_200 "${MESH_NS}" 80 3
kubectl rollout restart "deployment/${GW_NAME}-istio" -n "${MESH_NS}"
gateway_ready "${MESH_NS}"
expect_200 "${MESH_NS}" 80 12

# The unlabelled namespace: a new listener is not applied.
log "discovery-scope result: unlabelled gateway, old listener after the upgrade: $(http_code "${PLAIN_NS}" 80)"
add_listener "${PLAIN_NS}"
for _ in $(seq 1 6); do
  sleep 5
  if service_ports "${PLAIN_NS}" | grep -qw "${NEW_PORT}"; then
    fail "the new listener of the unlabelled namespace reached the Service"
  fi
done
ok "the new listener of the unlabelled namespace is not applied"
log "discovery-scope result: unlabelled gateway, old listener before a restart: $(http_code "${PLAIN_NS}" 80)"

kubectl rollout restart "deployment/${GW_NAME}-istio" -n "${PLAIN_NS}"
if kubectl rollout status "deployment/${GW_NAME}-istio" -n "${PLAIN_NS}" --timeout=90s; then
  log "discovery-scope result: unlabelled gateway, the restart finished"
else
  log "discovery-scope result: unlabelled gateway, the restart did not finish in 90s"
fi
sleep 15
kubectl get pods -n "${PLAIN_NS}" -o wide
log "discovery-scope result: unlabelled gateway, old listener after a restart: $(http_code "${PLAIN_NS}" 80)"

# A pod of the mesh still reaches a Service istiod does not see.
kubectl exec -n "${MESH_NS}" client -- \
  curl -sf --retry 6 --retry-delay 5 --retry-all-errors --max-time 10 -o /dev/null "http://backend.${PLAIN_NS}.svc.cluster.local/get"
ok "a pod of the mesh reaches a Service outside the selectors"

# ---------------------------------------------------------------------------
# 4. The label brings the gateway back
# ---------------------------------------------------------------------------
kubectl label namespace "${PLAIN_NS}" "${AMBIENT_LABEL}=ambient"
for _ in $(seq 1 30); do
  service_ports "${PLAIN_NS}" | grep -qw "${NEW_PORT}" && break
  sleep 3
done
service_ports "${PLAIN_NS}" | grep -qw "${NEW_PORT}" || fail "the new listener did not reach the Service after the label"
gateway_ready "${PLAIN_NS}"
expect_200 "${PLAIN_NS}" 80 12
expect_200 "${PLAIN_NS}" "${NEW_PORT}" 12

echo "discovery-scope passed"
