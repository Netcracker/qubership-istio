#!/usr/bin/env bash
set -euo pipefail

# Verifies global.nodeAgents.excludeControlPlane on a cluster with a tainted control-plane node
# (tests/kind-control-plane.yaml), on an installed release with the agents on every node:
#   - turning the switch on takes both agents off the control-plane node, and the istio-cni agent
#     removes its plugin and its kubeconfig from that node before it leaves, so a pod without
#     the mesh still starts there. A plugin left behind would hold a token that no longer works
#     and fail every new pod with "failed (add): Unauthorized";
#   - ambient traffic between the workers goes on;
#   - turning the switch off brings the agents and the plugin back.

CLUSTER="${KIND_CLUSTER_NAME:-istio-test}"
CP_NODE="${CLUSTER}-control-plane"
PROBE_IMAGE="registry.k8s.io/pause:3.10"
PROBE="control-plane-probe"
AMBIENT_NS=node-agents-ambient
# How long the API server keeps a token review. A pod started earlier than this after the
# agent left could pass on the cache and prove nothing.
TOKEN_CACHE_SECONDS=20
LOG_FILE="$(mktemp)"
LOG_PID=""

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/gateway.sh"

set_exclusion() {
  helm upgrade "${HELM_RELEASE}" "${HELM_CHART_PATH}" \
    --namespace "${ISTIO_NAMESPACE}" \
    --timeout 3m \
    --wait \
    --reuse-values \
    --set "global.nodeAgents.excludeControlPlane=$1"
}

# Leave the agents on every node whatever happens: a node without its agent is no use to the
# tests that follow, and the switch is a release value that would stay.
cleanup() {
  [ -z "${LOG_PID}" ] || kill "${LOG_PID}" 2>/dev/null || true
  set_exclusion false || true
  kubectl delete pod "${PROBE}" -n default --ignore-not-found --wait=false || true
  kubectl delete namespace "${AMBIENT_NS}" --ignore-not-found --wait=false || true
  rm -f "${LOG_FILE}"
}
trap cleanup EXIT

desired() {
  kubectl get "daemonset/$1" -n "${ISTIO_NAMESPACE}" -o jsonpath='{.status.desiredNumberScheduled}'
}

# Both agents want to run on <count> nodes, within two minutes.
wait_desired() {
  local want="$1" got=""
  for _ in $(seq 1 24); do
    got="$(desired istio-cni-node) $(desired ztunnel)"
    [ "${got}" == "${want} ${want}" ] && return 0
    sleep 5
  done
  fail "istio-cni-node and ztunnel want to run on '${got}' nodes, expected ${want} each"
}

wait_rollouts() {
  for ds in istio-cni-node ztunnel; do
    kubectl rollout status "daemonset/${ds}" -n "${ISTIO_NAMESPACE}" --timeout=180s
  done
}

# A pod without the mesh, placed on the control-plane node by name, which skips the scheduler and
# its taint check. It is the pod the plugin would fail if it were left behind.
run_probe() {
  kubectl delete pod "${PROBE}" -n default --ignore-not-found --wait=true
  kubectl apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${PROBE}
  namespace: default
spec:
  nodeName: ${CP_NODE}
  terminationGracePeriodSeconds: 0
  tolerations:
    - key: node-role.kubernetes.io/control-plane
      operator: Exists
      effect: NoSchedule
  containers:
    - name: pause
      image: ${PROBE_IMAGE}
EOF
  if ! kubectl wait "pod/${PROBE}" -n default --for=condition=Ready --timeout=90s; then
    kubectl describe pod "${PROBE}" -n default
    fail "a pod without the mesh did not start on ${CP_NODE}"
  fi
  if kubectl get events -n default --field-selector "involvedObject.name=${PROBE},reason=FailedCreatePodSandBox" \
      -o jsonpath='{.items[*].message}' | grep -q .; then
    fail "the pod on ${CP_NODE} had FailedCreatePodSandBox events"
  fi
}

# What the node holds of the plugin: the files of the CNI directory that mention istio-cni.
plugin_files() {
  docker exec "${CP_NODE}" sh -c 'grep -l istio-cni /etc/cni/net.d/* 2>/dev/null || true'
}

# --- 1. Before: the agents are on every node ---
NODES="$(kubectl get nodes -o name | wc -l)"
[ "${NODES}" -eq 3 ] || fail "expected a cluster of 3 nodes, got ${NODES}; use tests/kind-control-plane.yaml"
kubectl get node "${CP_NODE}" -o jsonpath='{.spec.taints[*].key}' | grep -q 'node-role.kubernetes.io/control-plane' ||
  fail "${CP_NODE} has no control-plane taint, so the cluster is not the one this test is about"
wait_desired 3
[ -n "$(plugin_files)" ] || fail "the plugin is not in the CNI directory of ${CP_NODE} before the switch"
echo "OK: the agents are on 3 nodes of 3, the plugin is on ${CP_NODE}"

apply_ambient_workloads

# --- 2. The agent on the control-plane node, followed while the switch goes on ---
AGENT="$(kubectl get pod -n "${ISTIO_NAMESPACE}" -l k8s-app=istio-cni-node \
  --field-selector "spec.nodeName=${CP_NODE}" -o jsonpath='{.items[0].metadata.name}')"
[ -n "${AGENT}" ] || fail "no istio-cni-node pod on ${CP_NODE}"
kubectl logs -f "${AGENT}" -n "${ISTIO_NAMESPACE}" -c install-cni > "${LOG_FILE}" 2>&1 &
LOG_PID=$!

# --- 3. On ---
set_exclusion true
kubectl wait --for=delete "pod/${AGENT}" -n "${ISTIO_NAMESPACE}" --timeout=180s
wait "${LOG_PID}" || true
LOG_PID=""
wait_rollouts
wait_desired 2

grep -q 'due to NodeAffinity rules, shutting down normally' "${LOG_FILE}" || {
  cat "${LOG_FILE}"
  fail "the agent did not report that the node affinity no longer matches ${CP_NODE}"
}
echo "OK: the agent on ${CP_NODE} saw the node affinity change and shut down normally"

[ -z "$(plugin_files)" ] || fail "the plugin is still in the CNI directory of ${CP_NODE}: $(plugin_files)"
docker exec "${CP_NODE}" sh -c 'test ! -e /var/run/istio-cni/istio-cni-kubeconfig' ||
  fail "the kubeconfig of the plugin is still on ${CP_NODE}"
echo "OK: the plugin and its kubeconfig are gone from ${CP_NODE}"

sleep "${TOKEN_CACHE_SECONDS}"
run_probe
echo "OK: a pod without the mesh starts on ${CP_NODE}"

SERVER_IP="$(kubectl get pod -n "${AMBIENT_NS}" -l app=server -o jsonpath='{.items[0].status.podIP}')"
[ -n "${SERVER_IP}" ] || fail "ambient server pod has no IP"
ambient_wait "-4" "${SERVER_IP}" "ambient pod-to-pod traffic between the workers"

# --- 4. Off: the agents come back ---
set_exclusion false
wait_rollouts
wait_desired 3

for _ in $(seq 1 12); do
  [ -n "$(plugin_files)" ] && break
  sleep 5
done
[ -n "$(plugin_files)" ] || fail "the plugin did not come back to the CNI directory of ${CP_NODE}"
echo "OK: the agents are on 3 nodes of 3, the plugin is back on ${CP_NODE}"

run_probe
echo "OK: a pod without the mesh starts on ${CP_NODE} with the agents back"
ambient_wait "-4" "${SERVER_IP}" "ambient pod-to-pod traffic with the agents back"
