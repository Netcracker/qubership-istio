#!/usr/bin/env bash
set -eux

# Verifies the qubership RBAC narrowing applied by tweak/istiod-rbac/ on a live cluster:
#   - webhook write access is scoped to istiod's own webhooks via resourceNames
#     (tweak/istiod-rbac/istiod-clusterrole.yaml); list/watch stay cluster-wide;
#   - the wildcards of the upstream ClusterRole are replaced with explicit lists
#     (tweak/istiod-rbac/rules-*.yaml): istiod can still list and watch every Istio and
#     Gateway API type, can update the status of ingresses and nothing more, and its log
#     has no Forbidden errors. The same lists are checked in the templates by
#     tests/rbac-no-wildcards.
# Assert effective permissions through SubjectAccessReview, not rendered YAML.

# istiod ServiceAccount name; "-<revision>" suffix is omitted in this distribution
# because revision is empty. Update here if the chart starts setting a revision.
SA="system:serviceaccount:${ISTIO_NAMESPACE}:istiod"

# can <args...> -> true if istiod SA is allowed the action, false otherwise.
can() {
  [ "$(kubectl auth can-i "$@" --as="${SA}" 2>/dev/null)" = "yes" ]
}

assert_can() {
  if can "$@"; then
    echo "OK: istiod CAN '$*'"
  else
    fail "istiod should be allowed '$*' but is not"
  fi
}

assert_cannot() {
  if can "$@"; then
    fail "istiod should NOT be allowed '$*' but is"
  else
    echo "OK: istiod CANNOT '$*'"
  fi
}

# ---------------------------------------------------------------------------
# 1. Webhooks: write verbs only on istiod's own webhook configs (resourceNames),
#    collection verbs (list/watch) remain cluster-wide.
# ---------------------------------------------------------------------------
# istio omits the namespace suffix from the injector webhook name in istio-system;
# the validator always carries it.
INJECTOR="istio-sidecar-injector"
[ "${ISTIO_NAMESPACE}" = "istio-system" ] || INJECTOR="istio-sidecar-injector-${ISTIO_NAMESPACE}"
VALIDATOR="istio-validator-${ISTIO_NAMESPACE}"

assert_can    update "mutatingwebhookconfigurations/${INJECTOR}"
assert_can    list   mutatingwebhookconfigurations
assert_can    watch  mutatingwebhookconfigurations
# No name -> only an unrestricted rule would grant this; it was narrowed away.
assert_cannot update mutatingwebhookconfigurations
# A foreign webhook must not be writable.
assert_cannot update mutatingwebhookconfigurations/some-foreign-webhook

assert_can    update "validatingwebhookconfigurations/${VALIDATOR}"
# istiod's validation controller patches the runtime "istiod-default-validator"
# too; both names must be writable or istiod loops on a Forbidden error.
assert_can    update "validatingwebhookconfigurations/istiod-default-validator"
assert_can    list   validatingwebhookconfigurations
assert_cannot update validatingwebhookconfigurations
# patch was never granted for validating webhooks even by name.
assert_cannot patch  "validatingwebhookconfigurations/${VALIDATOR}"

echo "OK: webhook RBAC narrowed to istiod's own configurations"

# ---------------------------------------------------------------------------
# 2. No wildcards: the explicit lists of tweak/istiod-rbac/rules-*.yaml are enough for istiod.
# ---------------------------------------------------------------------------
# Istio configuration types, all of them must be listed and watched.
ISTIO_TYPES="
destinationrules.networking.istio.io envoyfilters.networking.istio.io gateways.networking.istio.io
proxyconfigs.networking.istio.io serviceentries.networking.istio.io sidecars.networking.istio.io
virtualservices.networking.istio.io workloadentries.networking.istio.io workloadgroups.networking.istio.io
authorizationpolicies.security.istio.io peerauthentications.security.istio.io requestauthentications.security.istio.io
telemetries.telemetry.istio.io trafficextensions.extensions.istio.io wasmplugins.extensions.istio.io"
for type in ${ISTIO_TYPES}; do
  assert_can list  "${type}"
  assert_can watch "${type}"
done

# Gateway API types: only those whose CRD is installed, the standard channel has fewer than istiod knows.
GATEWAY_API_TYPES="
backendtlspolicies.gateway.networking.k8s.io gatewayclasses.gateway.networking.k8s.io gateways.gateway.networking.k8s.io
grpcroutes.gateway.networking.k8s.io httproutes.gateway.networking.k8s.io listenersets.gateway.networking.k8s.io
referencegrants.gateway.networking.k8s.io tcproutes.gateway.networking.k8s.io tlsroutes.gateway.networking.k8s.io
udproutes.gateway.networking.k8s.io xbackends.gateway.networking.x-k8s.io xbackendtrafficpolicies.gateway.networking.x-k8s.io"
for type in ${GATEWAY_API_TYPES}; do
  # Only NotFound means the CRD is not installed; any other error is a failure of the check.
  if crd_out="$(kubectl get crd "${type}" -o name 2>&1)"; then
    assert_can list  "${type}"
    assert_can watch "${type}"
  elif [[ "${crd_out}" == *NotFound* ]]; then
    echo "SKIP: CRD ${type} is not installed"
  else
    fail "cannot read CRD ${type}: ${crd_out}"
  fi
done

# ingresses/status was "*"; istiod only updates the status.
assert_can    update ingresses.networking.k8s.io --subresource=status
assert_can    patch  ingresses.networking.k8s.io --subresource=status
assert_cannot delete ingresses.networking.k8s.io --subresource=status
assert_cannot create ingresses.networking.k8s.io --subresource=status

# A missing permission shows up as a Forbidden error of an informer in the log of istiod.
# The log is read first: when kubectl fails or prints nothing, grep would find nothing as well
# and the check would pass without having looked at any log.
ISTIOD_LOG="$(kubectl -n "${ISTIO_NAMESPACE}" logs -l app=istiod --tail=-1 2>&1)" \
  || fail "cannot read the istiod logs: ${ISTIOD_LOG}"
[ -n "${ISTIOD_LOG}" ] || fail "the istiod logs are empty"
if printf '%s\n' "${ISTIOD_LOG}" | grep -i forbidden; then
  fail "istiod logs contain 'forbidden'"
fi
echo "OK: no wildcards, istiod can read every type it needs"

echo "All istiod-rbac checks passed"
