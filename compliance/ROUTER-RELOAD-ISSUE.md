# Hub ingress reloads every 5 seconds — RESOLVED 2026-12-03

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
> The RHACS symptom is traced to a single client: see [Who was dropping the
> connections](#who-was-dropping-the-connections).
>
> Five haproxy generations remain on the VIP node, three of them about 16
> hours old, holding the router pod at 182Mi against 100Mi for its peer. They
> exit when their last connection closes. Which connections those are is not
> visible from inside the pod, and a router rollout would clear them at once,
> but 80Mi on an idle node did not justify one.
>
> Nothing here is outstanding. The one loose thread, if anyone wants the
> memory back sooner, is a `rollout restart` of `router-default` to clear the
> five old haproxy generations; it was not judged worth doing for 80Mi.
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
path to the cluster rather than RHACS — but looking like it is not knowing
it. See below.

## Who was dropping the connections

Settling it did not need the user to retry from another network after all.
The ingress VIP node was sampled with `ss` every two seconds for six minutes,
recording every established connection on port 443, and the resulting
connection lifetimes were lined up against the GOAWAY timestamps in Central's
log.

One client stands out, and one on the same subnet proves it is not the
subnet:

| client | connections in 6 min | median life | deaths |
| --- | --- | --- | --- |
| `<client-a>` | 27 | 47 s | 21 |
| `<client-b>` | 1 | 361 s, the whole window | 0 |

Then the correlation. Central logged five GOAWAYs in that window, and **all
five** fall within three seconds of a `<client-a>` connection ending:

```
GOAWAY 15:13:39   death 15:13:39
GOAWAY 15:14:11   death 15:14:11
GOAWAY 15:15:45   deaths 15:15:44, 15:15:48
GOAWAY 15:15:49   deaths 15:15:48, 15:15:50
GOAWAY 15:17:19   deaths 15:17:18, 15:17:20
```

The remaining deaths are that client's connections to other routes, which
produce no GOAWAY in Central's log because they never reach Central.

The shape of the failure names it. Those 21 deaths are not spread evenly:
they arrive in bursts of 5, 3, 2 and 2 at a single instant.

```
<client-a>  deaths per instant: 5 3 2 2 1 1 1 1 1 1 1 1 1
<client-b>  deaths per instant: (none)
```

Five established connections cannot time out in the same second. They die
together because the path carrying all of them went away for a moment. That
is a link drop at the client, and it accounts for every symptom in the
original report: the in-flight XHRs abort together (`NS_BINDING_ABORTED` on
`metadata`, `status` and `checks` at once), the health poll fails and then
recovers (the green banner), the compliance query never returns inside its
10 s budget, and a DNS lookup attempted during one of the gaps gives "Server
Not Found".

It is not the VPN as a whole and not the resolver. `<client-b>` sat on the
same subnet, reached the same VIP, and held one connection for the entire six
minutes without a single drop. The fault is that one endpoint's network path:
Wi-Fi, the machine's own VPN client, or whatever sits between it and the
cluster. Not RHACS, and not the hub.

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

Two habits did the work. Counting log lines per unit time rather than reading
them found the loop. Sampling connection lifetimes and lining them up against
an application log found the client -- and the control case, a second machine
on the same subnet that dropped nothing in six minutes, is what turned "looks
like his network" into a finding rather than a guess.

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
