#!/usr/bin/env bash
# Scelle le secret OIDC de Headlamp (#51). Voir docs/headlamp.md.
#
#   HEADLAMP_CLIENT_SECRET=... ./platform/headlamp/seal-secrets.sh
#
# Même valeur que HEADLAMP_CLIENT_SECRET de dex-secrets (docs/dex.md § 3).
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
CERT="${KUBESEAL_CERT:-$ROOT/platform/sealed-secrets/team-cert.crt}"
OUT="$DIR/manifests/headlamp-oidc.sealed.yaml"

: "${HEADLAMP_CLIENT_SECRET:?HEADLAMP_CLIENT_SECRET manquant (secret du client headlamp de dex)}"
for bin in kubectl kubeseal; do
  command -v "$bin" >/dev/null || { echo "$bin introuvable" >&2; exit 1; }
done
[ -f "$CERT" ] || { echo "Certificat introuvable : $CERT" >&2; exit 1; }

kubectl create secret generic headlamp-oidc --namespace headlamp \
  --from-literal=OIDC_CLIENT_ID=headlamp --from-literal=OIDC_CLIENT_SECRET="$HEADLAMP_CLIENT_SECRET" \
  --dry-run=client -o yaml |
  kubeseal --cert "$CERT" --format yaml |
  awk '{ print } /^  name: / && !done { print "  labels:"; print "    app.kubernetes.io/name: headlamp"; done = 1 }' > "$OUT"
echo "Écrit : ${OUT#"$ROOT"/}"
