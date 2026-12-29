# AGENTS.md

Guidance for AI coding agents in `qubership-istio`: an umbrella Helm chart for Istio Ambient Mesh (`base`, `cni`, `istiod`, `ztunnel`) and a `FROM scratch` transfer image that carries the assembled chart. Nothing is compiled: the work is Helm templates, shell patch scripts and tests. Architecture and parameters: [README.md](README.md).

## Quick reference

Run from the repository root. Tools as in CI: Helm 4 at the version pinned in `.github/workflows/integration-test.yml`; `yq` (mikefarah v4) and `docker` from the `ubuntu-latest` runner; `kind` and `kubectl` as `helm/kind-action` installs them.

| Task | Command | Passes when |
|---|---|---|
| Assemble | `helm dependency build helm-templates/qubership-istio` then `bash tweak/tweak.sh` | both exit 0; this order only; needs network access to `blob.istio.io`, where the subcharts are downloaded from |
| Clean | `rm -rf helm-templates/qubership-istio/charts helm-templates/qubership-istio/Chart.lock helm-templates/qubership-istio/effective-images.yaml .tmp` | `git status --porcelain` lists no build output |
| Template test | `bash tests/test-suite.sh ./helm-templates/qubership-istio <name>` | prints `Tests passed: <name>` |
| Lint | `helm lint helm-templates/qubership-istio` | exit 0, ends with `0 chart(s) failed` |
| Transfer image | `docker build -f Dockerfile -t qubership-istio-transfer:test .` | exit 0; run it after assembly |
| Cluster tests | a leg of the `integration-test` job, see "How to test" | each test prints `Tests passed: <name>` |

## Repository structure

- `helm-templates/qubership-istio/`: the umbrella chart. `charts/` is not committed: `helm dependency build` downloads the four upstream subcharts there.
- `tweak/`: `tweak.sh` and one `<name>/apply.sh` per patch of the downloaded `cni`, `istiod` and `ztunnel` subcharts. `base` stays packed. See "Changing upstream behaviour".
- `tests/<name>/test.sh`, run by `tests/test-suite.sh`; `tests/kind-*.yaml` are the kind cluster configs.
- `effective-images.yaml` is written by CI (`docker-publish.yml`), never by hand.
- `.github/workflows/`: `docker-publish.yml` (build), `integration-test.yml` (lint and tests), `docker-release.yaml` (release).
- `apm.yml` declares the agent skills used in this repository. `apm install` writes `apm.lock.yaml` and the deployed files in `.agents/`, `.claude/`, `.cursor/` and `.github/instructions/`.

## Backward compatibility

These contracts must not break. If a change would break one, stop and ask a human before editing.

- **Helm values.** Do not rename or remove a parameter listed in `README.md` (Key Configuration) or `docs/public/installation.md` (parameter tables). A new parameter needs a default under which `helm template` output stays the same.
- **Values structure.** Upstream `global.*` stays under `global`. Subchart values go under `base.*`, `cni.*`, `istiod.*`, `ztunnel.*`. Our own keys sit at the top level, such as `MONITORING_ENABLED`. Add no prefix in this `values.yaml`; only a parent chart prefixes keys with `qubership-istio.` (see `README.md`).
- **CRDs.** They come from the upstream `base` subchart. Do not add, copy or edit CRDs here.
- **Namespace.** CI installs and tests only `istio-system`, one release per cluster. New code must work in the namespace the chart is deployed to: use `.Release.Namespace` for objects of the release, `.Values.global.istioNamespace` where istiod is addressed, and `${ISTIO_NAMESPACE}` in tests. Never hardcode `istio-system`.
- **Dependency versions.** Change all four `dependencies[].version` in `Chart.yaml` together: CI reads `dependencies[0].version` for the image tag, and renovate groups the four.
- **Image tag format.** `<istio version>-<qubership-istio version or branch>`, composed by `docker-publish.yml`. Another repository consumes it, so do not change the format.

## Prohibited actions

Never:

- Edit unpacked upstream subcharts or files inside `charts/*.tgz`. They are rebuilt on every assembly; a change to upstream behaviour goes through `tweak/`.
- Run `helm dependency build` or `helm dependency update` after `tweak/tweak.sh`: they download vanilla subcharts again and erase every tweak.
- Commit `helm-templates/qubership-istio/charts/`, `Chart.lock`, `effective-images.yaml`, `.tmp/` or a `Chart.yaml` whose `version` the Stamp step rewrote. `helm dependency build` writes `Chart.lock` next to `charts/`, and this repository does not track it. `.gitignore` covers only `.tmp/`.
- Remove or fill the empty `define "custom.docker.registry"` and `define "custom.kubectl.registry"` in `templates/_tweak.tpl`. They are intentional stubs: the parent chart fills them.
- Hardcode `istio-system` in templates, tweaks or tests.
- Change the pinned commit SHAs in `uses:` lines of workflows. Renovate updates them.
- Push to `main` or start `docker-release.yaml`. A human does both.
- Edit `apm.lock.yaml` or the files deployed by `apm install` by hand. To change them, run `apm install`, edit `apm.yml` or the source package, run `apm install` again, and commit the result.
- Put ticket keys or links to internal systems into code, docs, commits or PR text. This repository is public.

## Generated and build outputs

Apart from the skills deployed by `apm install`, nothing is generated by a tool you run once. The two assembly commands from the quick reference write the only build output:

