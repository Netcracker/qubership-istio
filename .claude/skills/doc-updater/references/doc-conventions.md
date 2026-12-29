# Documentation Conventions Reference

This reference describes the format conventions, templates, and style rules used in project documentation. Read this before creating or updating any doc file.

## Table of Contents

- [General style rules](#general-style-rules)
- [Table of Contents in documents](#table-of-contents-in-documents)
- [Parameter tables](#parameter-tables)
- [New page template](#new-page-template)
- [Troubleshooting documentation](#troubleshooting-documentation)
- [Cross-references and links](#cross-references-and-links)
- [Image references](#image-references)
- [installation.md structure](#installationmd-structure)

---

## General Style Rules

1. Headings use sentence case, as in `docs/public/installation.md` and `docs/public/troubleshooting.md`, not Title Case. Do not rename existing headings: links point to their anchors.
2. Use standard Markdown. No HTML unless required for complex tables. The ToC markers are HTML comments.
3. Use the heading levels of the file you edit.
4. Use fenced code blocks with language tags: ` ```yaml `, ` ```bash `, ` ```text `.
5. Notes use bold prefix: `**Note**: Your note text here.`
6. Parameter names in prose use backtick formatting: `global.nodeTuning.enabled`.
7. Keep line lengths reasonable — no hard wrap, but break at logical points.
8. Do not add trailing whitespace or extra blank lines at end of file.

## Table of Contents in Documents

Some pages start with a ToC between HTML comments. Update it when you add, rename, or remove a heading. Do not add a ToC to an existing page that has none.

The marker and bullet style differ between files, so keep the style of the file. `docs/public/installation.md` uses `-` bullets and a closing `<!-- /TOC -->`:

```markdown
<!-- TOC -->
- [Prerequisites](#prerequisites)
  - [Common](#common)
<!-- /TOC -->
```

`docs/public/troubleshooting.md` uses `*` bullets and the same marker twice:

```markdown
<!-- TOC -->
* [Deployment problems](#deployment-problems)
  * [Installation hangs on the pre-install hook](#installation-hangs-on-the-pre-install-hook)
<!-- TOC -->
```

Anchors are lowercase, spaces replaced with hyphens, special characters removed. A repeated heading gets a number, such as `#gateway-api-1`.

## Parameter Tables

There are three parameter tables. Each has its own columns.

### General parameters

`## General parameters` in `docs/public/installation.md` holds our own keys. It has five columns:

```markdown
| Parameter | Type | Mandatory | Default value | Description |
|-----------|------|-----------|---------------|-------------|
```

- **Parameter**: Full dot-notation path (e.g., `global.nodeTuning.enabled`)
- **Type**: One of `boolean`, `string`, `integer`, `object`
- **Mandatory**: `yes` or `no`
- **Default value**: The actual default, or `unset` if none
- **Description**: What the parameter does and what a user has to know before changing it

### What the distribution presets

`### What the distribution presets` in `docs/public/installation.md` holds the values of the upstream charts that this chart sets. It has three columns:

```markdown
| Value | Set to | Effect of changing it |
|-------|--------|-----------------------|
```

### Key Configuration in README.md

`## Key Configuration` in `README.md` has three columns:

```markdown
| Parameter | Default | Description |
|-----------|---------|-------------|
```

A new or changed parameter goes to `README.md` and to `docs/public/installation.md` in the same commit, see `AGENTS.md`.

## New Page Template

User documentation lives in `docs/public/`, documentation for maintainers in `docs/internal/`. Use a kebab-case filename, such as `namespace-enrollment.md`. Add the page to the "Documentation" list in `README.md`.

```markdown
# Page title

<!-- TOC -->
- [Overview](#overview)
- [Configuration](#configuration)
- [Limitations](#limitations)
<!-- /TOC -->

## Overview

What it does and when you need it.

## Configuration

How to enable and configure it, with real YAML from `values.yaml`.

## Limitations

Known limitations, caveats, or incompatibilities.
```

A short page needs no ToC. Keep the parameter rows in `installation.md` and link to them from the page.

## Troubleshooting Documentation

`docs/public/troubleshooting.md` groups problems under `# Deployment problems` and `# Common problems`. Each problem is a `##` section that describes:

1. The symptom, with the event or log line in a ` ```text ` block
2. The cause
3. The solution, starting with "As a solution", with the commands

A problem that needs a longer procedure also gets a scenario page in `docs/public/troubleshooting-scenarios/`, such as `cni_plugin_left_on_node.md`:

```markdown
# Problem title

## How it happens

## Logging

## Troubleshooting procedure

## Prevention
```

Link the scenario from its section in `troubleshooting.md`.

## Cross-References and Links

Internal links are relative to the file that holds them. Never start a link with a slash.

From a page in `docs/public/`:

```markdown
[Installation](installation.md)
[Sizing](../internal/hardware-sizing-model.md)
[Quick Start](../../README.md#quick-start)
```

From `README.md`:

```markdown
[Installation Notes](docs/public/installation.md)
```

From a page in `docs/public/troubleshooting-scenarios/`:

```markdown
[Uninstall](../installation.md#uninstall)
```

For external links, use full URLs:

```markdown
[Istio Ambient Mesh](https://istio.io/latest/docs/ambient/)
```

## Image References

The documentation has no images yet. Reference a new image relative to the file that holds the reference, never with a leading slash: `![Alt text](<folder>/<name>.png)`.

## installation.md Structure

**Always read the actual file's ToC first.** The top-level sections are:

1. **ToC**
2. **Prerequisites** — common notes, Kubernetes, OpenShift, GKE, RBAC, monitoring
3. **Best practices and recommendations** — HWE resource presets
4. **Parameters** — "General parameters" and "Istio parameters" with "What the distribution presets"
5. **Installation** — how to install and the post-deployment check
6. **Upgrade**
7. **Rollback**
8. **Uninstall**
9. **See also**

Add rows to the existing tables. Create a new section only when no existing one fits.
