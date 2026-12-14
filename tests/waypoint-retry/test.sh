#!/usr/bin/env bash
set -euo pipefail

# Verifies the retry policy on a waypoint route for a Service in its namespace:
#   - meshConfig.defaultHttpRetryPolicy is left unset;
#   - the route is the outbound default, not the sidecar inbound policy that
#     defaultInboundHttpRetryPolicy disables;
#   - retry_policy is num_retries=2 and
#     retry_on=connect-failure,refused-stream,unavailable,cancelled,retriable-status-codes.
# The virtual host domain is "*". The Service is identified by the route config
# name inbound-vip|<port>|http|<hostname>. Read from the waypoint config dump.
# No traffic is sent.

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
# Port name http makes Istio build the HTTP chain. An unnamed port is sniffed
# and the inbound-vip HTTP route is not the one this test reads.
kubectl apply -f - <<EOF
apiVersion: v1
kind: Service
metadata:
  name: echo
  namespace: ${NS}
spec:
  selector:
    app: echo
  ports:
  - name: http
    port: 80
    targetPort: 8080
EOF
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
kubectl rollout status "deployment/${GW}" -n "${NS}" --timeout=180s

pod=$(kubectl get pod -n "${NS}" -l "gateway.networking.k8s.io/gateway-name=${GW}" -o jsonpath='{.items[0].metadata.name}')
[ -n "${pod}" ] || fail "waypoint pod not found"

# echo.<ns>.svc, without assuming the cluster domain.
HOST="echo.${NS}.svc"
policy=""
dump=""
for i in $(seq 1 24); do
  dump=$(kubectl exec -n "${NS}" "${pod}" -c istio-proxy -- pilot-agent request GET config_dump 2>/dev/null || true)
  policy=$(jq -c --arg host "${HOST}" '
    [ .configs[]?
      | select(.["@type"]? | tostring | test("RoutesConfigDump"))
      | ((.dynamic_route_configs // []) + (.static_route_configs // []))[]
      | .route_config
      | select((.name // "") | contains("inbound-vip|") and contains($host))
      | .virtual_hosts[0].routes[0].route.retry_policy
      | select(. != null)
    ] | .[0] // empty
  ' <<<"${dump}" 2>/dev/null || true)
  if [ -n "${policy}" ] && [ "${policy}" != "null" ]; then
    break
  fi
  echo "Attempt ${i}: no inbound-vip route for ${HOST} yet"
  sleep 5
done

if [ -z "${policy}" ] || [ "${policy}" = "null" ]; then
  echo "route config names:"
  jq -r '
    .configs[]?
    | select(.["@type"]? | tostring | test("RoutesConfigDump"))
    | ((.dynamic_route_configs // []) + (.static_route_configs // []))[]
    | .route_config.name // empty
  ' <<<"${dump}" 2>/dev/null || true
  fail "waypoint has no inbound-vip route for ${HOST}"
fi

# num_retries is a protobuf wrapper; config dump may print 2 or {"value": 2}.
got_retries=$(jq -r '.num_retries | if type == "object" then .value else . end' <<<"${policy}")
got_on=$(jq -r '.retry_on' <<<"${policy}")
if [ "${got_retries}" != "${WANT_RETRIES}" ] || [ "${got_on}" != "${WANT_RETRY_ON}" ]; then
  echo "${policy}"
  fail "waypoint retry policy: expected num_retries=${WANT_RETRIES} retry_on=${WANT_RETRY_ON}, got num_retries=${got_retries} retry_on=${got_on}"
fi
echo "OK: waypoint retry policy num_retries=${got_retries} retry_on=${got_on}"