- `helm dependency build helm-templates/qubership-istio` writes `charts/*.tgz`.
- `bash tweak/tweak.sh` unpacks `cni`, `istiod` and `ztunnel`, patches them and packs them back into the same `*.tgz`.
- In CI, the Stamp step of `docker-publish.yml` runs between them: it rewrites `version` in `Chart.yaml` and writes `effective-images.yaml` from the untweaked charts.
- To start from scratch, run the "Clean" command from the quick reference, then assemble again.
- Dashboards in `helm-templates/qubership-istio/dashboards/` are upstream dashboards with adaptations of ours. Before importing a new upstream version, read `agent-packages/istio-dashboard-adapter/.apm/skills/istio-dashboard-adapter/SKILL.md`. After the import, run `git diff helm-templates/qubership-istio/dashboards` and confirm that every adaptation the skill lists is still there.

## Changing upstream behaviour

A tweak is `tweak/<name>/apply.sh`, run by `tweak/tweak.sh` between its unpack and repack steps. `base` stays packed, so no tweak can change it. There are two kinds:

- **Add a template** named `zzzz_*` or `zzx_*`. Helm renders in reverse lexical order, so `zzzz_` renders before upstream `zzz_profile.yaml` and `zzx_` after it. Pick the prefix that puts the file on the right side of the template it depends on.
- **Replace an upstream template.** Wrap the upstream file in a `define`, delete the original and put the replacement at the same path. If the original stays, the resource renders twice.

Tweaks that replace the same template wrap each other in the order of `tweak.sh`, so a new one goes before any tweak that expects an earlier replacement. To write one, copy the closest existing tweak of the same kind and read the header comment of its `apply.sh`: it says what the script does and why its prefix or place in `tweak.sh` is what it is.

Then register it in `tweak/tweak.sh` as `bash "${SCRIPT_DIR}/<name>/apply.sh" "${CHARTS_DIR}"`, after the unpack step and before the repack step, and add a test (see "How to test"). To check that the file landed, run `tar -tzf helm-templates/qubership-istio/charts/<chart>-*.tgz | grep <file>`: it prints the path of the new or replaced template.

## How to test

Template tests render the chart and need no cluster. Run them on the assembled, tweaked chart, with the command from the quick reference. The names are in the template-test steps of the `build-and-lint` job in `.github/workflows/integration-test.yml`: the step "Run template tests" and the one after it. Run every name found there.

A test passes when `test-suite.sh` exits 0 and prints `Tests passed: <name>`. The line `All tests passed` is printed after every call, even when the name matches no test folder, so do not rely on it.

Lint with `helm lint`, which downloads nothing and leaves the tweaks in place. CI also runs `ct lint --all --chart-dirs ./helm-templates-extracted/qubership-istio`, but it lints nothing: the path is the chart directory itself, while `--chart-dirs` expects its parent, so `ct` finds no `Chart.yaml` one level down and exits 0. Do not copy that call or count it as proof.

Tests that need a cluster run on kind, one leg of the `integration-test` job at a time. To reproduce a leg, take from `.github/workflows/integration-test.yml`, in order:

1. The leg's `kind_config` file: `kind create cluster --name istio-test --config <kind_config> --wait 120s`.
2. The steps "Install Gateway API CRDs" and "Helm install qubership-istio". Install `./helm-templates/qubership-istio` instead of the extracted chart.
3. The leg's `tests:` list, each name through the quick-reference test command, in the listed order: tests that change cluster state come last.
4. `kind delete cluster --name istio-test`.

The `ipv6-stack` and `dual-stack` legs need IPv6 in the Docker daemon, so CI checks them.

- **New test.** Create `tests/<name>/test.sh` and make it executable, because `test-suite.sh` runs it directly: `git ls-files -s tests/<name>/test.sh` must show `100755`. Add `<name>` to a template-test step or to the `tests:` of a matrix leg in `integration-test.yml`; a test that is not listed there never runs in CI.
- **New or changed parameter.** Update the tables in `README.md` and `docs/public/installation.md` in the same commit.

## Definition of done

A change is ready when all of these hold:

1. The commands of the matching quick-reference rows pass: assemble, the template tests, `helm lint`, and `docker build` after a `Dockerfile` change.
2. For a change that needs a cluster, the tests of every `integration-test` leg pass: the IPv4 legs on kind, and the IPv6 and dual-stack legs in CI before the pull request leaves Draft.
3. `git status --porcelain` lists only files you meant to change, with no `charts/`, `Chart.lock` or `effective-images.yaml`.
4. For a changed parameter, `README.md` and `docs/public/installation.md` are updated.
5. In the pull request, the `Tests-Result` check is green. It passes only when the chart build, the integration tests and the image build all succeed, and it runs on every pull request to `main`, including one that changes only documentation.
6. The commit message is one line in Conventional Commits form without a scope: `fix: summary`, `docs: summary`.

## Links

- [README.md](README.md): components, quick start, key parameters.
- [docs/public/installation.md](docs/public/installation.md): prerequisites, full parameter reference, install and uninstall.
- [docs/public/troubleshooting.md](docs/public/troubleshooting.md): known failures after a wrong install or removal.
- [docs/internal/hardware-sizing-model.md](docs/internal/hardware-sizing-model.md): capacity formulas behind the resource presets.
- [agent-packages/istio-dashboard-adapter/README.md](agent-packages/istio-dashboard-adapter/README.md): dashboard adaptations; read before importing upstream dashboards.
- [CONTRIBUTING.md](CONTRIBUTING.md): contributor agreement and code of conduct.
