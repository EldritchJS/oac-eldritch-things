# Proving that signing actually signs

`copy-image-task.yaml` is the smallest thing that exercises the whole chain:
it copies a base image into the cluster's internal registry with skopeo and
reports `IMAGE_URL` and `IMAGE_DIGEST`, which are the type hints Tekton
Chains looks for. Everything after that is Chains, Fulcio, Rekor and TUF
doing their jobs or failing to.

Run it in a namespace with the `pipeline` service account:

    oc new-project signing-demo
    oc apply -f copy-image-task.yaml
    oc create -f - <<'EOF'
    apiVersion: tekton.dev/v1
    kind: TaskRun
    metadata:
      generateName: signing-proof-
    spec:
      serviceAccountName: pipeline
      taskRef: {kind: Task, name: copy-image}
      timeout: 1h0m0s
    EOF

## What to look at, and what to ignore

**Ignore `chains.tekton.dev/signed`.** It said `true` on
compliant-dev-workload0 on 2026-12-03 while nothing had been signed: Chains
could not reach TUF through a blocked route, could not configure its x509
signer, built the payloads anyway, and marked the TaskRun done. The
annotation proves only that Chains looked at the TaskRun.

**Look at `chains.tekton.dev/transparency`**, which is written only when an
entry was really uploaded, and at Rekor's `treeSize` before and after:

    curl -sk "$REKOR/api/v1/log" | python3 -c 'import json,sys; print(json.load(sys.stdin)["treeSize"])'

A signed run adds two entries, a `dsse` attestation and a `hashedrekord`
signature. Then read the certificate out of each entry and check who it was
issued to -- a Fulcio certificate bound to the wrong identity is not better
than no signature:

    URI:https://kubernetes.io/namespaces/openshift-pipelines/serviceaccounts/tekton-chains-controller

## Measured on compliant-dev-workload0, 2026-12-04

After oac-apps #345 put the VPN pool and the cluster's pod network on the
route allowlist:

- the TUF, Rekor and Fulcio routes answer from a VPN client (200, 200, and
  404 for Fulcio's root, which has no handler there);
- Chains logged `Root status` with a complete TUF metadata set and the
  five expected targets, then `Signing with fulcio ...`;
- Rekor went from `treeSize` 1 to 3, indices 1 and 2, `dsse` then
  `hashedrekord`;
- both certificates were issued by the cluster's own Fulcio
  (`O = Massachusetts Open Cloud`) and carry the service-account SAN above,
  valid for ten minutes.

Signing happens. Whether anything *refuses* an unsigned image is a separate
question, tracked as MOC-issues #849.

## Verifying, which is a separate question (2026-12-04)

MOC-issues #849 recorded `cosign verify` failing with "signature not found
in transparency log". That was measured when the log was empty, so it had
to be asked again. Verification runs inside the cluster, because the image
is in the internal registry: `cosign-verify-pod.yaml` and
`cosign-verify.sh`.

Against a freshly signed image on compliant-dev-workload0:

    cosign verify --rekor-url <this cluster's Rekor>     PASS
    cosign verify (no --rekor-url)                       FAIL
      "no matching signatures: signature not found in transparency log"
    cosign verify --insecure-ignore-tlog                 PASS
    cosign verify-attestation --type slsaprovenance      PASS, no --rekor-url needed

So the signature and the certificate are sound either way, and the entry is
in the log. **The client has to be pointed at this cluster's Rekor for the
image signature**; `cosign initialize` against our TUF mirror is not enough
on its own. The attestation verifies without it. That difference is the
thing to carry into whatever enforces: a policy that checks signatures
needs the Rekor URL configured, or it will fail closed on good images for a
reason that reads like a bad signature.

What a pass prints, and what each line is worth:

    - The cosign claims were validated
    - Existence of the claims in the transparency log was verified offline
    - The code-signing certificate was verified using trusted CA certificates
    Certificate subject: https://kubernetes.io/namespaces/openshift-pipelines/
                         serviceaccounts/tekton-chains-controller
    Certificate issuer URL: https://oac-clusters-oidc.s3.us-east-1.amazonaws.com/
                            compliant-dev-workload0

The subject line is the one that matters. A signature from some other
workload would verify as cleanly; `--certificate-identity` and
`--certificate-oidc-issuer` are what make it mean "Chains on this cluster
signed this".

The decoded SLSA provenance names the TaskRun that built the image, the
skopeo image it ran, and the source it copied, with `buildType
tekton.dev/v1/TaskRun` and `builder.id https://tekton.dev/chains/v2`.
