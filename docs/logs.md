# Logs : Loki et Alloy (#46)

Alloy tourne sur chaque nœud et envoie à Loki les logs de tous les pods de son nœud. Loki les garde
7 jours. Grafana (#47) les affiche dans Explore, avec la datasource Loki.

Dépend de : app-of-apps (#36), StorageClass `efs-sc` (#28), ValidatingAdmissionPolicy (#52).
Utilisé par : Grafana (#47).

```
pod (stdout / stderr) ──► kubelet ──► API Kubernetes ──► Alloy (un pod par nœud)
                                                            │ labels namespace, pod, container, app, node
                                                            ▼
                                    loki.logging.svc:3100 ──► loki-0 (kube-3, volume efs-sc)
                                                            ▲
                                    Grafana Explore, datasource Loki (uid loki)
```

| | |
|---|---|
| Namespace | `logging` |
| Loki | chart `loki` 7.7.0 (https://grafana.github.io/helm-charts), Loki 3.6.20, mode SingleBinary |
| Pod, Service | `loki-0` sur **kube-3**, Service `loki:3100` |
| Volume | PVC `storage-loki-0`, 10 Gi, `efs-sc` |
| Rétention | 7 jours |
| Alloy | chart `alloy` 1.16.1, Alloy v1.22.1, DaemonSet `alloy` (un pod par nœud, kube-1 compris) |
| Applications Argo CD | `loki` (wave 1), `alloy` (wave 2), dans `apps/common` |

## 1. Fichiers

| Fichier | Rôle |
|---|---|
| `apps/common/loki.yaml`, `apps/common/alloy.yaml` | Applications Argo CD : chart officiel + values du repo |
| `platform/loki/values.yaml` | Loki : mode, stockage, rétention, nœud, ressources |
| `platform/alloy/values.yaml` | Alloy : pipeline des logs, sécurité, RBAC, ressources |
| `platform/loki/test-logs.sh` | test de bout en bout |

## 2. Fonctionnement

### Alloy

La config est dans `alloy.configMap.content` de `platform/alloy/values.yaml` :

1. `discovery.kubernetes` liste les pods **du nœud** du pod Alloy (sélecteur `spec.nodeName`, variable
   `HOSTNAME` posée par le chart). Chaque nœud envoie ses propres logs, sans doublon.
2. `discovery.relabel` pose cinq labels : `namespace`, `pod`, `container`, `app`
   (label `app.kubernetes.io/name` du pod) et `node` (nom du nœud, `kubectl get nodes`).
   `loki.source.kubernetes` ajoute `job` et `instance` (`<namespace>/<pod>:<conteneur>`), et Loki
   ajoute `service_name` (la valeur de `app`).
3. `loki.source.kubernetes` lit les logs par l'API Kubernetes, comme `kubectl logs`.
4. `loki.write` les envoie à `http://loki.logging.svc.cluster.local:3100/loki/api/v1/push`.

Lire les logs par l'API évite de monter `/var/log` du nœud : les fichiers de `/var/log/pods` ne sont
lisibles que par root. Alloy tourne donc sans root (uid 473), avec la racine en lecture seule, et son
ClusterRole ne donne que la lecture des pods, de leurs logs et des namespaces. Les règles par défaut du
chart donnaient aussi la lecture de tous les Secrets du cluster.

Alloy note où il en est dans chaque log dans `/tmp/alloy` (un `emptyDir`). Un pod Alloy recréé peut
renvoyer des lignes déjà envoyées : Loki ignore les doublons exacts (même flux, même horodatage, même ligne).

### Loki

- **SingleBinary** : tous les composants de Loki dans un seul pod. Le mode par défaut du chart
  (SimpleScalable) demande un stockage objet (S3) et au moins trois déploiements.
- **Stockage `filesystem`** sur le volume `efs-sc` : les chunks et l'index (TSDB) sont des fichiers.
  Un pod recréé retrouve ses logs.
- **Rétention** : le compactor supprime ce qui a plus de 7 jours (`retention_period: 168h`). Loki refuse
  aussi les lignes de plus de 7 jours (`reject_old_samples`).
- **Pas d'authentification** (`auth_enabled: false`) : un seul tenant, Grafana et Alloy n'envoient pas
  d'en-tête `X-Scope-OrgID`. Loki n'est pas exposé hors du cluster.
- Désactivés : la gateway nginx (Grafana parle directement à `loki:3100`), les caches memcached, le
  canary, le pod de test, le sidecar des règles, les statistiques envoyées à Grafana Labs.
- Placé sur kube-3, comme dans le schéma « Répartition des pods » (#60).

## 3. Chercher dans les logs

Dans Grafana : Explore, datasource **Loki**, puis une requête LogQL. Les labels servent à choisir les
flux, `|=` cherche dans le texte.

| Requête | Résultat |
|---|---|
| `{namespace="app"}` | logs de l'application |
| `{namespace="app"} \|= "error"` | lignes qui contiennent `error` |
| `{namespace="app"} != "/health"` | sans les lignes des sondes |
| `{namespace="keycloak", container="keycloak"}` | logs de Keycloak |
| `{node="kube-2"}` | tout ce qui tourne sur kube-2 (nom du nœud tel que `kubectl get nodes` l'affiche) |
| `sum by (pod) (count_over_time({namespace="app"}[5m]))` | nombre de lignes par pod sur 5 min |

Sans Grafana :

```bash
kubectl -n logging port-forward svc/loki 3100 &
curl -sG http://localhost:3100/loki/api/v1/query_range \
  --data-urlencode 'query={namespace="app"}' --data-urlencode limit=20
curl -s http://localhost:3100/loki/api/v1/labels          # labels connus
```

Interface d'Alloy (graphe des composants, état de chaque log suivi) :
`kubectl -n logging port-forward ds/alloy 12345`, puis http://localhost:12345.

## 4. Déploiement

Rien à lancer à la main : l'Application racine lit `apps/common/loki.yaml` et `apps/common/alloy.yaml`.

```bash
kubectl -n argocd get application loki alloy
kubectl -n logging get pods,pvc -o wide           # loki-0 sur kube-3, un pod alloy par nœud
kubectl -n logging logs ds/alloy -c alloy --tail=20
```

## 5. Tests

```bash
./platform/loki/test-logs.sh
```

Le script vérifie qu'un pod Alloy tourne sur chaque nœud et que Loki répond. Il écrit ensuite une ligne
unique dans un pod de test et la retrouve avec une requête LogQL, puis vérifie que Loki a reçu des logs
de chaque nœud. Les requêtes passent par le proxy de l'apiserver, avec le contexte admin.

| Test | Résultat |
|---|---|
| kind 3 nœuds (1.36.4), labels `kube12/node`, `efs-sc` en local-path, policies #52 appliquées | Loki et Alloy acceptés par les policies |
| placement | `loki-0` sur kube-3, volume lié ; Alloy sur les 3 nœuds, control plane compris (taint de kind) |
| `test-logs.sh` | 4/4 : Alloy sur 3 nœuds, Loki prêt, ligne retrouvée, logs des 3 nœuds |
| Grafana 13.3.4 avec la datasource de la PR #88 (`loki.logging.svc.cluster.local:3100`, uid `loki`) | « Data source successfully connected » ; `{namespace="app"}` renvoie les lignes d'un pod de test dans `app` |
| kind avec Argo CD (chart 10.18.0), Applications `loki` et `alloy` sur cette branche, `admission-policies` synchronisée avant | les deux Synced/Healthy, `test-logs.sh` 4/4 |
| `selfHeal` : `kubectl scale sts loki --replicas=0` | remis à 1 par Argo CD ; la ligne de test écrite avant est toujours là au redémarrage |
| AWS (volume EFS) : `test-logs.sh`, puis `{namespace="app"}` dans Grafana Explore | à faire |

## 6. Choix

- **Loki SingleBinary sur `efs-sc`** plutôt que SimpleScalable sur S3 : un seul pod à gérer, pas de
  bucket ni de clés AWS, et le volume est déjà là. Assez pour trois nœuds et 7 jours de logs.
- **Alloy plutôt que Promtail** : Promtail n'est plus maintenu, Alloy le remplace.
- **`loki.source.kubernetes`** plutôt que `loki.source.file` sur `/var/log/pods` : pas de `hostPath`
  ni de root. Les logs passent par le kubelet, ce qui reste léger sur trois nœuds.
- **Peu de labels** : chaque combinaison de labels est un flux dans l'index de Loki. Le reste se
  cherche dans le texte (`|=`).
- **Pas encore de `ServiceMonitor`** : les CRDs de kube-prometheus-stack (#45) ne sont pas sur
  `develop`. Ensuite : `monitoring.serviceMonitor.enabled: true` (Loki) et `serviceMonitor.enabled: true`
  (Alloy).

## 7. Dépannage

| Symptôme | Piste |
|---|---|
| un nœud sans pod Alloy | taint sur le nœud : ajouter une toleration dans `controller.tolerations` |
| `loki-0` en `Pending` | volume `efs-sc` non lié (`kubectl -n logging describe pvc storage-loki-0`), ou pas de nœud `kube12/node=kube-3` |
| aucun log dans Loki | `kubectl -n logging logs ds/alloy -c alloy \| grep -i error` : `connection refused` = Loki pas prêt |
| Alloy : `forbidden ... pods/log` | règles RBAC de `platform/alloy/values.yaml` |
| Grafana : `Data source connected, but no labels were received` | aucun log reçu : voir les deux lignes au-dessus |
| Alloy : `entry too far behind` ou `greater_than_max_sample_age` | ligne de plus de 7 jours refusée par Loki : sans effet |
| `loki-0` redémarre, `OOMKilled` | augmenter `singleBinary.resources.limits.memory` |
| logs de `loki-0` au démarrage : `failed to fast-join the memberlist`, `empty ring` | normal pour un pod seul, ça disparaît quand il est prêt |
| modification de la config Alloy sans effet | le config-reloader recharge la ConfigMap en une minute environ : `kubectl -n logging logs ds/alloy -c config-reloader` |
