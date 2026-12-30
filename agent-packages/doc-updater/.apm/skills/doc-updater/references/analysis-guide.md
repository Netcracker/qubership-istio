# Change Analysis Guide

This reference describes how to systematically analyze staged git changes and map them to documentation updates.

## Table of Contents

- [Step 1: Gather the diff](#step-1-gather-the-diff)
- [Step 2: Classify changed files](#step-2-classify-changed-files)
- [Step 3: Extract documentation-relevant details](#step-3-extract-documentation-relevant-details)
- [Step 4: Map to doc files](#step-4-map-to-doc-files)
- [File pattern to documentation mapping](#file-pattern-to-documentation-mapping)
- [Examples](#examples)

---

## Step 1: Gather the Diff

First, determine the current branch:

```bash
git rev-parse --abbrev-ref HEAD
```

**If on a non-`main` branch**, gather two scopes and union them:

```bash
# Branch scope — all changes since this branch diverged from main
git diff main...HEAD

# Staged scope — changes staged for the current commit
git diff --cached
```

Use the union of both scopes for classification. This ensures the skill catches undocumented changes made earlier in the branch, not just the current staged diff.

**If on `main`**, only analyze the staged scope:

```bash
git diff --cached
```

Also check for new untracked files that may be staged:

```bash
git status --short
```

## Step 2: Classify Changed Files

Group each changed file into categories based on its path. `AGENTS.md` describes the repository structure.

- `helm-templates/qubership-istio/values.yaml` → Parameters
- `helm-templates/qubership-istio/templates/` → may introduce parameters or change behavior. The monitoring templates (`Dashboard.yaml`, `PodMonitor.yaml`, `ServiceMonitor.yaml`) → Monitoring
- `tweak/<name>/` → a patch of an upstream subchart. It may add a value or change behavior → Parameters
- `helm-templates/qubership-istio/dashboards/` → Monitoring
- `helm-templates/qubership-istio/Chart.yaml` → the Istio version. A new version may change prerequisites, upgrade steps, or defaults → Installation
- `.github/workflows/`, `Dockerfile`, `tests/` → Build, test, and CI workflows
- `docs/`, `README.md` → review for consistency with the code changes

**How to handle other files**: read the file and `AGENTS.md` to determine what it does, then use the mapping table below.

**If no changed files match any category**, tell the user explicitly: "I analyzed the diff — no documentation changes are required." Do not silently finish.

## Step 3: Extract Documentation-Relevant Details

For each category of changes, extract specific details:

### Parameter Changes

Look for:

- New keys added to `values.yaml`
- Changed default values
- Removed or renamed parameters
- Values that a template or a `tweak/<name>/apply.sh` script reads or adds

For **removed or renamed parameters**, stop and ask a human before editing. The parameters listed in the "Key Configuration" table of `README.md` and in the parameter tables of `docs/public/installation.md` are a contract, see `AGENTS.md`.

For each **new parameter**, determine:

- Full dot-notation path (e.g., `istiod.livenessProbe`)
- Type (`boolean`, `string`, `integer`, `object`)
- Whether it's mandatory
- Default value
- What it configures (read the comments in `values.yaml`, the template, and the header of the `apply.sh` script)

### Monitoring Changes

Look for:

- New, changed, or removed monitor resources and Grafana dashboards
- Changed scrape settings
- New requirements for the monitoring operators on the cluster

### Installation Changes

Look for:

- New prerequisites, supported versions, or permissions
- Changed install, upgrade, rollback, or uninstall steps
- Changed behavior on a platform, such as OpenShift or GKE

### Failure Modes

Look for:

- A new way for the installation or the mesh to fail
- A changed recovery procedure

## Step 4: Map to Doc Files

Based on classification, determine exactly which doc files to touch:

### Decision Tree

- Is there a new or changed parameter?
  - YES → Update the "Key Configuration" table in `README.md` AND the matching table in `docs/public/installation.md`, in the same commit
- Is a parameter removed or renamed?
  - YES → Stop and ask a human
- Are monitoring templates or dashboards changed?
  - YES → Update the "Monitoring" sections of `README.md` and `docs/public/installation.md`
- Are resource presets changed?
  - YES → Update the HWE section of `docs/public/installation.md` and `docs/internal/hardware-sizing-model.md`
- Are prerequisites, install, upgrade, uninstall, or platform behavior affected?
  - YES → Update the matching section of `docs/public/installation.md`; for OpenShift Service Mesh, `docs/public/openshift-istio.md`
- Is namespace enrollment affected?
  - YES → Update `docs/public/namespace-enrollment.md`
- Are failure modes or recovery procedures changed?
  - YES → Update `docs/public/troubleshooting.md` and `docs/public/troubleshooting-scenarios/`
- Are build, test, or CI workflows changed?
  - YES → Update `AGENTS.md`
- Is a doc file added, moved, or deleted?
  - YES → Update the "Documentation" list in `README.md`
- None of the above?
  - → Tell the user: "I analyzed the diff — no documentation changes are required."

## File Pattern to Documentation Mapping

Quick reference for common change type → doc mappings. Check the ToC of `docs/public/installation.md` for the exact section names.

| Changed file                                                              | Primary doc to update                                                     | Secondary docs                                  |
| ------------------------------------------------------------------------- | ------------------------------------------------------------------------- | ----------------------------------------------- |
| `helm-templates/qubership-istio/values.yaml`                              | `docs/public/installation.md` (parameter tables)                          | `README.md` (Key Configuration), same commit    |
| `tweak/<name>/`                                                           | `docs/public/installation.md` (What the distribution presets)             | `README.md` (Key Configuration), same commit    |
| `helm-templates/qubership-istio/templates/PatchPss.yaml`                  | `docs/public/installation.md` (Pod Security Admission)                    | `docs/public/troubleshooting.md`                |
| `Dashboard.yaml`, `PodMonitor.yaml`, `ServiceMonitor.yaml` in `templates/` | `README.md` (Monitoring)                                                 | `docs/public/installation.md` (Monitoring)      |
| `helm-templates/qubership-istio/dashboards/`                              | `README.md` (Monitoring)                                                  | `docs/public/installation.md` (Monitoring)      |
| `helm-templates/qubership-istio/templates/_platform.tpl`                  | `docs/public/installation.md` (OpenShift, GKE)                            |                                                 |
| `helm-templates/qubership-istio/Chart.yaml`                               | `docs/public/installation.md` (Prerequisites, Upgrade)                    |                                                 |
| `resources` in `values.yaml`                                              | `docs/public/installation.md` (HWE)                                       | `docs/internal/hardware-sizing-model.md`        |
| `.github/workflows/`, `Dockerfile`, `tests/`                              | `AGENTS.md`                                                               |                                                 |
| A doc file added, moved, or deleted under `docs/`                         | `README.md` (Documentation)                                               |                                                 |

## Examples

### Example 1: New Parameter Added to values.yaml

Diff adds `monitoring.scrapeInterval: 15s` to `helm-templates/qubership-istio/values.yaml`, and the monitor templates read it.

Actions:

1. Open `docs/public/installation.md` and add a row to the table under `## General parameters`:

   ```markdown
   | monitoring.scrapeInterval | string | no | `15s` | Prometheus scrape interval |
   ```

2. Add a row to the "Key Configuration" table in `README.md`:

   ```markdown
   | `monitoring.scrapeInterval` | `15s` | Prometheus scrape interval |
   ```

3. Commit both tables together with the chart change

### Example 2: New Tweak

Diff adds `tweak/istiod-liveness-probe/` and `istiod.livenessProbe` in `values.yaml`.

Actions:

1. Read the header comment of `tweak/istiod-liveness-probe/apply.sh` and the comment of the value in `values.yaml`
2. Add a row to the table under `### What the distribution presets` in `docs/public/installation.md`: the value, what it is set to, and the effect of changing it
3. Add the parameter to the "Key Configuration" table in `README.md`

### Example 3: Changed Grafana Dashboard

Diff removes a panel from `helm-templates/qubership-istio/dashboards/istio-control-plane-dashboard.json`.

Actions:

1. Read the "Monitoring" sections of `README.md` and `docs/public/installation.md`
2. Update them if they describe what changed. If they do not, tell the user that no documentation changes are required

### Example 4: Removed Parameter

Diff removes `ztunnel.livenessProbe` from `values.yaml`.

Actions:

1. Do not edit the tables
2. Tell the user that a documented parameter disappears, and ask how to proceed

### Example 5: Changed CI Workflow

Diff adds a leg to the `integration-test` job in `.github/workflows/integration-test.yml`.

Actions:

1. Update the "How to test" section of `AGENTS.md` if the way to reproduce a leg changes
