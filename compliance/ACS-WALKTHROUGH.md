# Using and accessing ACS

Talking points and a demo script for walking people through Red Hat Advanced
Cluster Security on the compliant-dev clusters. Written to be read aloud from,
so the "say this" parts are the point and the commands are there to be run on
screen.

**Rehearse it once with the UI open.** The facts and commands below are
verified against the live clusters, but this is ACS 5.0.1 and the left-nav
labels move between releases. Section names here are what the features are
called, not a promise about exact menu wording.

## What it is, in one breath

ACS watches what is actually running on the clusters and tells you when it
breaks a rule: a container running as root, a critical CVE in a running image,
a deployment reaching the internet when it should not. It is not a scanner you
run; it is always on, and it can block a deployment at admission rather than
complain afterwards.

Distinguish it from the Compliance Operator, because people conflate them. The
Compliance Operator answers "does this cluster's configuration match NIST
800-53?" on a schedule. ACS answers "what is running right now, and is it
risky?" continuously. We run both, and they are not redundant.

## How it is deployed here

One Central, on the hub, with all three clusters reporting to it.

| Piece | Where | What it does |
| --- | --- | --- |
| Central + Central DB | hub, `stackrox` | the UI, the API, the database |
| Scanner V4 | hub, `stackrox` | indexes and matches image vulnerabilities |
| Sensor | each cluster | the cluster's single connection to Central |
| Collector | every node | eBPF (`CORE_BPF`) process and network events |
| Admission control | each cluster | can reject a deployment before it exists |

Clusters reporting in: `compliant-dev-infra` (the hub itself),
`compliant-dev-workload0`, and `andalusia`. All three read `True`.

The hub's sensor reaches Central in-cluster (`central.stackrox.svc:443`); the
hosted clusters come in over the public route. That is in git, in
`values/compliant-dev-infra/local-cluster/rhacs.yaml` and
`values/compliant-dev-infra/hosted-clusters/rhacs.yaml`.

## Getting in

**URL:** https://central-stackrox.apps.compliant-dev-infra.nist.int.massopen.cloud

**Normal way in: OpenShift SSO.** Choose the OpenShift auth provider and log in
with the same identity you use for the clusters. No separate password.

**Say this, because it will happen to someone in the room:** logging in
successfully and still seeing nothing is the expected failure. ACS
authenticates you and then looks for a rule granting you a role; with no
matching rule your role is `None`, which is a working login with no
permissions. On this Central the rule is keyed on the
`open-accelerator-admins` group. If someone is in that group and still sees
`None`, that is a Central-side configuration question, not a cluster problem.

**Break-glass: the local admin.** Only when SSO is the thing being debugged.

```
oc -n stackrox get secret central-htpasswd -o jsonpath='{.data.password}' | base64 -d
```

Username `admin`. Do not put it on a slide, and do not hand it out as the
normal path -- a shared admin account defeats the audit trail that is half the
reason we run this.

## The walkthrough

Seven stops, each with the point to make. Twenty minutes at a walk, forty with
questions.

**1. Dashboard, and prove the clusters are there.** Open with cluster health
and show three clusters connected. The point: this is one pane for the whole
estate, including the hosted clusters, and a cluster that stops reporting is
itself the alert. Worth saying that `andalusia` is a test cluster whose GPU
pool is scaled to zero, so it is quiet on purpose.

**2. Violations.** The screen people will actually live in. Filter by cluster,
then by severity. Pick one violation and open it: show that it names the
deployment, the policy it broke, and when. The point: these are live findings
about running workloads, not a report someone has to generate.

**3. Policies, and the enforcement question.** Open a policy and show that it
has a scope and an action. Make the distinction explicit, because it is the
one that matters operationally: a policy can **inform** (you get a violation)
or **enforce** (the thing is blocked). Admission control is enabled on all
three clusters for creates, updates and events, so enforcement here is not
theoretical -- a policy switched to enforce will reject deployments. That is
also the honest warning: do not switch one on during a demo.

**4. Risk.** Deployments ranked by risk rather than by a single CVE. The point:
it combines what the image contains with how the thing is configured and what
it talks to, which is closer to how an attacker sees it than a CVE list is.

**5. Vulnerability management.** Show images and their CVEs, then filter to
fixable. The point: it scans what is deployed, not a wishlist, so "fixable and
deployed" is a work queue. Scanner V4 is what is doing this.

**6. Network graph.** Show observed traffic between namespaces, then the
ability to generate a NetworkPolicy from what it saw.

Two honest caveats here, and they are worth saying out loud because they have
bitten us: the generator writes **ingress only**, so it will not produce the
egress half of a default-deny; and a generated policy containing
`ingress: - {}` means *allow from anywhere*, not "deny", which reads backwards
if you skim it. Useful as a starting draft that a human then edits, not as a
source of truth.

**7. Compliance.** ACS has its own compliance view. Show it, then say plainly
that our NIST evidence comes from the Compliance Operator scans, and ACS's
view is a second opinion with a different scope. Saying which one is
authoritative prevents a later argument.

## For the people who want a CLI

`roxctl` is the command-line client; get it from Central's own download
endpoint rather than a random release page, so the version matches the server.
Authenticate with an API token created in Central under integrations, not with
your SSO session.

The one that earns its place in a pipeline:

```
roxctl image check --image <registry>/<image>:<tag>
```

It fails non-zero when the image breaks a policy, which makes it a build gate.
There is an equivalent for a rendered manifest, which is the better fit for us
since everything is Helm.

## Questions you will get

**"Can I use it to onboard a new cluster?"** Yes, but know the sharp edge: the
cluster registration secret flow onboards *new* clusters only. Central refuses
it for a cluster it already knows, so re-registering an existing cluster is not
the path -- that was a real finding here, not a guess.

**"Does it replace the Compliance Operator?"** No. Different questions, both
needed. See above.

**"Will it block my deployment?"** Only for policies in enforce mode. Admission
control is live on all three clusters, so the mechanism is there; what it does
depends on which policies are switched on.

**"Who do I ask for access?"** Group membership, not a Central account. Point
at whoever manages `open-accelerator-admins`.

## What not to promise

The SSO role mapping on this Central was fixed by hand and is not in git, so it
is not reproduced by rebuilding the cluster. If someone asks whether access
survives a rebuild, the answer today is no, and that is worth an issue rather
than a confident yes.
