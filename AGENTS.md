# GOKZ.TOP plugin development

Read the parent workspace's `AGENTS.md` when present. Follow this repository's [installation and migration guide](README.md) and choose relevant [regression probes](tests/README.md). The sibling gokz-axekz repository has separate Git, sync and production permissions.

- For upgrade or packaging changes, check both a clean install and an upgrade from the previous layout. Verify that retired binaries are archived, active settings survive migration, credentials stay separate and a second start preserves the result.
- For queue or transport changes, test pending work across restart and retry. Check record and jump queues separately for loss and duplicate submissions. Distinguish an expected rejection of a test payload from a successful upload.
- For player-facing output, format text in the recipient's language even when displaying another player's stats. Check two viewers with different languages.
- Confirm the target instance, API environment and applicable occupancy checks before any authorized remote test. Follow each probe's isolation and cleanup instructions. Report local, staging and live evidence separately, including any checks still pending.
