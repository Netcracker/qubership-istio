# AGENTS.md

Guidance for AI coding agents working in `qubership-istio`: an umbrella Helm chart that installs Istio Ambient Mesh (`base`, `cni`, `istiod`, `ztunnel`) and a `FROM scratch` transfer image that carries the assembled chart. Nothing here is compiled; the work is Helm templates, shell patch scripts and tests.

## Repository layout

- `helm-templates/qubership-istio/`: the umbrella chart.
  - `Chart.yaml`: four upstream dependencies (`base`, `cni`, `istiod`, `ztunnel`), all on one version.
  - `values.yaml`: our defaults. Upstream `global.*` stays under `global`; subchart values go under `base.*`, `cni.*`, `istiod.*`, `ztunnel.*`. Our own top-level keys: `MONITORING_ENABLED`, `monitoring`, `ENABLE_PRIVILEGED_PSS`, `patchPss` (and the commented `PAAS_PLATFORM`).
  - `templates/`: our own templates (`_tweak.tpl`, `_platform.tpl`, `PatchPss.yaml`, monitors, `Dashboard.yaml`).
  - `dashboards/`: Grafana dashboards adapted from upstream.
- `tweak/`: `tweak.sh` plus one folder per patch (`<name>/apply.sh`). They patch the downloaded upstream subcharts.
- `tests/`: `test-suite.sh`, `lib/` (shared helpers), `kind-ipv4.yaml`, `kind-ipv6.yaml`, `kind-dual-stack.yaml`, and one folder per test (`<name>/test.sh`).
- `agent-packages/istio-dashboard-adapter/`: APM package describing how our dashboards differ from upstream.
- `docs/public/` (user documentation), `docs/internal/` (sizing model), `Dockerfile` (transfer image).
- `.github/workflows/`: `docker-publish.yml` (build), `integration-test.yml` (lint and tests), `docker-release.yaml` (release).

Architecture and parameters are not repeated here: see [README.md](README.md) and [docs/public/installation.md](docs/public/installation.md).

## Backward compatibility

These contracts must not break. If a change would break one, stop and ask a human before editing.

- **Helm values.** Do not rename or remove a parameter listed in `README.md` (Key Configuration) or in `docs/public/installation.md` (parameter tables). A new parameter needs a default under which `helm template` output stays the same.
- **Upstream values.** Keep `global.*` keys (`profile`, `hub`, `istioNamespace`, `proxy`, `kubectl`, `nodeTuning`) under `global`, and subchart values under `base.*`, `cni.*`, `istiod.*`, `ztunnel.*` (for example `base.base.validationFailurePolicy` and `istiod.base.validationFailurePolicy`). Do not add a prefix in this repository's `values.yaml`; only a parent chart that uses this chart as a subchart prefixes keys with `qubership-istio.` (see `README.md`).
- **Registry stubs.** The empty `define "custom.docker.registry"` and `define "custom.kubectl.registry"` in `templates/_tweak.tpl` are intentional: the parent chart fills them. Do not remove or fill them.
- **CRDs.** They come from the upstream `base` subchart. Do not add, copy or edit CRDs in this repository.
- **Namespace.** CI installs and tests only `istio-system`, one release per cluster: a second release collides on the cluster-scoped objects of `base` (CRDs, `istiod-default-validator`) and on the per-node agents `ztunnel` and `istio-cni`. New code must still respect the namespace the chart is deployed to and never hardcode `istio-system`:
  - Objects of the release use `.Release.Namespace` (`tweak/cni-exclude-release-namespace`, `tweak/openshift-trusted-ztunnel`). Where upstream addresses istiod (ztunnel `CA_ADDRESS` and `XDS_ADDRESS`, the validation webhook service) use `.Values.global.istioNamespace`; it defaults to `istio-system` in `values.yaml` and must equal the release namespace. `tweak/istiod-rbac/istiod-webhook-rbac.yaml` shows a release namespace other than `istio-system`.
  - In `tests/`, read `${ISTIO_NAMESPACE}` and `${HELM_RELEASE}`, which `tests/test-suite.sh` exports. Do not copy the two literal `istio-system` lines in the fixtures of `tests/num-trusted-proxies/test.sh`.
  - Check: `git diff -U0 origin/main -- helm-templates tweak tests | grep '^+.*istio-system'` prints nothing.
- **Dependency versions.** Change all four `dependencies[].version` in `Chart.yaml` together. CI reads `dependencies[0].version` for the image tag, and renovate groups the four.
- **Image tag format.** `<istio version>-<qubership-istio version or branch>`. `docker-publish.yml` composes it; do not change the format.

## Prohibited actions

- Do not edit unpacked upstream subcharts or files inside `charts/*.tgz`. A change to upstream behaviour goes in `tweak/<name>/` (see "New tweak" below) and is registered in `tweak/tweak.sh`.
- Do not run `helm dependency build` or `helm dependency update` after `tweak/tweak.sh`. They download vanilla subcharts again and erase every tweak.
- Do not commit build outputs: `helm-templates/qubership-istio/charts/`, `effective-images.yaml`, `.tmp/`. `.gitignore` covers only `.tmp/`.
- Do not change the pinned commit SHAs in `uses:` lines of workflows. Renovate updates them.
- Do not push to `main` and do not start `docker-release.yaml`. A human does both.
- Do not put ticket keys or links to internal systems into code, docs, commits or PR text. This repository is public.

