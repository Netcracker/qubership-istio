---
name: doc-updater
description: Analyze code changes and update project documentation. Run this skill only when the user explicitly asks to update or sync documentation, mentions that docs are outdated, or uses a command like /doc-updater. Do NOT run automatically before commits.
---

# Documentation Updater

Keep project documentation in sync with code changes. This skill analyzes staged git changes, determines which documentation files need creating or updating, and applies the changes following established project conventions.

The reason this skill exists is simple: documentation drift is one of the biggest sources of confusion and wasted time in software projects. By catching doc updates at commit time, every behavior change ships with its documentation in the same commit.

**`AGENTS.md` is authoritative.** Read it first. Where this skill and `AGENTS.md` differ, `AGENTS.md` wins.

Documentation updates should be performed using `english-developer-style` skill. If the skill is not available locally, notify the user and recommend installing it.

---

## Workflow

1. **Discover** the project's doc structure
2. **Analyze** the staged diff and classify documentation impact
3. **Plan and confirm** (for major changes) or auto-apply (for small updates)
4. **Write** the documentation following existing conventions
5. **Verify** the result

---

## Step 1: Discover Project Structure

Read `AGENTS.md`, then `README.md`. The "Documentation" list in `README.md` is the index of the documentation, and `README.md` also describes the components.

Then run the following commands **in parallel** to get the current filesystem state (to catch any files that the "Documentation" list does not name):

```bash
# All doc files
find docs/ -type f -name '*.md' | sort

# Values of the umbrella chart, the primary source of new parameters
cat helm-templates/qubership-istio/values.yaml

# Chart templates and the patches of the upstream subcharts
ls helm-templates/qubership-istio/templates/ tweak/
```

Then **read the Table of Contents** of `docs/public/installation.md` and `docs/public/troubleshooting.md`. These tell you:

- Which section names to use when adding parameter rows or installation notes
- Which failures are already described

## Step 2: Analyze Changes

**Read `references/analysis-guide.md` now** — it contains the complete classification rules, file-pattern mapping table, and worked examples for this step. Apply those rules throughout Step 2.

First, determine the current branch:

```sh
git rev-parse --abbrev-ref HEAD
```

**If on a non-`main` branch**, gather two scopes of changes and union them:

1. **Branch scope** — all changes introduced by this branch since it diverged from `main`:
   ```sh
   git diff main...HEAD
   ```
2. **Staged scope** — changes staged for the current commit:
   ```sh
   git diff --cached
   ```

Use the union of both scopes for classification. This ensures the skill catches undocumented changes that were made earlier in the branch and not yet documented, not just the current staged diff. Also run `git status --short` to catch new untracked files that may be staged.

**If on `main`**, only analyze the staged scope:

```sh
git diff --cached
git status --short
```

If the diff exceeds ~500 lines, summarize by file group rather than line-by-line — focus on files matching the classification categories in `references/analysis-guide.md`.

Classify each changed file into documentation impact categories using the rules in `references/analysis-guide.md`.

### No Documentation Needed

After classifying all changed files, if none of them fall into a documentation-relevant category, **tell the user explicitly**: "I analyzed the diff — no documentation changes are required." Do not silently skip; the user should know you checked.

### Detecting Refactors

If the changes are purely internal — restructuring a template or a script without changing the rendered output, updating dependencies without config changes — mention to the user that you detected a refactor and confirm no documentation updates are needed. Don't silently skip; the user should know you checked.

### Change Categories

**Parameters** — A new or changed parameter in `helm-templates/qubership-istio/values.yaml`, its templates in `helm-templates/qubership-istio/templates/`, or a `tweak/<name>/` script.

- Action: update the "Key Configuration" table in `README.md` AND the tables in `docs/public/installation.md` in the same commit, as `AGENTS.md` requires
- In `docs/public/installation.md`, our own keys go to "General parameters". Subchart values and the upstream `global.*` values that this chart presets go to "What the distribution presets"
- Read `references/doc-conventions.md` for the exact table formats

