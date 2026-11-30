#!/usr/bin/env bash
# Teste la connexion à Grafana par dex et Keycloak (#48), comme un navigateur.
#
#   ./platform/monitoring/test-grafana-sso.sh                                        # local
#   GRAFANA_URL=https://grafana.<IP>.sslip.io ./platform/monitoring/test-grafana-sso.sh   # prod
#
# Se connecte avec le compte demo (groupe kube-viewers) : il doit arriver dans Grafana avec le
# rôle Viewer. Mot de passe lu dans le cluster, ou TEST_USER / TEST_PASSWORD / EXPECTED_ROLE.
set -euo pipefail

URL="${GRAFANA_URL:-https://grafana.127.0.0.1.sslip.io}"
TEST_USER="${TEST_USER:-demo}"
EXPECTED_ROLE="${EXPECTED_ROLE:-Viewer}"
PY="$(command -v python3)"

CURL=(curl -sS -m 20)
if [ "${INSECURE:-}" = 1 ] || [[ "$URL" == *127.0.0.1* ]]; then CURL+=(-k); fi
[ -n "${TEST_PASSWORD:-}" ] ||
  TEST_PASSWORD="$(kubectl -n keycloak get secret keycloak-realm-secrets -o jsonpath='{.data.REALM_SECRET_DEMO_PASSWORD}' | base64 -d)"

fails=0
ok()   { printf '  OK    %s\n' "$1"; }
ko()   { printf '  ÉCHEC %s\n' "$1"; fails=$((fails + 1)); }
stop() { ko "$1"; echo; echo "$fails test(s) en échec."; exit 1; }
json() { "$PY" -c "import sys,json; d=json.load(sys.stdin); print($1)"; }

jar="$(mktemp)"
trap 'rm -f "$jar"' EXIT
SESSION=("${CURL[@]}" -b "$jar" -c "$jar")

echo "Grafana : $URL"

# Grafana -> dex -> page de login Keycloak
page="$("${SESSION[@]}" -L -w '\n%{url_effective}' "$URL/login/generic_oauth")"
login_url="${page##*$'\n'}"
case "$login_url" in
  */realms/kube/protocol/openid-connect/auth*) ok "redirection Grafana -> dex -> Keycloak" ;;
  *) stop "redirection vers Keycloak (arrivé sur $login_url)" ;;
esac

action="$(printf '%s' "$page" | grep -o 'id="kc-form-login"[^>]*' | grep -o 'action="[^"]*"' | head -1 |
  sed 's/^action="//; s/"$//; s/&amp;/\&/g')"
[ -n "$action" ] || stop "formulaire de login Keycloak introuvable"

# Login Keycloak -> dex -> callback Grafana -> page d'accueil
final="$("${SESSION[@]}" -L -o /dev/null -w '%{url_effective}' \
  --data-urlencode "username=$TEST_USER" --data-urlencode "password=$TEST_PASSWORD" "$action")"
case "$final" in
  "$URL"/ | "$URL"/\?* | "$URL") ok "retour dans Grafana après le login de $TEST_USER" ;;
  *) stop "pas de retour dans Grafana (arrivé sur $final)" ;;
esac

user="$("${SESSION[@]}" --fail-with-body "$URL/api/user")" || stop "session Grafana absente (/api/user)"
login="$(echo "$user" | json "d['login']")"
[ "$login" = "$TEST_USER" ] && ok "utilisateur Grafana : $login" || ko "utilisateur Grafana (attendu : $TEST_USER, obtenu : $login)"
role="$("${SESSION[@]}" "$URL/api/user/orgs" | json "d[0]['role']")"
[ "$role" = "$EXPECTED_ROLE" ] && ok "rôle : $role" || ko "rôle (attendu : $EXPECTED_ROLE, obtenu : $role)"

echo
if [ "$fails" -eq 0 ]; then echo "Tous les tests passent."; else echo "$fails test(s) en échec."; exit 1; fi