## Generated and build outputs

Nothing is generated by a tool you run once. The chart is assembled in a fixed order, as CI does in `docker-publish.yml`:

```bash
helm dependency build helm-templates/qubership-istio   # writes charts/*.tgz
bash tweak/tweak.sh                                     # unpacks cni, istiod, ztunnel, patches them, packs them back
```

- `charts/*.tgz`: written by the two commands above. Never edit by hand.
- `effective-images.yaml`: written by CI from `helm template` output (`docker-publish.yml`, step "Stamp chart version"). Never create it by hand.
- To start from scratch, run:

```bash
rm -rf helm-templates/qubership-istio/charts helm-templates/qubership-istio/effective-images.yaml .tmp
```

- Tweak check, after assembly. Every one of the ten tweaks in `tweak/tweak.sh` leaves at least one marker file in a package. The check passes when it prints no `missing` line. A file that is not on the list is not checked, so add the marker of a new tweak:

```bash
(cd helm-templates/qubership-istio/charts && for e in \
  cni:zzx_cni_exclude_release_namespace.yaml cni:zzx_gke_cni_bin_dir.yaml cni:zzzz_tweak.yaml \
  cni:_daemonset-upstream.tpl cni:_daemonset-unhardened.tpl cni:_daemonset-probe-upstream.tpl \
  ztunnel:zzzz_tweak.yaml ztunnel:_daemonset-upstream.tpl ztunnel:_daemonset-unhardened.tpl ztunnel:_daemonset-probe-upstream.tpl \
  istiod:zzzz_tweak.yaml istiod:zzzz_openshift_trusted_ztunnel.yaml istiod:_clusterrole-upstream.tpl \
  istiod:istiod-webhook-rbac.yaml istiod:_service-upstream.tpl istiod:_deployment-upstream.tpl; do
  tar -tzf "${e%%:*}"-*.tgz | grep -q "/templates/${e#*:}\$" || echo "missing ${e}"; done)
```

- Dashboards in `helm-templates/qubership-istio/dashboards/` come from upstream `pilot-dashboard.gen.json` and `ztunnel-dashboard.gen.json` with three adaptations of ours. Before importing a new upstream version, read `agent-packages/istio-dashboard-adapter/.apm/skills/istio-dashboard-adapter/SKILL.md`. After the import, run `git diff helm-templates/qubership-istio/dashboards` and confirm the resource-limit overlays, the `cluster` variable and the removed `Injection` panel are still there.

## How to test

Run from the repository root. Tools as in CI: Helm `v4.3.0`, `yq` (mikefarah v4), `docker`, `kind`, `kubectl`.

| After you change | Run | Passes when |
|---|---|---|
| anything in `helm-templates/` or `tweak/` | assembly (previous section), then the template tests below | both commands exit 0 and the tweak check prints no `missing` line |
| anything in `helm-templates/` | `helm lint` on the assembled chart (below) | exit 0, ends with `0 chart(s) failed` |
| `Dockerfile` | `docker build -f Dockerfile -t qubership-istio-transfer:test .` after assembly | exit 0 |
| a `tests/` file | the changed test, as below | it prints `Tests passed: <name>` |

Template tests render the chart and need no cluster. Run them on the assembled, tweaked chart:

```bash
for t in platform-defaults istiod-labels-probe istiod-injector-webhook custom-registry agent-security-context openshift-no-nad node-liveness-probe; do
  bash tests/test-suite.sh ./helm-templates/qubership-istio "$t"
done
```

CI runs the same seven: the first six in one loop and `node-liveness-probe` as its own step, on the extracted chart. Each test passes when `test-suite.sh` exits 0 and prints `Tests passed: <name>`. The line `All tests passed` is printed after every call, even when the name matches no test folder, so do not rely on it.

Lint the assembled chart. `helm lint` does not download dependencies, so the tweaks stay in place:

```bash
helm lint helm-templates/qubership-istio
```

CI runs `ct lint --all --chart-dirs ./helm-templates-extracted/qubership-istio`, and that step is a false green. `--chart-dirs` must be the parent of the chart directories. Given the chart directory itself, `ct` looks one level down (`templates/`, `dashboards/`, `charts/*.tgz`), finds no `Chart.yaml`, prints `No chart changes detected.` and exits 0. Do not copy that call or count it as proof. By its documentation `ct lint` also runs `helm dependency build` unless `--skip-helm-dependencies` is set, which would download vanilla subcharts over the tweaked ones, so lint locally with `helm lint`.

Tests that need a cluster run on kind. The authoritative list is `.github/workflows/integration-test.yml`; the `functional` leg is:

```bash
kind create cluster --name istio-test --config tests/kind-ipv4.yaml --wait 120s
kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.5.1/standard-install.yaml
helm upgrade --install qubership-istio ./helm-templates/qubership-istio --namespace istio-system --create-namespace --timeout 3m --wait --force-conflicts --set MONITORING_ENABLED=false
for t in gateway gateway-cluster-filter num-trusted-proxies rollout istiod-rbac node-inotify cni-exclude-namespaces patch-pss; do
  bash tests/test-suite.sh ./helm-templates/qubership-istio "$t"
done
kind delete cluster --name istio-test
```

Keep that order: `cni-exclude-namespaces` and `patch-pss` change cluster state. The `ipv4-stack` leg (`gateway-ip-family` on `tests/kind-ipv4.yaml`) runs the same commands with that test in place of the loop list. The `ipv6-stack` and `dual-stack` (`istio-dual-stack`) legs, on `tests/kind-ipv6.yaml` and `tests/kind-dual-stack.yaml`, need IPv6 in the Docker daemon; CI checks them.

Adding things:

- **New test.** Create `tests/<name>/test.sh` and make it executable (`chmod +x`), because `tests/test-suite.sh` runs it directly. `git ls-files -s tests/<name>/test.sh` must show mode `100755`. Add `<name>` to the template-test loop or to a matrix leg in `integration-test.yml`; a test that is not listed there never runs in CI.
- **New tweak.** Create `tweak/<name>/apply.sh` taking the charts directory as `$1`, add `bash "${SCRIPT_DIR}/<name>/apply.sh" "${CHARTS_DIR}"` to `tweak/tweak.sh` before the repack step, and add its marker file to the tweak check. `tweak.sh` unpacks only `cni`, `istiod` and `ztunnel`; `base` stays packed, so no tweak can change it. Two kinds exist, and the order of the replacing ones matters:
  - Add a template (`custom-registry`, `gke-cni-bin-dir`, `openshift-trusted-ztunnel`, `cni-exclude-release-namespace`): `apply.sh` copies a file into `<chart>/templates/`. Helm renders in reverse lexical order, so the prefix places it around upstream `zzz_profile.yaml`: `zzzz_` renders before it, `zzx_` after it.
  - Replace an upstream template (`istiod-liveness-probe`, `istiod-service-labels`, `istiod-rbac`, `node-inotify`, `agent-security-context`, `node-liveness-probe`): `apply.sh` wraps the current file in a `define`, deletes the original and puts the replacement at the same path. If the original stays, the resource renders twice. The wrapper is named after the template, `_<template>-upstream.tpl` (`_service-upstream.tpl`, `_clusterrole-upstream.tpl`, `_deployment-upstream.tpl`, `_daemonset-upstream.tpl`), except `agent-security-context` (`_daemonset-unhardened.tpl`) and `node-liveness-probe` (`_daemonset-probe-upstream.tpl`).
  - Order. Tweaks that replace `daemonset.yaml` of `cni` and `ztunnel` (`node-inotify`, `agent-security-context`, `node-liveness-probe`) stack: each wraps the file the previous one left. `node-liveness-probe` exits 1 unless an earlier tweak already replaced that file, so a new tweak that replaces a DaemonSet template goes before `node-liveness-probe` in `tweak.sh`, not only before the repack step.
- **New or changed parameter.** Update the tables in `README.md` and `docs/public/installation.md` in the same commit.

## Definition of done

A change is ready when all of these hold:

1. The assembly, the tweak check, the seven template tests and `helm lint` from the previous section pass.
2. For a change that needs a cluster, the `functional` and `ipv4-stack` legs pass on kind. The `ipv6-stack` and `dual-stack` legs are checked in CI and must be green before the pull request leaves Draft.
3. `git status --porcelain` lists only files you meant to change, with no `charts/` or `effective-images.yaml`.
4. For a changed parameter, `README.md` and `docs/public/installation.md` are updated.
5. The commit message is one line in Conventional Commits form without a scope: `fix: summary`, `docs: summary`.
6. In the pull request, the `Build Artifacts` run (with the nested `Integration Test`) is green. The run exists only when the change touches a path outside `paths-ignore` of `docker-publish.yml` (`docs/**`, `README.md`, `CONTRIBUTING.md`, `LICENSE`, `SECURITY.md`, `CODE-OF-CONDUCT.md`); `AGENTS.md` is not ignored. A change only in ignored paths has no run, and this item does not apply.

## Links

- [README.md](README.md): components, quick start, key parameters.
- [docs/public/installation.md](docs/public/installation.md): prerequisites, full parameter reference, install and uninstall.
- [docs/public/troubleshooting.md](docs/public/troubleshooting.md): known failures after a wrong install or removal.
- [docs/internal/hardware-sizing-model.md](docs/internal/hardware-sizing-model.md): capacity formulas behind the resource presets.
- [agent-packages/istio-dashboard-adapter/README.md](agent-packages/istio-dashboard-adapter/README.md): dashboard adaptations.
- [CONTRIBUTING.md](CONTRIBUTING.md): contributor agreement and code of conduct.
