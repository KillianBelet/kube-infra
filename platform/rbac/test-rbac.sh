#!/usr/bin/env bash
# Tests des droits par groupe (#43). Voir docs/rbac.md.
# À lancer avec un contexte admin : kubectl se fait passer pour chaque profil (--as, --as-group),
# donc pas besoin d'OIDC, ça marche aussi sur kind.
#
#   ./platform/rbac/test-rbac.sh
set -euo pipefail

kubectl get clusterrolebinding kube12-admins kube12-lecture kube12-lecture-cluster -o name >/dev/null
kubectl -n app get rolebinding kube12-devs -o name >/dev/null

fails=0

# check <yes|no> <groupe, vide = aucun> <arguments de kubectl auth can-i>
check() {
  local expected="$1" group="$2"
  shift 2
  local args=(--as="test-${group:-aucun}@kube12.local")
  [ -n "$group" ] && args+=(--as-group="$group")
  local got
  got="$(kubectl auth can-i "$@" "${args[@]}" 2>/dev/null || true)"
  if [ "$got" = "$expected" ]; then
    printf '  OK    %-4s %s\n' "$expected" "$*"
  else
    printf '  ÉCHEC %-4s %s (obtenu : %s)\n' "$expected" "$*" "${got:-erreur}"
    fails=$((fails + 1))
  fi
}

echo "kube-admins"
check yes kube-admins '*' '*' --all-namespaces
check yes kube-admins delete nodes

echo "kube-devs"
check yes kube-devs create deployments -n app
check yes kube-devs delete pods -n app
check yes kube-devs get secrets -n app
check yes kube-devs create pods --subresource=exec -n app
check yes kube-devs list pods --all-namespaces
check yes kube-devs list nodes
check no  kube-devs create deployments -n kube-system
check no  kube-devs delete pods -n keycloak
check no  kube-devs get secrets -n keycloak
check no  kube-devs create rolebindings -n app
check no  kube-devs delete nodes

echo "kube-viewers"
check yes kube-viewers list pods --all-namespaces
check yes kube-viewers get pods --subresource=log -n app
check yes kube-viewers list nodes
check no  kube-viewers delete pods -n app
check no  kube-viewers create deployments -n app
check no  kube-viewers get secrets -n app
check no  kube-viewers create pods --subresource=exec -n app

echo "Compte sans groupe"
check no "" list pods -n app
check no "" list nodes

echo
if [ "$fails" -eq 0 ]; then echo "Tous les tests passent."; else echo "$fails test(s) en échec."; exit 1; fi
