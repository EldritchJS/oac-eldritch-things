# Scan results from every cluster in one place

MOC-issues [#775](https://github.com/CCI-MOC/MOC-issues/issues/775). Measured
2026-12-10. The first question is whether there is one view of every cluster's
results; the second is how long evidence is kept (AU-11).

## One view: ACS Compliance, which now holds results

Central on the hub (RHACS 5.0.0) has all three clusters registered. As of
2026-12-10 it has two scan configurations and 848 check results. On 2026-11-30
it had none, so the "mechanism exists, unexercised" position in the issue is out
of date. computate created the scan configurations (the second on 2026-12-10).

| Scan configuration | Profiles | Clusters | Schedule (UTC) | Results |
| --- | --- | --- | --- | --- |
| `acs-ocp4-cis` | `ocp4-cis` | compliant-dev-infra | Mondays 04:30 | 89: 65 pass, 3 fail, 21 manual |
| `ocp4-high` | `ocp4-high`, `ocp4-moderate` | compliant-dev-infra, compliant-dev-workload0, andalusia | Thursdays 14:30 | infra 253 (188 pass, 20 fail, 45 manual); workload0 253 (101 pass, 107 fail, 45 manual); andalusia 253 (103 pass, 105 fail, 45 manual) |

Read it in the console under Compliance, or through
`/v2/compliance/scan/configurations` and `/v2/compliance/scan/results`.

### What this view is not yet good for

- **It scans the stock profiles, not ours.** The failure counts on the two
  hosted clusters (107 and 105) are mostly rules our tailored profiles disable
  because the hosted control plane runs on the hub ([EXCEPTIONS.md](EXCEPTIONS.md)).
  The authoritative results are from the tailored profiles
  (`nist-ocp4-moderate` and `nist-ocp4-cis` on the hub, `hosted-ocp4-moderate`
  and `hosted-ocp4-cis` on workload0), which Central has discovered but no ACS
  scan configuration uses. The nightly Compliance Operator suites (`cis-baseline`,
  `nist-moderate`) do use them, and `verify.sh` T-03 compares those with
  `tests/baseline-fail-counts.txt`.
- **A profile must exist on every cluster in a scan configuration.** The
  tailored profiles differ between the hub and the hosted clusters, so they
  need one configuration each, not one shared.
- **andalusia has no tailored profile**, so it can only be scanned with stock ones.
- **Nothing is delivered.** There are no notifiers, and the one report
  configuration is a vulnerability report with no schedule. Scheduled delivery
  needs an agreed destination and recipient, which is a decision, not a setting.

## Evidence retention (AU-11): not defined, and shorter than it should be

| Where | What is kept | How long |
| --- | --- | --- |
| Compliance Operator raw results (ARF), `oac-default` setting used by the nightly suites | The last 10 runs per suite, 10Gi per suite on FlashBlade | About 10 days at the nightly schedule |
| Compliance Operator, other settings (`default`, `acs-ocp4-cis`, `ocp4-high`) | The last 3 runs, 1Gi | 3 runs: 3 days to 3 weeks depending on schedule |
| ACS compliance results | Replaced by each scan | No retention setting for compliance data was found in Central's private config (`/v1/config`). Images are kept 7 days, report history 7 days, and downloadable reports 7 days |

So no result older than about ten days can be produced as evidence today, and
nothing is archived off the cluster. AU-11 asks for a period that follows
policy, and we have not stated one.

## Decisions needed, and what each would take

1. **A retention period.** Decided 2026-12-10: 13 days. The operator already keeps the last 10 nightly runs on the cluster, so the archive in item 2 is what carries the longer period.
2. **An archive.** The simplest mechanism is a CronJob that copies each night's
   ARF and the ComplianceCheckResults to an S3 bucket on the FlashBlade, with
   that bucket included in the off-site copies already tracked in
   [#818](https://github.com/CCI-MOC/MOC-issues/issues/818) and
   [#782](https://github.com/CCI-MOC/MOC-issues/issues/782). Built:
   `charts/compliance-results-archive` (oac-apps #398, merged
   2026-12-10) copies the results to a bucket at 02:30 UTC and deletes
   what is older than 13 days; tested by hand on compliant-dev-infra. It
   deploys nothing until the chart is on the hub's component list
   (oac-apps #400, in review), and no scheduled run has been watched yet.
   It has no alert if the job fails.
3. **ACS scan configurations for the tailored profiles**, one per cluster type,
   so the one view shows the numbers we actually report. These are changes to
   Central's configuration, which is not in git, so they would be undone by a
   rebuild unless recorded (see the note on hand-set cluster state).
4. **A delivery destination**, if results are to leave the console on a schedule.

## Closing the issue

Criteria: "one view of every cluster's results; an evidence retention period".
The first is met for the stock profiles and met in substance for ours once item
3 is done. The second is open until items 1 and 2 are decided.
