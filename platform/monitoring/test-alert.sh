#!/usr/bin/env bash
# Envoie une alerte de test à Alertmanager (#59) : elle doit arriver sur Discord en moins d'une minute.
#
#   ./platform/monitoring/test-alert.sh            # alerte « AlerteDeTest », severity warning
#   ./platform/monitoring/test-alert.sh critical
set -euo pipefail
severity="${1:-warning}"
kubectl -n monitoring exec alertmanager-kube-prometheus-stack-alertmanager-0 -c alertmanager -- \
  amtool alert add AlerteDeTest "severity=$severity" namespace=monitoring \
  --annotation='summary="Alerte de test"' \
  --annotation='description="Envoyée avec test-alert.sh pour vérifier le routage"' \
  --alertmanager.url=http://localhost:9093
echo "Alerte envoyée ($severity). Elle se résout seule dans 5 min (message [RÉSOLU] sur Discord)."
