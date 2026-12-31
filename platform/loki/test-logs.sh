#!/usr/bin/env bash
# Test de la collecte des logs (#46). Voir docs/logs.md.
# Vérifie qu'Alloy tourne sur chaque nœud, écrit une ligne dans un pod de test et la retrouve
# dans Loki avec une requête LogQL, puis vérifie que Loki reçoit les logs de chaque nœud.
# Les requêtes passent par le proxy de l'apiserver : pas de port-forward. Contexte admin.
#
#   ./platform/loki/test-logs.sh
set -euo pipefail

NS=logging
POD="test-logs-$(date +%s)"
MARK="kube12-test-logs-$RANDOM$RANDOM"
fails=0
ok() { printf '  OK    %s\n' "$1"; }
ko() { printf '  ÉCHEC %s\n' "$1"; fails=$((fails + 1)); }
trap 'kubectl -n "$NS" delete pod "$POD" --ignore-not-found --wait=false >/dev/null' EXIT

urlencode() {
  local s="$1" out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      [a-zA-Z0-9.~_-]) out+="$c" ;;
      *) out+="$(printf '%%%02X' "'$c")" ;;
    esac
  done
  printf '%s' "$out"
}

loki() {
  kubectl get --raw "/api/v1/namespaces/$NS/services/loki:3100/proxy/$1"
}

echo "Alloy"
nodes="$(kubectl get nodes --no-headers | wc -l | tr -d ' ')"
on="$(kubectl -n "$NS" get pods -l app.kubernetes.io/name=alloy --field-selector status.phase=Running \
  -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | grep -c . || true)"
if [ "$on" = "$nodes" ]; then ok "un pod Alloy sur chacun des $nodes nœuds"; else ko "Alloy sur $on nœud(s) sur $nodes"; fi

echo "Loki"
if [ "$(loki ready 2>/dev/null || true)" = ready ]; then ok "loki:3100 prêt"; else ko "loki:3100 ne répond pas ready"; fi

echo "Ligne de test"
kubectl apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $POD
  namespace: $NS
  labels:
    app.kubernetes.io/name: test-logs
    app.kubernetes.io/part-of: loki
spec:
  restartPolicy: Never
  containers:
    - name: test
      image: docker.io/library/busybox:1.37
      command: [sh, -c, "echo $MARK; sleep 300"]
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {cpu: 50m, memory: 32Mi}
      securityContext:
        runAsNonRoot: true
        runAsUser: 65534
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities: {drop: [ALL]}
        seccompProfile: {type: RuntimeDefault}
EOF
kubectl -n "$NS" wait --for=condition=Ready "pod/$POD" --timeout=120s >/dev/null
query="$(urlencode "{namespace=\"$NS\", pod=\"$POD\"} |= \"$MARK\"")"
found=""
for _ in $(seq 1 30); do
  if loki "loki/api/v1/query_range?query=$query&limit=10" | grep -q "$MARK"; then found=1; break; fi
  sleep 2
done
if [ -n "$found" ]; then ok "ligne retrouvée : {pod=\"$POD\"} |= \"$MARK\""; else ko "ligne absente de Loki après 60 s"; fi

echo "Logs de chaque nœud"
query="$(urlencode 'count by (node) (count_over_time({node=~".+"}[15m]))')"
seen="$(loki "loki/api/v1/query?query=$query" | grep -o '"node":"[^"]*"' | sort -u | grep -c . || true)"
if [ "$seen" = "$nodes" ]; then ok "logs reçus des $nodes nœuds"; else ko "logs reçus de $seen nœud(s) sur $nodes"; fi

echo
if [ "$fails" -eq 0 ]; then echo "Tous les tests passent."; else echo "$fails test(s) en échec."; exit 1; fi
