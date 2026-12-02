# Approved software for users: images, a package mirror, or both

*A design note, not a decision. Written 2026-12-02 after the MOC registry
(MOC-issues #812) started working, because the question "so can we use this
for approved user packages?" came up and will get answered badly by default
if nobody writes the trade-offs down.*

## The question

When people start using the compute centre, they need software. The
compliance programme needs to say which software is approved and to show
what is actually running. Two broad shapes:

- **Container images** with the packages already in them, built and scanned
  centrally, used as-is.
- **A package mirror** on the cluster — pip, conda, RPM — from which users
  install what they need.

## Does a mirror recreate the bootstrap problem?

No, and the distinction is worth stating precisely, because the obvious
reading of MOC-issues #848 is "don't host things the cluster needs", which
is not quite the rule.

The rule is about the direction of the dependency, not about where something
runs:

> Nothing in the platform's own startup path may come from something that
> needs the platform running.

`tlshd` breaks that: NFS over TLS needs it, Quay's database needs NFS, so
`tlshd` cannot come from Quay. That is a cycle.

A package mirror is something *user workloads* need. If it is down, nobody
can install anything, but nodes still boot, storage still mounts and the
cluster still runs. That is a layer, not a cycle, and layers are fine. The
same is true of Quay itself.

So "can it be hosted here" is the wrong question. "What breaks if it is
down, and does that include the thing it depends on" is the right one.

## The case for images

Images answer the question the controls actually ask. CM-11 is about
user-installed software and wants it either prohibited or controlled; SI-7
is about knowing software has not been altered. An image digest gives an
exact answer: a fixed set of packages, an SBOM, scan results attached to
that digest, and a guarantee that what ran is what was approved.

A mirror answers a different question. It controls what was *available to
install*, not what a given container is *running*, because that is decided
at runtime by whatever the user typed. For an assessor the difference
matters.

There is also a practical argument: the image half is already built. Quay
runs Clair, and ACS Scanner V4 already indexes every image these clusters
run — 554 of them as of 2026-12-01. Neither scans a package index. Choosing
images reuses the scanning, reporting and policy machinery that exists;
choosing a mirror means standing up a second supply-chain story beside it.

## The case against images alone

The long tail. Someone needs one package nobody anticipated, and a
catalogue of images cannot anticipate everything. The failure mode is not
that they give up — it is that they find a way around the controls, which is
worse for compliance than a mirror would have been.

Images also age badly in a specific way: a CVE in one widely-used package
means rebuilding every image containing it. That is a CI problem rather than
a reason not to do it, but it is real work and it recurs.

## The shape worth arguing for

Both, layered, with the mirror feeding the catalogue rather than competing
with it.

1. **Curated base images** for the common stacks, built in CI, scanned,
   pinned by digest. This is the approved baseline and should be what most
   people use most of the time.
2. **A mirror for the long tail**, so the unusual case is possible and
   *visible* rather than worked around. Its job is not to be the primary
   path.
3. **Lock files and a build pipeline**, so "I need these extra packages"
   produces a new image rather than a hand-modified running container. This
   is what stops the mirror becoming a hole: anything durable graduates into
   something with a digest and a scan.

Without the third part, the mirror is just an unaudited install path with a
curated front end.

## Things to settle before committing

- **What the mirror would be.** Pulp does pip, RPM and container content in
  one service and is Red Hat's, so it is the likely answer if a mirror
  happens rather than a second Nexus or devpi. It is a real service to run,
  and it should be sized before it is promised.
- **Who approves a package.** The technology is the easy half. A curated
  index needs someone deciding what goes in it and a record of why, or it
  becomes a mirror of everything with extra steps.
- **Where the images are built.** CI that can reach the internet, publish to
  the MOC registry, and be trusted — which is the same question #780 asks
  about `tlshd` and `grafana-fips`, now with more consumers.
- **Whether users can build their own.** A pipeline that turns a lock file
  into a scanned image is the difference between this being usable and being
  resented. It is also the hardest part.

## Why this is worth deciding deliberately

The default, if nobody chooses, is that people pull whatever they like from
PyPI inside a container built from whatever base they found, and the
compliance answer to "what is running" becomes "we do not know". That is
much harder to retrofit than to set up, because by then there are users
depending on it.

Related: MOC-issues #812 (the registry), #848 (what may come from it), #780
(the images we build), and `STANDARDS.md` for the controls this is really
about.
