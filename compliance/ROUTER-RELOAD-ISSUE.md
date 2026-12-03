# Hub ingress reloads every 5 seconds — FIXED 2026-12-03, symptom still open

> Angle-bracket values like `<ingress-vip>`, `<client-a>` and `<client-b>`
> are **redacted internal addresses**, not blanks to fill in. This repo is
> public; see the top-level README § Conventions.

> **STATUS: FIXED.** [oac-apps #339](https://github.com/CCI-MOC/oac-apps/pull/339)
> merged 15:01 UTC and Argo CD had it on the hub 25 seconds later. The router
> went from 58 reloads per pod per five minutes to **zero in three minutes**.
> Tracked as [MOC-issues #853](https://github.com/CCI-MOC/MOC-issues/issues/853),
> closed 2026-12-03 once both follow-ons below were done.
>
> Measured at 15:08 UTC, after the sync:
>
> | | before | after |
> | --- | --- | --- |
> | router reloads | 58 per pod per 5 min | 0 in 3 min, both pods |
> | route update events in 30 s | 16 | 0 |
> | haproxy generations, VIP node | 9 rising to 13 | 5, and no longer rising |
> | that router pod's memory | 253Mi | 182Mi |
> | `route-rate-limits` | flipping Compliant/NonCompliant | Compliant, stably |
>
> Coverage elsewhere stayed intact, which was the risk in a guard like this
> one: the policy still had 21 related objects across 7 namespaces and 0 in
> `trusted-artifact-signer`, with `stackrox/central`, `quay/moc-quay-quay`
> and `observability/grafana` all still carrying the rate-limit annotations.
>
> **Both loose ends are closed too.**
> [oac-apps #343](https://github.com/CCI-MOC/oac-apps/pull/343) merged at
> 15:41 UTC and restored SC-5 coverage by annotating the Ingress instead.
> Verified at 15:49: all four Ingresses annotated, all four generated routes
> carrying the annotations, and two `tcp-request content reject` rules in
> haproxy's backend for each of the four. The policy reports Compliant over
> 25 related objects, up from 21, and the whole thing cost exactly two router
> reloads, five seconds apart, after which it went quiet again.
>
> **The RHACS symptom that started this is still open**, and an earlier
> version of this page got it wrong. See [What the reported symptom
> actually is](#what-the-reported-symptom-actually-is).
>
> Five haproxy generations remain on the VIP node, three of them about 16
> hours old, holding the router pod at 182Mi against 100Mi for its peer. They
> exit when their last connection closes. Which connections those are is not
> visible from inside the pod, and a router rollout would clear them at once,
> but 80Mi on an idle node did not justify one.
>
> Outstanding: the reported RHACS symptom, above. Also, if anyone wants the
> memory back sooner, a `rollout restart` of `router-default` clears the five
> old haproxy generations; it was not judged worth doing for 80Mi.
>
> Everything below is the diagnostic record.

---

**Short version: RHACS was blamed and RHACS was fine. One of our own ACM
policies is in an unwinnable fight with an OpenShift controller, and the hub's
default router has been reloading haproxy every five seconds, continuously,
since 2026-12-02 01:30.**

Cluster: `compliant-dev-infra` (OCP 4.22, hub) · observed 2026-12-03 12:40–13:00 UTC

---

## Symptom as reported

A user working in the RHACS console saw three things in the same minutes:

- The green banner "The server has become reachable again after a connection
  problem."
- "There was an error loading profile checks — timeout of 10000ms exceeded" on
  the Compliance page, on more than one page of results.
- In the browser's network tab, `NS_BINDING_ABORTED` on `metadata`, `status`
  and the `checks?query...` call at once, while other `metadata` and
  `graphql?opname=healths` calls on the same page returned 200.

A fourth screenshot showed Firefox's "Server Not Found" for the OpenShift
console route.

The obvious reading was that RHACS was still sick after the previous night's
`central-db` outage, which had followed swapping the hub's FC430 workers for
SD530s. That reading was wrong on both counts.

## What RHACS was actually doing

Nothing wrong.

| Check | Result |
| --- | --- |
| `central`, `central-db` pods | Running 13h, 0 restarts, 2/2 ready |
| Central CPU / limit | 23m against a 4-core limit; 825Mi against 8Gi |
| `central-db` CPU / limit | 21m against an 8-core limit |
| Cluster operators | all Available, none Progressing or Degraded |
| Nodes | 3 masters + 3 workers, all Ready |
| Secured clusters | hub and `compliant-dev-workload0` HEALTHY, contact seconds old |
| `central-db` connection refused | last at 2026-12-02 23:46:27, none since |

The failing page is not slow either. `/v2/compliance/scan/results/profiles/ocp4-cis/checks`
at offsets 0, 10 and 40:

- **0.46–0.58 s** from inside the cluster, through a port-forward.
- **0.12–0.27 s** from a laptop over the VPN, through the public route.

`/v2/compliance/scan/stats/profiles` returns 3 FAIL / 65 PASS / 21 MANUAL = 89
checks, the same 89 the user's own page header showed. The data was there and
the API was answering in a fifth of the time the UI waits before giving up.

## What was actually broken

`router-default` reloads haproxy **every five seconds**, and has been doing so
without pause:

```
router-default-...-96fr6   350 reloads in 30 minutes
router-default-...-lxrnc   350 reloads in 30 minutes
router-hosted-clusters     0
compliant-dev-workload0    0
```

Five seconds is `RELOAD_INTERVAL`, the router's floor. The router is not
reloading every five seconds because something happens every five seconds; it
is reloading as fast as it is allowed to, because the thing driving it never
stops.

### The loop

1. On 2026-12-02 01:30 the rhtas-operator created four **Ingress** objects in
   `trusted-artifact-signer` (`console-ui`, `fulcio-server`, `rekor-server`,
   `tuf`). OpenShift's `ingress-to-route-controller` turns each into a
   generated Route — `console-ui-cztk5`, `fulcio-server-8mlpm`,
   `rekor-server-jlpk9`, `tuf-xsmdp` — each owned by its Ingress.
2. Our ACM policy `route-rate-limits` (`remediationAction: enforce`, from
   `charts/platform-hardening/templates/route-annotations-policy.yaml` in
   oac-apps) adds three annotations to **every** route outside `openshift-*`
   and `kube-*`:
   `haproxy.router.openshift.io/rate-limit-connections`,
   `…concurrent-tcp`, `…rate-tcp`.
3. `ingress-to-route-controller` forces a generated Route's annotations to
   equal its Ingress's annotations. The three it did not put there are
   stripped back off within a second.
4. Go to 2.

Each write changes the route, so the router rebuilds its config and reloads.

The policy's own comment in the chart says the quiet part out loud:
*"enforce puts them back if an operator drops them."* Against an operator that
will also put them back, that is a loop with no end state.

### Evidence

Watching the four routes for 20 seconds returns 16 update events — one per
route every five seconds. Sampling `tuf-xsmdp` once a second for ten seconds,
the `resourceVersion` climbs while the annotations are *never* present; only
`route.openshift.io/termination: edge`, which is the one annotation the
Ingress carries. Both writers appear in the kube-apiserver audit log on the
masters, on the same four objects:

```
patch  system:serviceaccount:openshift-infra:ingress-to-route-controller
       trusted-artifact-signer/{console-ui-cztk5,fulcio-server-8mlpm,
                                rekor-server-jlpk9,tuf-xsmdp}
update system:serviceaccount:open-cluster-management-agent-addon:
       config-policy-controller-sa          (same four objects)
```

The policy flips between Compliant and NonCompliant as it is read, because it
is genuinely both, five seconds apart.

### What it costs

Every reload starts a fresh haproxy and soft-stops the previous one. A
soft-stopped process stays alive until its last connection closes, and nothing
sets `hard-stop-after`. On the node holding `<ingress-vip>`
(`moc-r4pcc06u03-n03`), the generations are piling up:

```
12:44   9 haproxy processes
12:56  13 haproxy processes, oldest 13.7 hours
```

Router pod memory on that node: **253Mi**, against **92Mi** for its peer on the
node without the VIP. That gap is the backlog of old processes, and it only
grows. This is the real damage, and it is on a trajectory, not a plateau.

## What this did *not* explain

It is tempting to stop here and declare the user's problem solved. It is not.

The `central` route is **passthrough**, so haproxy carries it as a TCP tunnel
with `timeout tunnel 1h`, and a tunnel is handed across a reload intact. To
test that rather than assume it, a single keep-alive connection was held
through the public route with a request every five seconds:

```
15 minutes · 178 requests · 1 connection opened · 0 errors · nothing over 1s
```

That is roughly 180 router reloads survived without so much as a reconnect.
Twenty single requests were also clean, at 0.12–0.42 s each.

So the reload storm is real, and it is not what cut that session. The
remaining evidence points off the cluster:

- Central logs an HTTP/2 **GOAWAY received from a client** about **45 times an
  hour, around the clock, including 03:00–06:00** when nobody was working.
  Something is losing and remaking its connection all night.
- It is not a sensor. Both are HEALTHY, and `compliant-dev-workload0`'s sensor
  log has no reconnect in three hours.
- `NS_BINDING_ABORTED` on three calls *at once*, including the health poll, is
  one HTTP/2 session dying mid-flight — which is also exactly what produces
  the "reachable again" banner and a 10 s timeout on whatever was in flight.
- The "Server Not Found" screenshot is a **DNS failure on the client**. The
  route exists, and the name resolves to `<ingress-vip>` from another machine
  on the VPN, as does any name under `*.apps`.

The honest conclusion at this point was that this looked like one client's
path to the cluster rather than RHACS. That conclusion was wrong, or at
least unfounded, and the next section replaces it.

## What the reported symptom actually is

An earlier version of this page claimed the symptom was traced to one
client's network path, on the strength of connection-churn sampling on the
VIP node. **That was wrong twice over**, and both mistakes are worth keeping
on the page.

**The arrow pointed the other way.** Sampling showed one client's
connections dying in bursts of five and three at a single instant, and all
five of Central's GOAWAYs in the window landing within three seconds of one
of those deaths. That was read as the network dropping the connections and
the UI reacting. It is far more likely to be the reverse: the ACS UI gives up
on a request at ten seconds, aborts every XHR in flight, and the browser
tears the HTTP/2 session down. The bursts are the page abandoning several
requests at once. A cause was inferred from what was really a symptom.

**The control was not a control.** A second client on the same subnet
dropped nothing in six minutes, which was taken as proof that the network
was fine and the first machine was at fault. That client was not using ACS.
It proved only that an idle machine stays connected.

The user's own test is what broke it open: with the network **disconnected**
the UI shows a *different* error. So the ten-second timeout happens while
connectivity is working, and the same failure reproduces on a mobile
hotspot — a different access network entirely.

### What a HAR shows

A three-hour capture from the affected browser, 1630 requests:

| | |
| --- | --- |
| stalled or blocked | 700 of 1630, steady at 3-5 per minute for three hours |
| `wait` on `/v1/metadata` | bimodal: 843 at a 71 ms median, 260 at **7-9 s**, almost nothing between |
| worst affected endpoint | `/v1/metadata` — a static version string that touches no database |
| 299 further requests | `blocked` for exactly 10000 ms, never sent, then aborted |

Two things follow. Whatever costs eight seconds is **below the application**:
`/v1/metadata` does no work, so this is not a slow query, and the compliance
pages are collateral rather than the cause. And a tight 7-9 s cluster with a
near-empty middle is the shape of something recovering from a loss, not of a
server under load.

### The idle-gap correlation

Lining each request up against the gap since the previous one:

| idle gap before the request | stalled |
| --- | --- |
| 1-5 s | **1.0%** (2 of 200) |
| 5-15 s | **59.7%** (335 of 561) |

The ACS UI polls every 10 seconds. This also explains why the server looked
healthy from outside: the probe used to "clear" it polled every **5**
seconds, landing squarely in the one interval that works. A clean result
from a test that cannot fail is not evidence.

### What is ruled out

| test | result |
| --- | --- |
| all 9 pages of checks, with the UI's sort | 0.15-0.24 s each |
| 360 pagination requests through the public route | 0 over 1 s, max 0.35 s |
| limit=100, the whole 89 checks, 69 KB | 0.24 s |
| HTTP/2 through the route, 6 parallel streams | all 200, 0.12-0.15 s |
| ACS roles and access scopes | all Unrestricted; no per-user scope filtering |
| OpenShift auth provider | maps every user to role `None`, so the affected session is the same local `admin` identity the tests used |
| a second admin session, same route, minutes on the page | no error, no banner |

That last row matters: the identity is not the difference, so nothing
permission- or scope-related explains it. What remains untested is the
browser's own long-lived HTTP/2 session.

### Where it stands

Open. The weight is on the affected endpoint rather than the cluster, but
that is a lean and not a finding, and this page has already recorded one
conclusion that did not survive. The next step is the same machine on a
different browser, which separates its network stack from its browser
profile in one move.

## The fix

Two changes to
`charts/platform-hardening/templates/route-annotations-policy.yaml`.

### Stopping the loop — [oac-apps #339](https://github.com/CCI-MOC/oac-apps/pull/339), merged

The `object-templates-raw` loop already skipped `openshift-*` and `kube-*`
namespaces. It now also skips routes owned by an Ingress — any route whose
`.metadata.ownerReferences` contains `kind: Ingress` — because the
annotations on those are not ours to set.

Merged at 15:01 UTC; Argo CD had it on the hub 25 seconds later, and the
reloads stopped dead. Numbers in the status block at the top.

### Restoring the coverage — [oac-apps #343](https://github.com/CCI-MOC/oac-apps/pull/343), merged

Skipping those routes leaves them with no rate limit (SC-5) and no IP
allowlist (SC-7). The annotations have to go on the **Ingress** instead:
`ingress-to-route-controller` copies them down, so the route ends up with
them as the controller's own work rather than as something it will undo on
its next pass.

The open question was whether the operator owning the Ingress would fight
back, which would move the loop up one object rather than ending it. That was
tested on the cluster before the change was written:

| check | result |
| --- | --- |
| annotate the `tuf` Ingress | all three annotations on route `tuf-xsmdp` within 20 s |
| restart `rhtas-operator` to force a full reconcile | annotations still on both objects, checked every 30 s for 3 min |
| router reloads during that window | 0, so no new fight |
| haproxy backend for that route | `tcp-request content reject` rules present |

That last row is the one that matters. An annotation sitting on an object
proves nothing; the reject rules in the backend are the limit actually being
enforced.

The hand-made annotation was removed afterwards, so the hub carried no drift
that git did not own until #343 merged and the policy put the annotations
back itself. The post-merge numbers are in the status block at the top.

### Both

`route-allowlist-vpn` on `compliant-dev-workload0` is built from the same
template and had the same bug. It was quiet only because that cluster has no
Ingress-generated route; both changes cover it too.

## Why this was worth writing down

Three different things were happening at once and only one of them was
visible:

- A storage outage the night before, which had already fixed itself and left a
  banner-shaped memory behind.
- A policy loop nobody was looking for, because it produces no alert, no
  degraded operator and no failing pod — only a log line repeating, and a
  memory figure drifting up on one node.
- A client-side network fault wearing the costume of a server-side one.

The node swap was the newest change, so it drew the suspicion. It was not
involved in any of the three.

Counting log lines per unit time rather than reading them found the loop.

The other half is a warning. Having found something real, it was tempting to
let it explain the complaint that started the search, and then to read a
symptom -- connections dying in bursts -- as its cause. Two tests that could
not fail were offered as proof: a probe polling every 5 seconds when the
failure needs a 10 second gap, and a "control" client that was idle. Both
came back clean, and clean was taken for healthy.

What broke it open was the user doing the obvious thing and pulling the
network cable, which produced a *different* error. One disconfirming test
from the person with the problem beat three confirming ones from the person
with the tooling.

---

## Appendix: seeing it for yourself

Four commands against the hub. Point `KUBECONFIG` at a cluster-admin
kubeconfig for `compliant-dev-infra` first. Output shown is from
2026-12-03 13:14 UTC, while the loop was running.

### 1. Count the reloads

```sh
oc -n openshift-ingress get pods \
  -l ingresscontroller.operator.openshift.io/deployment-ingresscontroller=default -o name |
while read p; do
  echo "$p: $(oc -n openshift-ingress logs ${p#pod/} --since=5m | grep -c 'router reloaded')"
done
```

```
pod/router-default-6f5888865c-96fr6: 58
pod/router-default-6f5888865c-lxrnc: 58
```

Fifty-eight reloads in five minutes, on both pods. A cluster that is not in
this state gives you 0.

### 2. See the five-second cadence

A count can hide a burst; the timestamps cannot.

```sh
oc -n openshift-ingress logs deploy/router-default --since=1m |
  awk '/router reloaded/{print $2}' | tail -8
```

```
13:14:22.416020
13:14:27.426023
13:14:34.100451
13:14:39.129925
13:14:44.088475
13:14:49.108655
13:14:54.085543
13:14:59.101606
```

Five seconds apart. That is `RELOAD_INTERVAL`, the router's floor — so this is
not something happening every five seconds, it is something continuous being
rate-limited.

### 3. Find what is driving it

The router reloads when a route changes, so watch the routes.

```sh
oc -n trusted-artifact-signer get routes -w --no-headers
```

Four routes, one event each about every five seconds, indefinitely:
`console-ui-cztk5`, `fulcio-server-8mlpm`, `rekor-server-jlpk9`, `tuf-xsmdp`.
Those are the Ingress-generated routes that `route-rate-limits` and
`ingress-to-route-controller` take turns rewriting.

### 4. See what it costs

This matters more than the log noise.

```sh
oc -n openshift-ingress get pods \
  -l ingresscontroller.operator.openshift.io/deployment-ingresscontroller=default \
  -o custom-columns=P:.metadata.name,N:.spec.nodeName --no-headers |
while read p n; do
  echo "$n haproxy=$(oc -n openshift-ingress exec $p -- pgrep -c -f 'haproxy -f') \
mem=$(oc -n openshift-ingress adm top pod $p --no-headers | awk '{print $3}')"
done
```

```
moc-r4pcc06u03-n04  haproxy=1  mem=96Mi
moc-r4pcc06u03-n03  haproxy=9  mem=235Mi
```

Each reload soft-stops the previous haproxy, which then lives until its last
connection closes. On the node holding the ingress VIP they stack up. The
process count swings between roughly 1 and 14 depending on when you catch it;
the memory gap against the other node is the steadier signal.

### Two further checks

The compliance API, to show the backend is not the problem. With the admin
password from `oc -n stackrox get secret central-htpasswd -o jsonpath='{.data.password}' | base64 -d`
and a port-forward to `svc/central`:

```sh
curl -sk -u "admin:$PW" -w 'HTTP %{http_code} total=%{time_total}\n' -o /dev/null \
  "https://localhost:18443/v2/compliance/scan/results/profiles/ocp4-cis/checks?query.pagination.limit=10"
```

0.46–0.58 s inside the cluster, 0.12–0.27 s through the public route, against
the UI's 10 s timeout.

Who is writing to the routes, from the kube-apiserver audit log on each master
(`ingress-to-route-controller` and `config-policy-controller-sa` both appear,
on the same four objects):

```sh
oc adm node-logs <master> --path=kube-apiserver/audit.log |
  grep '"resource":"routes"' | tail -400
```

### Which client is dropping connections

This is the one worth keeping. There is no `tcpdump` on RHCOS, so sample the
VIP node's socket table instead and work out connection lifetimes afterwards.
Six minutes at two-second resolution is enough to separate a client that
reconnects constantly from one that does not:

```sh
oc debug node/<vip-node> --quiet -- chroot /host bash -c '
  for i in $(seq 1 180); do
    ss -tnH state established "( sport = :443 )" |
      awk -v t=$(date -u +%s) "{print t, \$4}"
    sleep 2
  done' > conns.txt
```

Group by peer address: first and last timestamp per `addr:port` gives each
connection's lifetime, and the count per address gives the churn. Then line
the connection end times up against Central's GOAWAYs:

```sh
oc -n stackrox logs <central-pod> -c central --since=25m |
  awk '/received GOAWAY/{print $2}'
```

Always sample a second client on the same subnet at the same time. Without
that control there is no way to tell a bad endpoint from a bad network.
