# Tweaks

A tweak changes the behaviour of an upstream subchart without forking it. `tweak.sh` runs after `helm dependency build`: it unpacks `cni`, `istiod` and `ztunnel` from `helm-templates/qubership-istio/charts/`, runs every `<name>/apply.sh` listed in it, and packs the subcharts back into the same `*.tgz` files. `base` stays packed, so a tweak cannot change it.

Because the tweaks live inside the packed subcharts, running `helm dependency build` or `helm dependency update` after `tweak.sh` downloads vanilla subcharts and erases all of them. To start again, remove `charts/` and assemble from the first command.

## Two kinds of tweak

**Add a template.** `apply.sh` copies a file from the tweak folder into `<chart>/templates/`.

| Tweak | Chart | File |
|---|---|---|
| `custom-registry` | `cni`, `istiod`, `ztunnel` | `zzzz_tweak.yaml` |
| `openshift-trusted-ztunnel` | `istiod` | `zzzz_openshift_trusted_ztunnel.yaml` |
| `gke-cni-bin-dir` | `cni` | `zzx_gke_cni_bin_dir.yaml` |
| `cni-exclude-release-namespace` | `cni` | `zzx_cni_exclude_release_namespace.yaml` |

**Replace an upstream template.** `apply.sh` wraps the upstream file in a `define`, deletes the original and puts the replacement at the same path. If the original stays, the resource renders twice.

| Tweak | Chart | Wrapper of the upstream file |
|---|---|---|
| `istiod-rbac` | `istiod` | `_clusterrole-upstream.tpl` |
| `istiod-service-labels` | `istiod` | `_service-upstream.tpl` |
| `istiod-liveness-probe` | `istiod` | `_deployment-upstream.tpl` |
| `node-inotify` | `cni`, `ztunnel` | `_daemonset-upstream.tpl` |
| `agent-security-context` | `cni`, `ztunnel` | `_daemonset-unhardened.tpl` |
| `node-liveness-probe` | `cni`, `ztunnel` | `_daemonset-probe-upstream.tpl` |

## Why the prefixes `zzzz_` and `zzx_`

Helm renders the files of a chart in reverse lexical order. Upstream has `zzz_profile.yaml`, so a file named `zzzz_*` renders before it and a file named `zzx_*` renders after it. Pick the prefix that puts the new file on the right side of the template it depends on.

## Order of the DaemonSet tweaks

`node-inotify`, `agent-security-context` and `node-liveness-probe` all replace `daemonset.yaml` of `cni` and `ztunnel`. They stack: each wraps the file the previous one left, so their order in `tweak.sh` is fixed. `node-liveness-probe` exits 1 unless an earlier tweak already replaced that file. A new tweak that replaces a DaemonSet template goes before `node-liveness-probe` in `tweak.sh`.

## Add or change a tweak

1. Create `tweak/<name>/apply.sh`. It takes the charts directory as `$1`; copy the closest existing tweak of the same kind.
2. Register it in `tweak/tweak.sh` with `bash "${SCRIPT_DIR}/<name>/apply.sh" "${CHARTS_DIR}"`, after the unpack step and before the repack step.
3. Add a test in `tests/<name>/test.sh` and list it in `.github/workflows/integration-test.yml`. Existing examples: `tests/istiod-rbac`, `tests/node-inotify`, `tests/agent-security-context`, `tests/node-liveness-probe` and `tests/istiod-labels-probe` render or install the chart and check what the tweak changes.
4. Assemble from scratch (`helm dependency build helm-templates/qubership-istio`, then `bash tweak/tweak.sh`) and run the test. It must print `Tests passed: <name>`.
5. Check the file landed: `tar -tzf helm-templates/qubership-istio/charts/<chart>-*.tgz | grep <file>`. Do not use `zzzz_tweak.yaml` for this: it proves only `custom-registry`.
