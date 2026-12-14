#!/usr/bin/env bash
set -euo pipefail

# Verifies that a gateway uses unready endpoints of a Service only below the
# panic threshold. PILOT_AUTO_SEND_UNHEALTHY_ENDPOINTS is left at its default,
# on since Istio 1.31:
#   - one Ready and one not-Ready endpoint of the same Service: requests through
#     the gateway reach only the Ready pod (50% healthy is not below 50%);
#   - the Ready deployment scaled to zero: requests reach the not-Ready pod,
#     which is still serving.
# A gateway EnvoyFilter that calls a Service by cluster name sees these same
# endpoints. The rate limiter is one such filter; this test does not install it.

NS=unhealthy-endpoints
GW=unhealthy-gw
PF=""

cleanup() {
  if [ -n "${PF}" ]; then
    kill "${PF}" 2>/dev/null || true
    wait "${PF}" 2>/dev/null || true
  fi
  kubectl delete httproute backend -n "${NS}" --ignore-not-found
  kubectl delete gateways.gateway.networking.k8s.io "${GW}" -n "${ISTIO_NAMESPACE}" --ignore-not-found
  kubectl delete namespace "${NS}" --ignore-not-found --wait=false
}
trap cleanup EXIT

kubectl create namespace "${NS}"

# Two Deployments, one Service. Each Deployment keeps its own selector so the
# controllers do not adopt each other's pods. The Service selects app=echo.
kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ready
  namespace: ${NS}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: echo
      track: ready
  template:
    metadata:
      labels:
        app: echo
        track: ready
    spec:
      containers:
      - name: echo
        image: mccutchen/go-httpbin:v2.15.0
        env:
        - name: USE_REAL_HOSTNAME
          value: "true"
        ports:
        - containerPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: unready
  namespace: ${NS}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: echo
      track: unready
  template:
    metadata:
      labels:
        app: echo
        track: unready
    spec:
      containers:
      - name: echo
        image: mccutchen/go-httpbin:v2.15.0
        env:
        - name: USE_REAL_HOSTNAME
          value: "true"
        ports:
        - containerPort: 8080
        readinessProbe:
          httpGet:
            path: /status/500
            port: 8080
          periodSeconds: 1
          failureThreshold: 1
---
apiVersion: v1
kind: Service
metadata:
  name: echo
  namespace: ${NS}
spec:
  selector:
    app: echo
  ports:
  - port: 80
    targetPort: 8080
EOF

kubectl rollout status deployment/ready -n "${NS}" --timeout=180s

# The unready pod stays Running and not Ready: it serves /hostname, and its
# readiness probe gets 500. rollout status would wait for Ready forever.
for i in $(seq 1 24); do
  ready_n=$(kubectl get pod -n "${NS}" -l track=ready --field-selector=status.phase=Running -o json \
    | jq '[.items[] | select(.status.conditions[]? | .type=="Ready" and .status=="True")] | length')
  unready_n=$(kubectl get pod -n "${NS}" -l track=unready --field-selector=status.phase=Running -o json \
    | jq '[.items[] | select(.status.conditions[]? | .type=="Ready" and .status=="False")] | length')
  [ "${ready_n}" = "1" ] && [ "${unready_n}" = "1" ] && break
  echo "Attempt ${i}: ready=${ready_n} unready=${unready_n}"
  sleep 5
done
[ "${ready_n}" = "1" ] && [ "${unready_n}" = "1" ] || fail "expected one Ready and one not-Ready endpoint pod"

ready_pod=$(kubectl get pod -n "${NS}" -l track=ready -o jsonpath='{.items[0].metadata.name}')
unready_pod=$(kubectl get pod -n "${NS}" -l track=unready -o jsonpath='{.items[0].metadata.name}')

kubectl apply -f - <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: ${GW}
  namespace: ${ISTIO_NAMESPACE}
spec:
  gatewayClassName: istio
  listeners:
  - name: http
    protocol: HTTP
    port: 80
    allowedRoutes:
      namespaces:
        from: All
EOF
kubectl wait gateways.gateway.networking.k8s.io/"${GW}" -n "${ISTIO_NAMESPACE}" --for=condition=Programmed --timeout=180s
kubectl rollout status "deployment/${GW}-istio" -n "${ISTIO_NAMESPACE}" --timeout=180s

kubectl apply -f - <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: backend
  namespace: ${NS}
spec:
  parentRefs:
  - name: ${GW}
    namespace: ${ISTIO_NAMESPACE}
  rules:
  - backendRefs:
    - name: echo
      port: 80
EOF

status=""
for i in $(seq 1 24); do
  status=$(kubectl get httproute backend -n "${NS}" \
    -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}' 2>/dev/null || true)
  [ "${status}" = "True" ] && break
  echo "Attempt ${i}: HTTPRoute not accepted yet"
  sleep 5
done
[ "${status}" = "True" ] || fail "HTTPRoute backend was not accepted"

# One forward for the whole test. 18084 is not used by the other gateway tests.
kubectl port-forward -n "${ISTIO_NAMESPACE}" "svc/${GW}-istio" 18084:80 >/dev/null 2>&1 &
PF=$!
sleep 2

# /hostname is {"hostname":"<pod name>"} with USE_REAL_HOSTNAME=true.
gw_hostname() {
  local body rc=0
  body=$(curl -sf --max-time 5 "http://127.0.0.1:18084/hostname" || rc=$?)
  if [ "${rc}" -ne 0 ]; then
    echo "curl /hostname failed rc=${rc}" >&2
    return 1
  fi
  printf '%s' "${body}" | jq -er '.hostname'
}

# While one of two endpoints is ready (not below the panic threshold), every
# request lands on the ready pod.
seen_unready=0
hits=0
for i in $(seq 1 30); do
  host=$(gw_hostname || true)
  if [ -z "${host}" ]; then
    echo "Attempt ${i}: no response yet"
    sleep 2
    continue
  fi
  hits=$((hits + 1))
  if [ "${host}" = "${unready_pod}" ]; then
    seen_unready=1
  elif [ "${host}" != "${ready_pod}" ]; then
    fail "hostname ${host} is neither ${ready_pod} nor ${unready_pod}"
  fi
  [ "${hits}" -ge 10 ] && break
done
[ "${hits}" -ge 10 ] || fail "gateway did not answer 10 times while one endpoint was ready"
[ "${seen_unready}" = "0" ] || fail "unready pod ${unready_pod} received traffic while half the endpoints were ready"
echo "OK: ${hits} requests stayed on ${ready_pod}"

kubectl scale deployment/ready -n "${NS}" --replicas=0
kubectl wait pod -n "${NS}" -l track=ready --for=delete --timeout=120s

# No ready endpoint: panic mode sends to the unready pod.
got=""
for i in $(seq 1 30); do
  got=$(gw_hostname || true)
  if [ "${got}" = "${unready_pod}" ]; then
    echo "OK: with no ready endpoint, traffic reached ${unready_pod}"
    exit 0
  fi
  echo "Attempt ${i}: hostname='${got}', waiting for the unready pod"
  sleep 2
done
fail "with no ready endpoint, traffic did not reach ${unready_pod} (last hostname='${got}')"
