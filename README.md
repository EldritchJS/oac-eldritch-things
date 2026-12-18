# Compliance files, split between oac-infra and oac-apps

A throwaway layout to show how the compliance files could be divided between
two repos. `oac-infra/` and `oac-apps/` here stand for the root of each repo;
each gets a `compliance/` directory. Nothing in this branch is meant to merge.

The rule used: **`oac-infra` holds what is done once, or to bare metal.
`oac-apps` holds what applies to clusters and is repeated.**

| Where | Holds | Why there |
|---|---|---|
| `oac-infra/compliance/docs/` | the hub and cluster runbook, `BUILD.md`, the build checklist, the build-with-automation overview, build requirements, the runbook-automation audit, and all five `STEPS-*` lists | Every build procedure in one place. Building a hub or a cluster is mostly one-time work, including requests no tool makes (DNS, Keycloak, switch ports). |
| `oac-apps/compliance/docs/` | `EXCEPTIONS.md` and the readmes for the tests and VM checks | They describe what the charts leave out and how the checks work. |
| `oac-apps/compliance/` (`tests/`, `lib/`, `tools/`) | `verify.sh` with its accepted lists and baselines, `tls-probe.py` and `gpu-claims.py`, `aide-reinit.sh` | **The compliance-only files.** The scripts here are the ones that exist only to check or maintain a compliant cluster. |
| `oac-infra/scripts/` | `bmc-node.sh`, `retire-workers.sh`, `approve-node-csrs.sh` (and its test), `check-node-lists.py`, `hub-preflight.sh` | **Not compliance-specific.** They act on nodes, BMCs, node lists and a new hub's infrastructure, so any hub build can use them. `approve-node-csrs.sh` also serves compliance (NIST 800-171 3.5.1, 3.5.2), but works unchanged on any cluster. |
| `oac-apps/scripts/vms/`, `gpu/` | the VM boot, storage and migration tests, the GPU passthrough scripts and tests, and `gpu-switch-timing.sh` | **Not compliance-specific.** They test OpenShift Virtualization and GPU nodes. |

## Judgment calls

- **All procedures are in `oac-infra`**, including the hosted-cluster and
  compliance steps, so the runbook, checklist and step lists stay together and
  link to one another. `EXCEPTIONS.md` is in `oac-apps` because it describes
  what the charts leave out.
- **Links between the two halves** are plain text naming the other repo's path
  (for example `oac-apps/compliance/tests/verify.sh`), not links, since a link
  cannot cross repos.
- **The old etcd-backup and file-integrity manifests are dropped.** They were hand-applied before the `oac-apps` charts of the same names existed, and nothing deploys them.
- **`gpu-claims.py` stays in `compliance/lib/`** only because `verify.sh` T-17 calls it; the check is about GPU billing, not compliance.
- **`verify.sh` stays with `lib/` and its lists** so its defaults work. The
  `VERIFY_LIB_DIR` and `VERIFY_DATA_DIR` variables allow other layouts.
- **Narrative mentions of retired clusters and unstaged documents remain**
  in running text (`nist-dev-infra`, `OPERATIONS.md` and others).

Checks run in this layout: all links within each half resolve, `verify.sh -l`
lists 36 tests, and the CSR test passes.
