# Compliance files, split between oac-infra and oac-apps

A throwaway layout to show how the compliance files could be divided between
two repos. `oac-infra/` and `oac-apps/` here stand for the root of each repo;
each gets a `compliance/` directory. Nothing in this branch is meant to merge.

The rule used: **`oac-infra` holds what is done once, or to bare metal.
`oac-apps` holds what applies to clusters and is repeated.**

| Repo | `compliance/` holds | Why there |
|---|---|---|
| `oac-infra` | `docs/`: the hub and cluster runbook, `BUILD.md`, the build checklist, the build-with-automation overview, build requirements, the runbook-automation audit, hub build steps, hub worker steps | Building a hub, and adding a worker to one, happens once per hub and touches hardware, boot media and switches. |
| | `tools/`: `bmc-node.sh`, `approve-node-csrs.sh` (and its test), `retire-workers.sh`, `check-node-lists.py` | They act on nodes, BMCs and the node lists `oac-infra` already holds. |
| `oac-apps` | `docs/`: hosted-cluster steps, VM-backed hosted-cluster steps, hub compliance steps, `EXCEPTIONS.md`, and the readmes for the tests and VM checks | Making a cluster compliant, and keeping it so, is repeated for every cluster. |
| | `tools/aide-reinit.sh` | AIDE is an `oac-apps` compliance component. |
| | `tests/`, `lib/`, `manifests/`, `vms/` | `verify.sh` is run against every cluster, with its accepted lists and baselines. |

## Judgment calls

- **The runbook and build documents are in `oac-infra`** because most of their
  steps are the one-time hub build, but they also cover hosted clusters and
  compliance, which are `oac-apps` topics. `EXCEPTIONS.md` is in `oac-apps`
  because it describes what the charts leave out.
- **Links between the two halves** are plain text naming the other repo's path
  (for example `oac-apps/compliance/tests/verify.sh`), not links, since a link
  cannot cross repos.
- **`verify.sh` stays with `lib/` and its lists** so its defaults work. The
  `VERIFY_LIB_DIR` and `VERIFY_DATA_DIR` variables allow other layouts.
- **Narrative mentions of retired clusters and unstaged documents remain**
  in running text (`nist-dev-infra`, `OPERATIONS.md` and others).

Checks run in this layout: all links within each half resolve, `verify.sh -l`
lists 36 tests, and the CSR test passes.
