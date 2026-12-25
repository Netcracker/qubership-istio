# doc-updater

An APM package with one skill: it reads the changes on the current branch and updates the pages under `docs/` that they
affect. For example, a new parameter in `values.yaml` gets a row in the parameter table of
`docs/public/installation.md`.

## Install

The root `apm.yml` lists this package, so `apm install` deploys it together with the other skills. Do not edit the
deployed copies in `.agents/skills/` and `.claude/skills/`: change the files in this folder and run `apm install`.

## Usage

Ask the agent to update the documentation, or invoke the `doc-updater` skill by name. It does not run on its own.

The skill writes in the style of the `english-developer-style` skill, which the root `apm.yml` installs as well.

## Origin

The skill text is a copy of `.agents/skills/doc-updater` from
[pgskipper-operator](https://github.com/Netcracker/pgskipper-operator). One thing differs: the style skill is called by
its current name, `english-developer-style`. Renovate does not update a local package, so bring in later changes by hand.
