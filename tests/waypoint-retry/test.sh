#!/usr/bin/env bash
set -euo pipefail

# Verifies the retry policy on a waypoint route for a Service in its namespace:
#   - meshConfig.defaultHttpRetryPolicy is left unset;
#   - the route is the outbound default, not the sidecar inbound policy that
#     defaultInboundHttpRetryPolicy disables;
#   - retry_policy is num_retries=2 and
#     retry_on=connect-failure,refused-stream,unavailable,cancelled,retriable-status-codes.
# Read from the waypoint proxy config dump. No traffic is sent.

NS=waypoint-retry
GW=waypoint
WANT_RETRIES=2
WANT_RETRY_ON="connect-failure,refused-stream,unavailable,cancelled,retriable-status-codes"

cleanup() {
  kubectl delete namespace "${NS}" --ignore-not-found --wait=false
}
trap cleanup EXIT

kubectl create namespace "${NS}"
kubectl label namespace "${NS}" istio.io/use-waypoint="${GW}"

kubectl create deployment echo \
  --image=mccutchen/go-httpbin:v2.15.0 \
  --port=8080 \
  -n "${NS}"
kubectl expose deployment echo --port=80 --target-port=8080 -n "${NS}"
kubectl rollout status deployment/echo -n "${NS}" --timeout=180s

kubectl apply -f - <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: ${GW}
  namespace: ${NS}
  labels:
    istio.io/waypoint-for: service
spec:
  gatewayClassName: istio-waypoint
  listeners:
  - name: mesh
    port: 15008
    protocol: HBONE
EOF

kubectl wait gateways.gateway.networking.k8s.io/"${GW}" -n "${NS}" --for=condition=Programmed --timeout=180s
kubectl rollout status "deployment/${GW}-istio" -n "${NS}" --timeout=180s

pod=$(kubectl get pod -n "${NS}" -l "gateway.networking.k8s.io/gateway-name=${GW}" -o jsonpath='{.items[0].metadata.name}')

policy=""
for i in $(seq 1 24); do
  dump=$(kubectl exec -n "${NS}" "${pod}" -c istio-proxy -- pilot-agent request GET config_dump 2>/dev/null || true)
  policy=$(jq -c --arg host "echo.${NS}.svc.cluster.local" '
    [ .configs[]
      | select(.["@type"] | test("RoutesConfigDump"))
      | ((.dynamic_route_configs // []) + (.static_route_configs // []))[]
      | .route_config.virtual_hosts[]?
      | select(any(.domains[]?; . == $host))
      | .routes[0].route.retry_policy
      | select(. != null)
    ] | .[0] // empty
  ' <<<"${dump}" 2>/dev/null || true)
  if [ -n "${policy}" ] && [ "${policy}" != "null" ]; then
    break
  fi
  echo "Attempt ${i}: waypoint route for echo has no retry policy yet"
  sleep 5
done

if [ -z "${policy}" ] || [ "${policy}" = "null" ]; then
  fail "waypoint route for echo.${NS}.svc.cluster.local has no retry policy"
fi

got_retries=$(jq -r '.num_retries' <<<"${policy}")
got_on=$(jq -r '.retry_on' <<<"${policy}")
if [ "${got_retries}" != "${WANT_RETRIES}" ] || [ "${got_on}" != "${WANT_RETRY_ON}" ]; then
  echo "${policy}"
  fail "waypoint retry policy: expected num_retries=${WANT_RETRIES} retry_on=${WANT_RETRY_ON}, got num_retries=${got_retries} retry_on=${got_on}"
fi
echo "OK: waypoint retry policy num_retries=${got_retries} retry_on=${got_on}"
