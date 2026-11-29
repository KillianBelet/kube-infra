# Headlamp (#50, #51)

Tableau de bord web du cluster : pods, logs, événements, ressources de chaque namespace.

| | |
|---|---|
| URL | `https://headlamp.<IP>.sslip.io` (local : `https://headlamp.127.0.0.1.sslip.io`) |
| Chart | `headlamp` 0.46.0 (https://kubernetes-sigs.github.io/headlamp/) |
| Namespace | `headlamp`, Service `headlamp:80` |
| Application Argo CD | `headlamp` (wave 2), `apps/local/headlamp.yaml` et `apps/prod/headlamp.yaml` |
| Values | `platform/headlamp/values.yaml` ; SSO (prod) : `valuesObject` de `apps/prod/headlamp.yaml` |
| Secret OIDC (prod) | `platform/headlamp/manifests/headlamp-oidc.sealed.yaml`, `platform/headlamp/seal-secrets.sh` |

## 1. Droits

Headlamp n'a aucun droit à lui : chaque appel à l'apiserver part avec le jeton de la personne connectée. Ce que
l'on voit et ce que l'on peut modifier, c'est le RBAC de son compte (#43).

Le chart donne `cluster-admin` au compte de service de Headlamp par défaut : c'est désactivé
(`clusterRoleBinding.create: false`). Sans jeton, l'API répond 403.

## 2. Se connecter

### Prod : compte Keycloak (#51)

Bouton « Sign in » : Headlamp envoie sur dex puis Keycloak (realm `kube`). Il reçoit un ID token de dex et le
présente à l'apiserver ; les droits sont ceux du RBAC pour l'email et les groupes du compte (#43).

| Réglage | Valeur |
|---|---|
| client dex | `headlamp`, redirect `https://headlamp.<IP>.sslip.io/oidc-callback` ([dex.md](dex.md) § 4) |
| secret | Secret `headlamp-oidc` (`OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`), même valeur que `HEADLAMP_CLIENT_SECRET` de dex |
| issuer, callback, scopes | variables `OIDC_ISSUER_URL`, `OIDC_CALLBACK_URL`, `OIDC_SCOPES` de `apps/prod/headlamp.yaml` |
| audience du jeton | `kubernetes` et `headlamp` |

L'apiserver n'accepte que les jetons du client `kubernetes` (#42). Le client `kubernetes` de dex fait donc confiance à
`headlamp` (`trustedPeers`), et Headlamp demande le scope `audience:server:client_id:kubernetes` : le jeton porte les
deux audiences, l'apiserver et Headlamp l'acceptent.

Changer le secret : `HEADLAMP_CLIENT_SECRET=<valeur> ./platform/dex/seal-secrets.sh`, puis
`HEADLAMP_CLIENT_SECRET=<valeur> ./platform/headlamp/seal-secrets.sh`.

En local, pas de SSO : l'apiserver de kind n'a pas l'OIDC ([kubectl-oidc.md](kubectl-oidc.md)).

### Local, ou secours : jeton Kubernetes

Headlamp accepte aussi un jeton Kubernetes. Par exemple, un compte en lecture seule :

```bash
kubectl -n headlamp create serviceaccount viewer
kubectl create clusterrolebinding headlamp-viewer --clusterrole=view --serviceaccount=headlamp:viewer
kubectl -n headlamp create token viewer --duration=8h      # à coller dans Headlamp
```

## 3. Vérifier

```bash
kubectl -n argocd get application headlamp
kubectl -n headlamp get pods,svc
curl -s -o /dev/null -w '%{http_code}\n' https://headlamp.<IP>.sslip.io/                                   # 200
curl -s -o /dev/null -w '%{http_code}\n' https://headlamp.<IP>.sslip.io/clusters/main/api/v1/namespaces    # 403 sans jeton
curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" \
  https://headlamp.<IP>.sslip.io/clusters/main/api/v1/namespaces                                           # 200
```

Testé sur kind : UI en 200 par la route HTTPS, API en 403 sans jeton, compte `view` : lecture 200 et suppression
d'un pod refusée (403), aucun ClusterRoleBinding créé par le chart.

SSO (#51), testé sur kind avec Keycloak et dex (domaine local, `-oidc-skip-tls-verify` pour le certificat par défaut
de Traefik) : redirection Headlamp -> dex avec les deux audiences, login `demo` sur Keycloak, retour sur
`/oidc-callback` et échange du code réussi. ID token obtenu : `aud: [kubernetes, headlamp]`, `groups: [kube-viewers]`.
L'appel à l'apiserver avec ce jeton est à vérifier sur AWS (pas d'OIDC sur l'apiserver de kind).

Sur AWS, un viewer :

```bash
# se connecter avec un compte du groupe kube-viewers, puis dans Headlamp : la liste des pods s'affiche,
# la suppression d'un pod est refusée (forbidden). Même vérification en ligne de commande :
kubectl --kubeconfig ~/.kube-12/kubeconfig-oidc auth can-i delete pods -n app   # no
```

## 4. Dépannage

| Symptôme | Piste |
|---|---|
| tout est vide ou « forbidden » après connexion | le compte n'a pas de droits : RBAC (#43) |
| `404` sur la route | Service absent : `kubectl -n headlamp get svc headlamp`, route `headlamp` de `platform/ingress` |
| jeton refusé | jeton expiré (`kubectl create token` : 1 h par défaut, `--duration` pour plus) |
| SSO : `Unauthorized` après le login | jeton sans audience `kubernetes` : `trustedPeers` absent dans dex, ou scope `audience:server:client_id:kubernetes` retiré de `OIDC_SCOPES` |
| SSO : erreur au retour sur `/oidc-callback` | `headlamp-oidc` différent de `HEADLAMP_CLIENT_SECRET` de dex |
| SSO : page d'erreur de Headlamp avant dex | dex injoignable depuis le pod, ou certificat staging sur la route `dex` (il faut `letsencrypt-prod`) |