**Monitoring** — Changes to the monitoring templates in `helm-templates/qubership-istio/templates/` or to the dashboards in `helm-templates/qubership-istio/dashboards/`.

- Action: update the "Monitoring" sections of `README.md` and `docs/public/installation.md`

**Installation and platforms** — Changes to prerequisites, install, upgrade, or uninstall steps, or to platform behavior.

- Action: update the matching section of `docs/public/installation.md`
- OpenShift Service Mesh goes to `docs/public/openshift-istio.md`

**Namespace enrollment** — Changes to how a namespace or a workload joins the mesh.

- Action: update `docs/public/namespace-enrollment.md`

**Resource presets** — Changed requests or limits, or changed sizing advice.

- Action: update the HWE section of `docs/public/installation.md` and `docs/internal/hardware-sizing-model.md`

**Troubleshooting** — New failure modes or changed recovery procedures.

- Action: update `docs/public/troubleshooting.md` and the scenario pages in `docs/public/troubleshooting-scenarios/`

**Build, test, and CI workflows** — Changes to how the chart or the image is built and tested, or to `.github/workflows/`.

- Action: update `AGENTS.md`

**New, moved, or deleted doc files** — A `.md` file under `docs/` is added, renamed, moved, or deleted.

- Action: update the "Documentation" list in `README.md`

**Removed or renamed parameters** — A documented parameter disappears or changes its name.

- Action: stop and ask a human before editing anything. `AGENTS.md` treats the documented parameters as a contract

### Handling Unknown Parameter Details

When you detect a new Helm parameter but can't determine its Type or Default from the code alone, ask the user for the missing information before adding the parameter row. Don't guess — incorrect parameter documentation is worse than no documentation.

## Step 3: Plan and Apply

Use a **hybrid approach** for confirmation:

- **Auto-apply** (no confirmation needed): adding 1–2 rows to an existing parameter table, fixing cross-references, updating ToC entries, minor wording adjustments to reflect changed defaults.
- **Confirm with the user** before: creating a new file, removing a section or parameter row, rewriting an existing section, making structural changes to existing docs, or adding 3 or more parameter rows at once.

For the confirmation case, present a concise plan:

- Which files will be **created** (with proposed filenames)
- Which files will be **updated** (with a summary of changes)
- Any cross-references to add

Wait for user approval before proceeding with those changes.

## Step 4: Write Documentation

Read `references/doc-conventions.md` before writing — it contains the exact table formats, templates, and style rules.

Key principles:

1. Invoke the `english-developer-style` skill before producing any prose.

2. **Match the existing style.** Always read the target file before editing. Preserve heading hierarchy, table column widths, link conventions, and note formatting.

3. **Update the Table of Contents** only in files that already have one, in the marker and bullet style of that file.

4. **Parameter tables**: see `references/doc-conventions.md` for the exact column spec and formatting rules. Do not guess the format from memory.

5. **New pages**: use the page templates defined in `references/doc-conventions.md` — do not invent structure from memory, as it is the single source of truth for templates and style.

6. **Links are relative to the file that holds them**, never with a leading slash. From a page in `docs/public/`: `[Installation](installation.md)`.

7. **Image references** are relative to the file that holds them too.

## Step 5: Verify

After applying changes:

- Read each modified file to confirm formatting is correct
- Check that parameter table column separators are consistent
- For each relative link added or changed, confirm that the target resolves from the directory of the file that holds the link: `test -f <directory of the file>/<target without the anchor>`
- Run `grep -rnE '\]\(/' README.md docs` and confirm that it prints nothing
- For a parameter change, confirm that both `README.md` and `docs/public/installation.md` are updated
- If any doc files were created, renamed, moved, or deleted, confirm that the "Documentation" list in `README.md` reflects the current structure
- Run `git diff -- README.md AGENTS.md docs/` to show the user what changed

---

## Reference Files

- `references/doc-conventions.md` — Templates, table formats, and style rules. Read this before writing any doc.
- `references/analysis-guide.md` — How to classify changed files and map them to documentation updates. Read this during Step 2.
