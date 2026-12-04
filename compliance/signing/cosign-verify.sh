#!/bin/sh
# Runs inside the cluster, as the script of compliance/signing/cosign-verify-pod.yaml.
# The image under test lives in the internal registry, which is not reachable
# from a laptop, so verification has to run here.
#
# TUF, REKOR, IMG, IDENTITY and ISSUER come from the pod's env.
TOKEN=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
CA=/var/run/secrets/kubernetes.io/serviceaccount/service-ca.crt
cosign initialize --mirror "$TUF" --root "$TUF/root.json" >/dev/null 2>&1
set -- --certificate-identity "$IDENTITY" --certificate-oidc-issuer "$ISSUER" --registry-cacert "$CA" --registry-username pipeline --registry-password "$TOKEN"
echo "=== A. verify naming this cluster's Rekor explicitly ==="
cosign verify "$@" --rekor-url "$REKOR" "$IMG" 2>&1 | tail -10
echo "=== B. verify with the tlog check off: is the signature itself good? ==="
cosign verify "$@" --insecure-ignore-tlog "$IMG" 2>&1 | tail -10
echo "=== C. what is stored next to the image ==="
cosign triangulate "$IMG" --registry-username pipeline --registry-password "$TOKEN" --registry-cacert "$CA" 2>&1 | tail -2
echo "--- signature object ---"
cosign download signature "$IMG" --registry-username pipeline --registry-password "$TOKEN" --registry-cacert "$CA" 2>&1 | head -c 600
echo
echo "=== D. does Rekor know this signature? search by sha256 of the image ==="
cosign verify "$@" --rekor-url "$REKOR" --insecure-ignore-sct "$IMG" 2>&1 | tail -4
