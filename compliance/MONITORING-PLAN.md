# Detection and alerting on the compliant clusters: what fires, what does not, what to build

Written 2026-12-16 from the live clusters. The question is whether we have a
way of detecting a problem and firing an alert for it. Who reads the alert,
and when, is a separate question and is not covered here. Facts below were
read from compliant-dev-infra (the hub), compliant-dev-workload0 and
andalusia on that date; "not checked" means what it says.

## 0. Decision that shapes this plan (2026-12-16)

Hubs and other self-managed clusters follow the KB 7144361 procedure to retire
the initial admin credential. Hosted clusters (HyperShift) are a documented
exception: their shared admin kubeconfig cannot be revoked (MOC-issues #945).
So for hosted clusters detection is the compensating control, not an extra:
`HostedClusterSecretsRead` and the break-glass rules (section 3) are what makes
the exception defensible, and T-37 / H-10 are what keep those rules from
silently not loading. Section 4 item 4 (hosted API audit) matters more for the
same reason. Once KB 7144361 is applied to a hub, `system:admin` reads on it
should be rare, so an alert on them stays correct.

## 1. How an alert leaves a cluster

| Path | Evaluated by | Delivered by | Works today |
|---|---|---|---|
| A | The platform Prometheus (rules in `openshift-*` namespaces that it monitors, and ACM's) | MCO sends to the hub's ACM observability Alertmanager over mTLS; its route sends `critical`, `warning` and `info` to a configured receiver (5 minute first wait, one day repeat) and the Watchdog heartbeat to another | Yes |
| B | The Loki ruler (`AlertingRule`, `audit` and `infrastructure` tenants) | The hub's `alertmanager-main`: `source = loki` goes to a configured receiver. Its `Default` and `Critical` receivers have no destination | Yes |
| C | Thanos Ruler, for rules in user namespaces (including `cert-manager`, `etcd-backup`, `clusters-*`) and the harness's `UatTestFailed` | Nothing: the target is reset by Argo and never set for the Thanos Ruler (MOC-issues #860, oac-apps #355) | **No, until #355 or an equivalent merges** |

Path C is the finding. On the hub, these rule groups are loaded by the Thanos
Ruler and so do not arrive: `CertManagerCertificateNotReady` and
`...ExpiringSoon`, `EtcdBackupStale`, and per hosted cluster `AuditLogError`,
the OVN alerts and the subnet allocation alerts. The ones on path A are ACM
Search, ACM observability, `NonCompliant`, `NodeHasIntegrityFailure`,
`ArgoCDSyncAlert`, the 22 logging alerts and the 6 LVMS storage alerts.
`EtcdBackupJobFailed` is on path B.

We do not rely on #355. New detection goes on path A or B. Anything on path C
is written down as pending, not counted as working.

## 2. What detects what

`verify.sh` (T-xx) and the harness (T-xx on a spoke, H-xx on the hub) read
state when they run. "Alert" means a rule evaluates continuously on path A
or B.

| Condition | Alert (A/B) | Scheduled harness | Only `verify.sh` |
|---|---|---|---|
| Compliance scans regress (T-03) | `NonCompliant`, coarse: fires for any finding | T-03 | baseline comparison |
| File integrity (T-16) | `NodeHasIntegrityFailure` | T-16 | |
| Audit forwarding broken (T-22) | the 22 logging alerts | T-22 | |
| Loki audit rule did not load | | H-10 (branch, not run) | T-37 |
| etcd backups (T-14) | `EtcdBackupJobFailed` (B); `EtcdBackupStale` is path C | T-14, H-04 | |
| Certificates expiring | path C only | | |
| Argo CD apps out of sync | `ArgoCDSyncAlert` | | |
| Hosted API server audit path (H-02), NodePools (H-06) | | H-02, H-06 | T-29 |
| FIPS mode, FIPS images and processes (T-01, T-18, T-31 to T-33) | | T-01, T-18; T-31 to T-33 in harness PR #31 | |
| Registry allowlist, SCC exceptions (T-10, T-11) | | T-10, T-11 | |
| NFS over TLS, effective TLS, disks and Tang (T-13, T-15, T-19) | | T-13, T-15, T-19 | |
| GPU claims, modality, unrequested GPUs (T-06, T-07, T-17, T-30) | | T-06, T-07, T-17 | T-30 |
| Default-deny NetworkPolicies (T-25) | | | T-25 |
| Alerts have a destination, scrapes and rules work (T-26 to T-28) | | | T-26, T-27, T-28 |
| SecuredCluster or Central tainted or writable by editors (T-34, T-35) | | PR #33 | T-34, T-35 |
| Node default route and storage bridge (T-36) | | PR #36 | T-36 |
| **Reads of the hosted clusters' admin kubeconfig and signing keys** | **new, path B** (#947) | | |
| **Break-glass certificates requested or revoked** | **new, path B** (#947) | | |

The harness runs on a schedule only on compliant-dev-workload0 (a
`uat-scheduled` Deployment). The hub and andalusia have none. Its results
become an alert through `UatTestFailed`, a user-workload rule, so they are on
path C as well.

## 3. What this change adds

- `charts/audit-logging` (oac-apps, branch `audit-secret-read-alerts`): three
  Loki rules on the audit tenant, for every hub with `logAlerts` on.
  `HostedClusterSecretsRead` fires on a get, list or watch of secrets in
  `clusters` and `clusters-<name>` by anyone outside the readers measured on
  the hub (kubelets, each control plane's service accounts, the HyperShift and
  ACM addon agents, external-secrets, prometheus-operator, the openshift-apiserver,
  the garbage collector). `system:admin` is not allowed on purpose: it is a
  person with the shared hub kubeconfig. `BreakGlassCertificateRequested` and
  `BreakGlassCertificatesRevoked` fire on the CSR and the revocation request.
  The rules pass Loki's admission webhook (server dry run) and, replayed over the
  measured readers, flag only `system:admin`. Not yet fired for real.
- `verify.sh` T-37: every Loki alert is in the ruler's rules ConfigMap, and the
  four named above exist. It fails on the hub until the oac-apps change is
  deployed, which is correct: the detection is not there yet.

## 4. What is still missing, in order

1. **Deploy the rules, then prove them.** (Proved by hand on
   compliant-dev-infra 2026-12-16, then removed; see item 4. Redo after the
   PRs deploy.) Read `system-admin-signer` as a
   named user and issue and revoke a break-glass certificate on andalusia;
   each should appear as a firing alert in `alertmanager-main`. That is the
   proof: that we can generate the alert. Where alerts then go is the
   Alertmanager route, which others own and can change; the rules only set
   labels (`source: loki`, `severity`, `cluster`) for a route to match. Until
   one has been seen firing, the rules are written, not working.
2. **A scheduled harness run on the hub.** The batch and cluster file exist
   (`tests/batches/scheduled-compliance-hub.yml`, `clusters/uat-admin-hub.yml`)
   and `setup/schedule.sh -a` starts it. It needs the hub's `uat-admin`
   namespaces, and the hub has a `uat-admin-runner` namespace but no
   Deployment. The harness is not in Argo, so a hand-started scheduler is lost
   on a reconcile; decide whether Ahmed's setup scripts or a chart own it.
3. **A way for harness failures to alert without path C.** Options, none
   built: a Loki-style rule cannot read Pushgateway metrics; a PrometheusRule
   the platform Prometheus loads needs a namespace it monitors; or `verify.sh`
   output posted by the scheduled run. This is the main design question.
4. **The hosted API servers' own audit.** Written, not deployed (oac-apps
   branch `hosted-api-admin-alert`, a per-cluster AlertingRule in
   `clusters-<name>` on the application tenant, which such a rule may read;
   the server accepts it). The hosted API audit is in Loki: andalusia
   produces about 150,000 lines an hour. Its components make about a million
   `system:admin` requests a day, all from the hub's pod network or loopback,
   so the rule keys on the source address, not the name or user agent:
   `system:admin` or a break-glass user from outside that network
   (`HostedClusterAdminFromOutside`), and a break-glass user from anywhere
   (`HostedClusterBreakGlassUsed`). Over 24 hours of real logs on two
   clusters it flagged only human use. Tried by hand on compliant-dev-infra
   (2026-12-16) and then removed: the ruler reads only the logging namespace
   unless the LokiStack's `rules.namespaceSelector` lists more, so the rule
   was accepted but not rendered, and T-37 failed on it; with the selector
   set (chart value `logAlerts.ruleNamespaces`) it rendered. Reading
   `system-admin-signer`, issuing and using a break-glass certificate, and
   revoking it each appeared as an active alert in `alertmanager-main`
   within about two minutes (`HostedClusterSecretsRead`,
   `BreakGlassCertificateRequested`, `HostedClusterBreakGlassUsed`,
   `HostedClusterAdminFromOutside`, `BreakGlassCertificatesRevoked`). It
   needs a hosted cluster's namespace to exist, so it lives in the
   `hosted-cluster` chart, on for compliant-dev-infra and se-prod-hub (the
   latter measured, not tried). Each new hosted cluster's namespace must be
   added to `ruleNamespaces`.
5. **Move the path C rules.** Certificate expiry and etcd backup staleness are
   the two that matter. They need #355, or a platform-evaluated copy.
6. **Parity.** The harness is behind `verify.sh` on T-25 to T-30 and T-34 to
   T-36; each fix lands in both. T-37 is H-10 on harness branch
   `loki-alert-rules` (compiles; not yet run on a hub).

## 4a. Design: a scheduled `verify.sh` run that alerts without path C

Not built. The harness is on hold until we can open PRs there, the hub has no
scheduled checks, and its failures cannot alert today (path C; the harness's
Pushgateway also cannot pull its image on the compliant hub, oac-apps#440).
`verify.sh` already runs on the hub and prints one `FAIL` line per problem.

Proposal: a CronJob in a namespace of its own, running `verify.sh` daily as a
read-only service account (the `uat-admin-read` rules in the harness's
`setup/uat-admin.yaml` are the starting list, plus what T-25 to T-37 read).
Its output goes to the job's pod log, which the collector sends to the
application tenant. A Loki AlertingRule in the same namespace, listed in
`logAlerts.ruleNamespaces`, fires when a run's log has a `FAIL` line, and
carries `source: loki`, so it reaches `alertmanager-main` like the rules in
section 3. No Prometheus rule, no Pushgateway, and nothing waits on #355.

To settle before building:
- an image that is allowed on the compliant hub (registry.redhat.io or
  registry.access.redhat.com) and has `oc`, `bash` and `python3`; `ose-cli`
  has `oc` and `bash`, and python3 is not checked
- the node probes (T-01, T-19 and others) start privileged pods, which the
  hub's admission policies may refuse for a job; run only the API-reading tests
  at first, and say which tests that leaves out
- how the job is deployed: it is a hand-made object unless it goes in a chart
  (oac-apps), and a reconcile would not undo a chart's copy
- a missed run is silent, so a second rule on the job's last success time
  (kube-state-metrics, path A, in a platform namespace) or on the absence of a
  `verify.sh` summary line in 26 hours

Recommendation on those four (2026-12-16; none checked on a cluster except
where said):
- **Image:** `ose-cli` from registry.redhat.io, pinned by digest, if it has
  python3; T-37 and T-38 need it. Check with `oc run ... -- python3 -V` on the
  hub before choosing. If it does not, the rule-checking tests move into a
  second step on a UBI python image.
- **Scope:** API-reading tests only, first. A grep of `verify.sh` for `oc
  debug`, `oc run`, `oc create`, `oc apply`, `oc exec` and similar flags nine
  tests as running pods or changing state (T-01, T-02, T-07, T-11, T-12, T-13,
  T-27, T-28, T-34); the grep misses helpers, so the real list has to be read
  by hand before the job lists its tests. Say in the job's log which tests it
  skipped, so the gap is visible and not silent.
- **Deployment:** an oac-apps chart, in git, per the rule that hand-set
  cluster state is lost. A new chart is a PR that needs reviewers, so it
  waits until the shape above is agreed.
- **Missed runs:** the job's own last-success time as a platform alert on path
  A (kube-state-metrics), because a Loki rule cannot see a run that never
  logged. That is a second alert, in a platform namespace.

Cost: one chart, one image, one service account with read rules, two alerts.
It adds a daily read of the whole hub; no mutations.

## 4b. The hosted admin kubeconfig in AWS Secrets Manager

The `hosted-cluster` chart pushes each hosted cluster's admin kubeconfig to
`cluster/<hub>/hostedcluster/<name>/kubeadmin` (property `adminKubeconfig`).
The reason, as the chart's author gave it (2026-12-16): it is the secure
distribution point for the people setting up a cluster, which is needed before
OAuth is configured, and it lets people administer a hosted cluster without
admin on the hub. So it probably stays. Then the same detection is needed on
the AWS side, as on the hub (sections 3 and 4).

Checked 2026-12-16 (metadata only, `SecretsManagerOperatorAccess`): eight such
secrets, AWS's default key, no resource policy, so IAM identity policies alone
decide who can read them. The same object also holds `etcdEncryptionKey` (and
`kubeadminPassword` where enabled), because the chart writes all three to one
key; a reader of the kubeconfig gets the etcd encryption key too. Separate
objects would let IAM allow one and not the other; not done. Not known: who
holds `secretsmanager:GetSecretValue` on them, and what reads them today. The
IAM and CloudTrail calls were denied to both of our permission sets.

Detection to build once there is access (none of it exists):
- every `GetSecretValue` on `cluster/*/hostedcluster/*/kubeadmin` is an
  event with a named principal in CloudTrail (a management event). Expected
  readers: the external-secrets role (writes, and reads for the ExternalSecrets
  that use it) and people setting up a cluster, each with an issue, as for
  break-glass.
- to get it to `alertmanager-main` the way the Loki rules do: a CronJob on the
  hub that lists those events with `cloudtrail:LookupEvents` (a read-only
  role, which is a new AWS credential on the hub) and logs one line per
  unexpected read, with a Loki rule on that line; or EventBridge to SNS to a
  webhook receiver, which needs a reachable authenticated endpoint. Whether
  the account has a trail that also writes to CloudWatch Logs (which would
  allow a metric filter and alarm) is not known.
- the same readers allowlist question as section 3: measure a few weeks of
  CloudTrail before choosing it.

## 4c. se-core has none of this

Everything above is on the hubs. Read-only survey of se-core, 2026-12-16
(oac-apps values and the live cluster):

| | compliant-dev-infra, se-prod-hub | se-core |
|---|---|---|
| Logging and Loki operators | installed | **not installed** (operators: cert-manager, external-secrets, MetalLB, nmstate, GitOps, Portworx) |
| API audit profile | `WriteRequestBodies` | `WriteRequestBodies` since 2026-12-17 (oac-apps#441); it was `Default` on 2026-12-16 |
| Audit forwarding and the Loki rules | yes (audit-logging chart; H-09, H-10, T-22, T-37) | none; T-37 and T-38 skip |
| Backup alert | `EtcdBackupJobFailed` (path B) | none: the chart's `EtcdBackupStale` (path C) is not enabled, and no PrometheusRule exists in `etcd-backup`. The CronJob runs (22 h ago at the time) |
| `alertmanager-main` receivers | a route for `source: loki` to a configured receiver | `Default`, `Watchdog` and `Critical`, each with no destination configured: platform alerts fire and go nowhere |

What core runs that matters here: the `core-tang` and `core-keycloak-oauth`
applications, so reads of its secrets and use of its admin credential are the
same kind of event as on the hubs. They are now in the master's audit log at
`WriteRequestBodies`, but nothing forwards or reads that log.

Not checked: whether `UatTestFailed` or any scheduled run covers core (the
harness has none there), and core's own break-glass or admin-kubeconfig
custody.

Options, smallest first. Option 1 is done; the others are not built and none needs a decision today.

1. **Set the audit profile. Done 2026-12-17 (oac-apps#441).** `apiServerAudit` is already a platform-hardening
   chart value; one line in `values/se-core/platform-hardening.yaml` gives
   `WriteRequestBodies`, as on the hubs. The audit stays on the masters (no
   forwarding), so it records more but nothing reads it. It does not
   re-encrypt or restart anything beyond the API servers rolling.
2. **Alert on what already runs, with no new operator.** Enable the
   etcd-backup `staleAlert`. It is path C, which reaches no Alertmanager until
   oac-apps#355, so it needs that first or a platform-namespace copy.
3. **Give `alertmanager-main` a destination on core.** Receivers are the
   route owners' call (section 1); today any alert on core, platform or ours,
   is silent. Worth a question to whoever owns the SE routes.
4. **The full set.** Logging and Loki operators, a LokiStack with object
   storage, the audit-logging chart and ruler namespaces. This is what the hubs
   have and is a sizeable addition to a cluster that has none of it; it needs a
   storage decision (FlashBlade S3) and sizing.

Recommendation: 1 and 3 are cheap and independent; ask before 4, because it is
a design change for core, not a gap-fill.

## 5. Decisions needed

- Whether path C is accepted as pending, or the cert-manager and etcd rules
  get a path A or B copy now.
- Who owns the harness scheduler on the hub, and whether it goes in git.
- Whether a break-glass request alert should be `warning` (now) or `info`.
- What to do about se-core (section 4c): the audit profile is done; an
  Alertmanager destination is still open; the full logging stack only if wanted.
- The allowed-readers list is from about three hours of audit on one hub. It
  needs a few days of Loki data before it is trusted, and the same list is
  assumed to hold on se-prod-hub (not checked).
