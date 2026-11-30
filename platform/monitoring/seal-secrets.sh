#!/usr/bin/env bash
# Scelle les secrets du monitoring (namespace monitoring). Voir docs/monitoring.md.
#
#   ./platform/monitoring/seal-secrets.sh
#
# grafana-admin (#47) : compte admin local de Grafana. Mot de passe généré si le fichier n'existe
# pas, ou pris dans GRAFANA_ADMIN_PASSWORD. Affiché une seule fois : le garder hors de Git.
# alertmanager-discord (#59) : webhook du salon Discord des alertes, si DISCORD_WEBHOOK_URL est fourni
#   DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/... ./platform/monitoring/seal-secrets.sh
# grafana-oauth (#48) : secret du client grafana de dex, si GRAFANA_CLIENT_SECRET est fourni. Même
# valeur que GRAFANA_CLIENT_SECRET de dex-secrets (docs/dex.md § 3).
#   GRAFANA_CLIENT_SECRET=... ./platform/monitoring/seal-secrets.sh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
CERT="${KUBESEAL_CERT:-$ROOT/platform/sealed-secrets/team-cert.crt}"
OUT="$DIR/manifests"
NAMESPACE=monitoring

for bin in kubectl kubeseal openssl; do
  command -v "$bin" >/dev/null || { echo "$bin introuvable" >&2; exit 1; }
done
[ -f "$CERT" ] || { echo "Certificat introuvable : $CERT" >&2; exit 1; }

gen() { openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32; }

# seal <label name> <fichier> : scelle le Secret lu sur l'entrée standard et l'ajoute au
# kustomization.yaml s'il n'y est pas
seal() {
  kubeseal --cert "$CERT" --format yaml |
    awk -v n="$1" '{ print } /^  name: / && !done { print "  labels:"; print "    app.kubernetes.io/name: " n; done = 1 }' > "$OUT/$2"
  if ! grep -q "^  - $2$" "$OUT/kustomization.yaml"; then
    awk -v f="$2" '{ print } /^  - grafana-admin.sealed.yaml$/ { print "  - " f }' \
      "$OUT/kustomization.yaml" > "$OUT/kustomization.yaml.tmp"
    mv "$OUT/kustomization.yaml.tmp" "$OUT/kustomization.yaml"
  fi
  echo "Écrit : ${OUT#"$ROOT"/}/$2"
}

if [ -n "${GRAFANA_ADMIN_PASSWORD:-}" ] || [ ! -f "$OUT/grafana-admin.sealed.yaml" ]; then
  pw="${GRAFANA_ADMIN_PASSWORD:-$(gen)}"
  kubectl create secret generic grafana-admin --namespace "$NAMESPACE" \
    --from-literal=admin-user=admin --from-literal=admin-password="$pw" \
    --dry-run=client -o yaml | seal grafana grafana-admin.sealed.yaml
  [ -n "${GRAFANA_ADMIN_PASSWORD:-}" ] || echo "Mot de passe admin Grafana (affiché une seule fois) : $pw"
else
  echo "Inchangé : grafana-admin"
fi

if [ -n "${DISCORD_WEBHOOK_URL:-}" ]; then
  kubectl create secret generic alertmanager-discord --namespace "$NAMESPACE" \
    --from-literal=webhook-url="$DISCORD_WEBHOOK_URL" \
    --dry-run=client -o yaml | seal alertmanager alertmanager-discord.sealed.yaml
else
  echo "DISCORD_WEBHOOK_URL absent : alertmanager-discord non modifié"
fi

if [ -n "${GRAFANA_CLIENT_SECRET:-}" ]; then
  kubectl create secret generic grafana-oauth --namespace "$NAMESPACE" \
    --from-literal=GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET="$GRAFANA_CLIENT_SECRET" \
    --dry-run=client -o yaml | seal grafana grafana-oauth.sealed.yaml
else
  echo "GRAFANA_CLIENT_SECRET absent : grafana-oauth non modifié"
fi
