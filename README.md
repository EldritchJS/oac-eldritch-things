# Compliance files, split between oac-infra and oac-apps

A throwaway layout to show how the compliance files could be divided between
two repos. `oac-infra/` and `oac-apps/` here stand for the root of each repo;
each gets a `compliance/` directory. Nothing in this branch is meant to merge.

The rule used: **`oac-infra` holds what is done once, or to bare metal.
`oac-apps` holds what applies to clusters and is repeated.**

| Repo | `compliance/` holds | Why there |
|---|---|---|
| `oac-infra` | `docs/`: the hub and cluster runbook, `BUILD.md`, the build checklist, the build-with-automation overview, build requirements, the runbook-automation audit, and all five `STEPS-*` lists (hub build, hub worker, hub compliance, hosted cluster, VM-backed hosted cluster) | Every build procedure in one place. Building a hub or a cluster is mostly one-time work, including requests no tool makes (DNS, Keycloak, switch ports). |
| | `tools/`: `bmc-node.sh`, `approve-node-csrs.sh` (and its test), `retire-workers.sh`, `check-node-lists.py` | They act on nodes, BMCs and the node lists `oac-infra` already holds. |
| `oac-apps` | `docs/`: `EXCEPTIONS.md` and the readmes for the tests and VM checks | They describe what the charts leave out and how the checks work. |
| | `tools/aide-reinit.sh` | AIDE is an `oac-apps` compliance component. |
| | `tests/`, `lib/`, `manifests/`, `vms/` | `verify.sh` is run against every cluster, with its accepted lists and baselines. |

## Judgment calls

- **All procedures are in `oac-infra`**, including the hosted-cluster and
  compliance steps, so the runbook, checklist and step lists stay together and
  link to one another. `EXCEPTIONS.md` is in `oac-apps` because it describes
  what the charts leave out.
- **Links between the two halves** are plain text naming the other repo's path
  (for example `oac-apps/compliance/tests/verify.sh`), not links, since a link
  cannot cross repos.
- **`verify.sh` stays with `lib/` and its lists** so its defaults work. The
  `VERIFY_LIB_DIR` and `VERIFY_DATA_DIR` variables allow other layouts.
- **Narrative mentions of retired clusters and unstaged documents remain**
  in running text (`nist-dev-infra`, `OPERATIONS.md` and others).

Checks run in this layout: all links within each half resolve, `verify.sh -l`
lists 36 tests, and the CSR test passes.
