# Droits par groupe OIDC (#43)

Les groupes Keycloak arrivent dans le claim `groups` du jeton dex, et l'apiserver les lit tels quels
(`--oidc-groups-claim=groups`, sans préfixe, #42). Ce dossier donne à chaque groupe un rôle Kubernetes.

Dépend de : l'apiserver qui fait confiance à dex (#42), dex (#41), les groupes du realm `kube` (#40).

| Groupe Keycloak | Droits | Objets |
|---|---|---|
| `kube-admins` | tout, sur tout le cluster | ClusterRoleBinding `kube12-admins` → `cluster-admin` |
| `kube-devs` | lecture de tout le cluster, modification du namespace `app` | RoleBinding `kube12-devs` (namespace `app`) → `edit`, plus la lecture des viewers |
| `kube-viewers` | lecture de tout le cluster, sans les Secrets | ClusterRoleBindings `kube12-lecture` → `view` et `kube12-lecture-cluster` → `kube12-lecture-cluster` |
| aucun groupe | rien : `Forbidden` | |

## 1. Fichiers

| Fichier | Rôle |
|---|---|
| `apps/common/rbac.yaml` | Application Argo CD `rbac` (wave 0) |
| `platform/rbac/manifests/admins.yaml` | `kube-admins` → `cluster-admin` |
| `platform/rbac/manifests/devs.yaml` | `kube-devs` → `edit` dans `app` |
| `platform/rbac/manifests/lecture.yaml` | `kube-viewers` et `kube-devs` → `view` partout, et lecture des nœuds, volumes et StorageClasses |
| `platform/rbac/test-rbac.sh` | tests de chaque profil |

## 2. Fonctionnement

```
jeton dex : email=<login>@kube12.local, groups=[kube-devs]
  └─► apiserver : utilisateur <login>@kube12.local, groupe kube-devs
        └─► RBAC : RoleBinding kube12-devs (app) + ClusterRoleBindings de lecture
```

On utilise les rôles fournis par Kubernetes, sans les recopier :

| ClusterRole | Contenu |
|---|---|
| `cluster-admin` | tout |
| `edit` | lire et modifier la plupart des objets d'un namespace (Deployments, pods, Services, Secrets, ConfigMaps…), mais **pas** les Roles ni les RoleBindings : un dev ne peut pas s'ajouter de droits |
| `view` | lecture seule des objets d'un namespace, **sans les Secrets** |

Un RoleBinding qui pointe vers un ClusterRole ne donne ce rôle que dans son namespace : `edit` ne
s'applique qu'à `app`. Un ClusterRoleBinding le donne dans tous les namespaces.

`view` ne couvre que les objets rangés dans un namespace. Sans `kube12-lecture-cluster`, un viewer ne
pourrait pas faire `kubectl get nodes`, la première commande de [kubectl-oidc.md](kubectl-oidc.md).

Le RBAC ne fait qu'ajouter des droits, il n'y a pas de règle « interdire ». Sans binding, aucun droit.
Les droits s'ajoutent aussi aux ValidatingAdmissionPolicy ([admission-policies.md](admission-policies.md)) :
un dev peut créer un Deployment dans `app`, mais pas en `:latest` ni sans ressources.

`app` est géré par Argo CD (`kube-app`, `selfHeal`) : un changement fait à la main par un dev est
annulé en quelques secondes. Les déploiements passent par Git. `edit` sert à déboguer : logs, `exec`,
`port-forward`, supprimer un pod bloqué.

## 3. Déploiement

Rien à lancer à la main : l'Application racine lit `apps/common/rbac.yaml`.

```bash
kubectl -n argocd get application rbac
kubectl get clusterrolebinding kube12-admins kube12-lecture kube12-lecture-cluster
kubectl -n app get rolebinding kube12-devs
```

Le namespace `app` est créé par l'Application s'il n'existe pas encore (`kube-app` arrive en wave 3).
Il n'est pas supprimé si l'Application `rbac` l'est.

## 4. Changer les droits de quelqu'un

On ne met que des groupes dans les bindings : ajouter un membre ne change rien dans ce dossier.

1. Console Keycloak, realm `kube` → Users → le compte → Groups : changer le groupe.
2. Reporter le changement dans `platform/keycloak/manifests/realm-kube.json` (le realm n'est pas
   réimporté, voir [keycloak.md](keycloak.md) § 6).
3. Le changement compte quand dex émet un nouveau jeton. Pour l'appliquer tout de suite :
   `kubectl oidc-login clean`, puis une commande kubectl (nouveau login).

Pour changer les droits d'un groupe : modifier `platform/rbac/manifests/`, lancer `test-rbac.sh`, commit, push.

## 5. Tests

Avec un contexte admin, sur kind ou sur AWS :

```bash
./platform/rbac/test-rbac.sh
```

Le script se fait passer pour chaque profil (`kubectl auth can-i --as=... --as-group=...`) et vérifie ce
qu'il peut et ne peut pas faire : 22 cas. Pas besoin d'OIDC, donc ça marche aussi en local.

À la main, une vraie requête par profil :

```bash
kubectl -n app delete pod <pod> --as=demo@kube12.local --as-group=kube-viewers
# Forbidden : User "demo@kube12.local" cannot delete resource "pods" ... in the namespace "app"
kubectl -n kube-system create deployment web --image=registry.k8s.io/pause:3.10 --as=dev@kube12.local --as-group=kube-devs
# Forbidden : ... cannot create resource "deployments" ... in the namespace "kube-system"
```

Sur AWS, avec son propre compte ([kubectl-oidc.md](kubectl-oidc.md)) :

```bash
export KUBECONFIG=~/.kube-12/kubeconfig-oidc
kubectl auth whoami                           # Groups : [kube-admins system:authenticated]
kubectl auth can-i '*' '*' --all-namespaces   # admin : yes
```

Puis avec le compte `demo` (`kube-viewers`) : `kubectl get pods -A` marche, `kubectl -n app delete pod <pod>`
est refusé.

| Test | Résultat |
|---|---|
| `test-rbac.sh` sur kind (Kubernetes 1.36.4), manifests appliqués comme par Argo CD | 22/22 |
| viewer : supprimer un pod de `app` | refusé (`Forbidden`) ; lister les pods : OK |
| dev : créer un Deployment dans `app` / dans `kube-system` | OK / refusé |
| dev : supprimer un pod de `app` | OK |
| dev : créer un RoleBinding dans `app` | refusé |
| compte sans groupe : lister les pods de `app` | refusé |
| `test-rbac.sh` avant le déploiement | arrêt immédiat : bindings introuvables |
| kind 3 nœuds avec Argo CD (chart 10.18.0), Application `rbac` sur cette branche | Synced/Healthy, `test-rbac.sh` 22/22 |
| `selfHeal` : `kubectl -n app delete rolebinding kube12-devs` | recréé par Argo CD en 2 s |
| AWS, vrais comptes OIDC (`kubectl auth whoami`, admin et `demo`) | à faire |

## 6. Choix

- **Des groupes, pas des utilisateurs** dans les bindings : l'équipe se gère dans Keycloak, pas dans Git.
- **Les rôles de Kubernetes** (`cluster-admin`, `edit`, `view`) plutôt que des rôles à nous : connus,
  mis à jour avec Kubernetes, et les composants qui le prévoient y ajoutent leurs CRDs (cert-manager, par
  exemple, ajoute la lecture des `Certificate` à `view`).
- **Viewers en lecture sur tout le cluster** : c'est ce que montre Headlamp (#51) avec leur jeton.
  Les Secrets restent exclus (`view`).
- **Devs en lecture partout** en plus de `edit` dans `app` : pour déboguer, il faut voir Traefik, la base
  ou les événements des autres namespaces. Ils ne modifient que `app`.
- **Pas de règle pour un compte sans groupe** : il est authentifié, mais ne voit rien.

## 7. Dépannage

| Symptôme | Piste |
|---|---|
| `Forbidden ... User "<login>@kube12.local"` | compte sans groupe dans Keycloak, ou jeton d'avant le changement : `kubectl oidc-login clean` |
| `kubectl auth whoami` sans groupe `kube-*` | scope `groups` absent de la demande (`oidc_scopes` dans `ansible/inventory/group_vars/all/oidc.yml`) |
| `Unauthorized` | l'apiserver n'accepte pas le jeton : OIDC de l'apiserver (#42), [kubectl-oidc.md](kubectl-oidc.md) § 7 |
| `can-i` dit `yes` mais la création est refusée | ValidatingAdmissionPolicy : le message cite `kube12-...` |
| une modification dans `app` disparaît | Argo CD `selfHeal` : passer par Git |
| `test-rbac.sh` : `erreur` sur chaque ligne | contexte sans droit d'impersonation : utiliser le contexte admin |
| Application `rbac` en erreur sur le RoleBinding | namespace `app` absent : vérifier `CreateNamespace=true` |
