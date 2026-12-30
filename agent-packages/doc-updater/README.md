# doc-updater

An APM package with one skill: it reads the changes on the current branch and updates the pages under `docs/` that they
affect. For example, a new parameter in `values.yaml` gets a row in the parameter table of
`docs/public/installation.md`.

## Install

The root `apm.yml` lists this package, so `apm install` deploys it together with the other skills. Do not edit the
deployed copies in `.agents/skills/` and `.claude/skills/`.

To change the skill, run `apm install`, edit the files in this folder, run `apm install` again, and commit the result.
The first run matters on a fresh clone: without it, the second one fails with "no trustworthy local deployment
baseline".

## Usage

Ask the agent to update the documentation, or invoke the `doc-updater` skill by name. It does not run on its own.

The skill writes in the style of the `english-developer-style` skill, which the root `apm.yml` installs as well.

## Origin

The skill text started as a copy of `.agents/skills/doc-updater` from
[pgskipper-operator](https://github.com/Netcracker/pgskipper-operator) and is adapted to this repository: its paths,
parameter tables, link style, and the precedence of `AGENTS.md`. Renovate does not update a local package, so bring in
later changes by hand and keep the adaptation.
