#!/usr/bin/env bash
set -euo pipefail

# Verifies that a gateway does not send to not-Ready endpoints of a Service.
# PILOT_AUTO_SEND_UNHEALTHY_ENDPOINTS is left at its default, on since Istio
# 1.31. The not-Ready endpoint is published, and Istio sets the cluster panic
# threshold to 0, so Envoy does not use it:
#   - one Ready and one not-Ready endpoint: requests reach only the Ready pod;
#   - the Ready deployment scaled to zero: the gateway returns 503 and does not
#     reach the not-Ready pod.
# A gateway EnvoyFilter that calls a Service by cluster name is held to the
# same threshold. The rate limiter is one such filter; this test does not
# install it.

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

# GET /hostname. Sets GW_CODE, GW_HOST, GW_BODY.
# /hostname is {"hostname":"<pod name>"} with USE_REAL_HOSTNAME=true.
gw_probe() {
  local out
  out=$(mktemp)
  GW_CODE=$(curl -sS --max-time 5 -o "${out}" -w '%{http_code}' "http://127.0.0.1:18084/hostname" || true)
  if [ -z "${GW_CODE}" ]; then
    GW_CODE=000
  fi
  GW_HOST=$(jq -r '.hostname // empty' "${out}" 2>/dev/null || true)
  GW_BODY=$(tr '\n' ' ' < "${out}" | cut -c1-120)
  rm -f "${out}"
}

# While one endpoint is Ready, every request lands on the ready pod.
seen_unready=0
hits=0
for i in $(seq 1 30); do
  gw_probe
  if [ "${GW_CODE}" != "200" ] || [ -z "${GW_HOST}" ]; then
    printf 'Attempt %s: http=%s hostname=%s\n' "${i}" "${GW_CODE}" "${GW_HOST}"
    sleep 2
    continue
  fi
  hits=$((hits + 1))
  if [ "${GW_HOST}" = "${unready_pod}" ]; then
    seen_unready=1
  elif [ "${GW_HOST}" != "${ready_pod}" ]; then
    fail "hostname ${GW_HOST} is neither ${ready_pod} nor ${unready_pod}"
  fi
  [ "${hits}" -ge 10 ] && break
done
[ "${hits}" -ge 10 ] || fail "gateway did not answer 10 times while one endpoint was ready"
[ "${seen_unready}" = "0" ] || fail "unready pod ${unready_pod} received traffic while a ready endpoint existed"
echo "OK: ${hits} requests stayed on ${ready_pod}"

kubectl scale deployment/ready -n "${NS}" --replicas=0
kubectl wait pod -n "${NS}" -l track=ready --for=delete --timeout=120s

# No Ready endpoint. Panic threshold 0: 503, never the not-Ready pod.
# Five replies in a row, so endpoint discovery has settled after the scale-down.
closed=0
for i in $(seq 1 30); do
  gw_probe
  if [ "${GW_HOST}" = "${unready_pod}" ]; then
    fail "unready pod ${unready_pod} received traffic with no ready endpoint (http=${GW_CODE})"
  fi
  printf 'Attempt %s: http=%s hostname=%s body=%s\n' "${i}" "${GW_CODE}" "${GW_HOST}" "${GW_BODY}"
  if [ "${GW_CODE}" = "503" ]; then
    closed=$((closed + 1))
  else
    closed=0
  fi
  if [ "${closed}" -ge 5 ]; then
    echo "OK: with no ready endpoint, gateway returned 503 and did not use ${unready_pod}"
    exit 0
  fi
  sleep 2
done
fail "with no ready endpoint, expected HTTP 503 (last http=${GW_CODE} hostname=${GW_HOST} body=${GW_BODY})"
