# Monitoring : kube-prometheus-stack (#45, #47, #48, #58, #59)

Prometheus collecte les métriques du cluster, des nœuds et de l'application. Alertmanager reçoit les
alertes de Prometheus. node-exporter tourne sur chaque nœud. Grafana affiche le tout.

| | |
|---|---|
| Chart | `kube-prometheus-stack` 94.1.0 (https://prometheus-community.github.io/helm-charts) |
| Namespace | `monitoring` |
| Application Argo CD | `kube-prometheus-stack` (wave 1, `apps/local` et `apps/prod`) |
| Prometheus | Service `kube-prometheus-stack-prometheus:9090`, volume `efs-sc` |
| Alertmanager | Service `kube-prometheus-stack-alertmanager:9093`, volume `efs-sc` |
| Grafana | `https://grafana.<IP>.sslip.io` (local : `https://grafana.127.0.0.1.sslip.io`), Service `kube-prometheus-stack-grafana:80` |

Wave 1 : les CRDs (`ServiceMonitor`, `PrometheusRule`...) doivent exister avant l'application (wave 3), qui
déclare son propre `ServiceMonitor` (#58).

## 1. Fichiers

| Fichier | Rôle |
|---|---|
| `apps/local/kube-prometheus-stack.yaml`, `apps/prod/kube-prometheus-stack.yaml` | Application Argo CD |
| `platform/monitoring/values.yaml` | values communes : rétention, volumes, ressources, exporters |
| `platform/monitoring/values-local.yaml` | local : rétention et volume plus petits |
| `platform/monitoring/manifests/` | secret admin de Grafana (scellé) et dashboards, deuxième source de l'Application |
| `platform/monitoring/manifests/dashboards/*.json` | dashboards maison, un fichier par dashboard |
| `platform/monitoring/seal-secrets.sh` | scelle les secrets du namespace `monitoring` (admin Grafana, webhook Discord) |
| `platform/monitoring/manifests/alert-rules.yaml` | règles d'alerte du projet (#59) |
| `platform/monitoring/manifests/alertmanager-discord.yaml` | routage des alertes vers Discord (#59) |
| `platform/monitoring/test-alert.sh` | envoie une alerte de test |
| `platform/monitoring/test-grafana-sso.sh` | teste la connexion à Grafana par Keycloak (#48) |

## 2. Ce qui est déployé

| Composant | Type | Où |
|---|---|---|
| Prometheus | StatefulSet (1 replica) | volume `efs-sc` 10 Gi, rétention 7 jours ou 8 Go (local : 2 jours, 2 Gi) |
| Alertmanager | StatefulSet (1 replica) | volume `efs-sc` 1 Gi |
| prometheus-operator | Deployment | crée Prometheus et Alertmanager à partir des CRDs |
| node-exporter | DaemonSet | un pod par nœud, kube-1 compris |
| kube-state-metrics | Deployment | état des objets Kubernetes |

Prometheus lit les `ServiceMonitor`, `PodMonitor` et `PrometheusRule` de **tous** les namespaces, sans label
imposé (`*SelectorNilUsesHelmValues: false`). Un composant n'a qu'à déclarer son `ServiceMonitor`.


## 3. Composants du control plane

kubeadm fait écouter le controller-manager, le scheduler, les métriques d'etcd et kube-proxy sur `127.0.0.1` :
Prometheus ne peut pas les joindre. Ils écoutent sur toutes les interfaces :

| Composant | Port | Réglage |
|---|---|---|
| kube-controller-manager | 10257 (HTTPS) | `bind-address: 0.0.0.0` |
| kube-scheduler | 10259 (HTTPS) | `bind-address: 0.0.0.0` |
| etcd (métriques seules) | 2381 (HTTP) | `listen-metrics-urls: http://0.0.0.0:2381` |
| kube-proxy | 10249 (HTTP) | `metricsBindAddress: 0.0.0.0:10249` |

- Prod : `ansible/roles/control_plane/templates/kubeadm-config.yaml.j2`. Le security group n'ouvre ces ports
  qu'entre les nœuds.
- Local : `kubeadmConfigPatches` de `ansible/templates/kind-config.yaml.j2`.

Ces réglages sont pris à la création du cluster. Sur un cluster existant : recréer le cluster local
(`local-down.yml` puis `local.yml`) ; en prod, modifier les manifests statiques de kube-1
(`/etc/kubernetes/manifests/`) et la ConfigMap `kube-proxy`, ou reconstruire le cluster (runbook).

## 4. Grafana (#47)

Rien n'est créé à la main : tout vient de Git et revient à l'identique quand le pod est recréé (pas de volume).

| | Source |
|---|---|
| Datasource Prometheus (par défaut) | ajoutée par le chart, uid `prometheus` |
| Datasource Alertmanager | ajoutée par le chart, uid `alertmanager` |
| Datasource Loki | `additionalDataSources`, uid `loki`, `http://loki.logging.svc.cluster.local:3100` (#46 : garder ce nom de Service, ou changer l'URL ici) |
| Dashboards cluster, nœuds, pods, control plane | ceux du chart (`defaultDashboardsEnabled`), dossier General |
| Dashboard « Application kube-app » | `manifests/dashboards/kube-app.json`, dossier kube12 : replicas, un pod par nœud, redémarrages, targets, base joignable, requêtes, latence, erreurs 5xx, CPU, mémoire |

Le sidecar de Grafana charge toute ConfigMap qui a le label `grafana_dashboard: "1"`, dans tous les namespaces.
Pour ajouter un dashboard : l'exporter en JSON depuis Grafana, le poser dans `manifests/dashboards/`, l'ajouter au
`configMapGenerator` de `manifests/kustomization.yaml`. Les modifications faites dans l'UI ne sont pas gardées.

### Connexion par Keycloak (#48)

Bouton « Sign in with Keycloak » : Grafana envoie sur dex, qui envoie sur Keycloak (realm `kube`). Le rôle vient des
groupes du jeton :

| Groupe Keycloak | Rôle Grafana |
|---|---|
| `kube-admins` | Admin |
| `kube-devs` | Editor |
| `kube-viewers` | Viewer |
| aucun des trois | connexion refusée (`role_attribute_strict`) |

| Réglage | Valeur |
|---|---|
| client dex | `grafana`, redirect `https://grafana.<IP>.sslip.io/login/generic_oauth` ([dex.md](dex.md) § 4) |
| secret du client | Secret `grafana-oauth` (`manifests/grafana-oauth.sealed.yaml`), même valeur que `GRAFANA_CLIENT_SECRET` de dex |
| `auth_url` (navigateur) | `https://dex.<IP>.sslip.io/auth` |
| `token_url`, `api_url` (Grafana) | Service `dex.dex.svc.cluster.local:5556` : pas de sortie par Internet, marche aussi en local |
| `root_url` | `https://grafana.<IP>.sslip.io` |

`root_url` et `auth_url` dépendent du domaine : `values-local.yaml` en local, `valuesObject` de
`apps/prod/kube-prometheus-stack.yaml` en prod (à mettre à jour avec les autres `a-renseigner.sslip.io`).

Changer le secret du client : `GRAFANA_CLIENT_SECRET=<valeur> ./platform/dex/seal-secrets.sh` puis la même commande
avec `./platform/monitoring/seal-secrets.sh`.

Compte admin local (secours si dex ou Keycloak est en panne) : Secret `grafana-admin`, scellé dans
`manifests/grafana-admin.sealed.yaml`.

```bash
./platform/monitoring/seal-secrets.sh                              # crée le secret s'il n'existe pas
GRAFANA_ADMIN_PASSWORD=<nouveau> ./platform/monitoring/seal-secrets.sh   # le change
```

Le mot de passe actuel est gardé hors de Git (gestionnaire de mots de passe de l'équipe).

## 5. Métriques de l'application (#58)

| Métrique | D'où | Collecte |
|---|---|---|
| `app_up`, `app_db_up`, `app_counter_total` | `/metrics` de l'app, port 9090 de chaque replica | ServiceMonitor `kube-app` (repo `kube-app`, `deploy/base`) |
| `traefik_service_requests_total` (par code), `traefik_service_request_duration_seconds` | Traefik, port 9100 | PodMonitor `traefik` (`manifests/traefik-podmonitor.yaml`) |

PHP ne garde rien entre deux requêtes : le nombre de requêtes, la latence et les erreurs viennent de Traefik, qui
voit passer tout le trafic de l'Ingress. Le service de l'application y porte le label
`service="app-kube-app-80@kubernetes"`.

## 6. Alertes (#59)

Règles du projet (`PrometheusRule kube12-alerts`), en plus des règles par défaut du chart :

| Alerte | Condition | Sévérité |
|---|---|---|
| `NoeudDown` | node-exporter ne répond plus ou nœud non Ready, 2 min | critical |
| `DisqueNoeudPresquePlein` | moins de 15 % libres sur `/` d'un nœud, 10 min | warning |
| `PodCrashLoop` | un conteneur en `CrashLoopBackOff`, 5 min | warning |
| `VolumePresquePlein` | un PVC à moins de 15 % libres, 10 min (EFS annonce une taille énorme : ne se déclenche qu'en local) | warning |
| `AppIndisponible` | aucune copie de l'app disponible ou lue par Prometheus, 2 min | critical |
| `AppDegradee` | moins de 3 copies, 5 min | warning |
| `AppBaseInjoignable` | `app_db_up = 0`, 2 min | critical |
| `AppErreurs5xx` | plus de 5 % de 5xx sur l'app (Traefik), 5 min | warning |

Routage : `AlertmanagerConfig discord` envoie les alertes `warning` et `critical` de tous les namespaces sur un
salon Discord (regroupées par alerte et namespace, rappel toutes les 4 h, message à la résolution). `Watchdog`
(sévérité `none`) n'y va pas. Une alerte `critical` masque la `warning` du même nom et du même namespace.

Le webhook du salon (Discord → Paramètres du salon → Intégrations → Webhooks) est scellé :

```bash
DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/... ./platform/monitoring/seal-secrets.sh
git add platform/monitoring/manifests
```

Sans ce secret, l'opérateur ignore la config Discord : Alertmanager tourne mais n'envoie rien.

Test :

```bash
./platform/monitoring/test-alert.sh            # « [WARNING] AlerteDeTest » sur Discord, puis [RÉSOLU] ~5 min après
kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093   # http://localhost:9093
```

## 7. Vérifier

```bash
kubectl -n argocd get application kube-prometheus-stack
kubectl -n monitoring get pods -o wide
kubectl -n monitoring get ds kube-prometheus-stack-prometheus-node-exporter   # DESIRED = READY = 3
```

Targets :

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090
# http://localhost:9090/targets, ou :
curl -s localhost:9090/api/v1/targets | jq -r '.data.activeTargets[] | "\(.health) \(.labels.job) \(.scrapeUrl)"' | sort
```

Toutes les lignes doivent commencer par `up`, dont les 3 replicas du job `kube-app` et Traefik.

Grafana :

```bash
curl -sk -u admin:<mot de passe> https://grafana.127.0.0.1.sslip.io/api/datasources | jq -r '.[].name'
# Alertmanager, Loki, Prometheus
curl -sk -u admin:<mot de passe> "https://grafana.127.0.0.1.sslip.io/api/search?type=dash-db" | jq -r '.[].title'
kubectl -n monitoring delete pod -l app.kubernetes.io/name=grafana   # puis relancer la commande : mêmes dashboards
./platform/monitoring/test-grafana-sso.sh                            # login de demo par Keycloak : rôle Viewer
```

Testé sur kind (3 nœuds, cluster recréé avec la nouvelle config) : 27 targets `up` (apiserver, kubelet x3,
node-exporter x3, kube-proxy x3, controller-manager, scheduler, etcd, coredns, kube-state-metrics, opérateur,
Prometheus, Alertmanager), volumes liés en `efs-sc`, aucun refus des ValidatingAdmissionPolicies. Config kubeadm
de prod validée avec `kubeadm config validate`. Grafana (#47) : 3 datasources et 30 dashboards en HTTPS par la
route `grafana`, requête Prometheus OK depuis Grafana (3 replicas de l'application), dashboards identiques après
suppression du pod. Métriques de l'application (#58) : job `kube-app` avec 3 targets `up`, `app_db_up` à 1,
target Traefik `up`, requêtes par code et latence p95 calculées après un peu de trafic. Alertes (#59) : 8 règles
chargées sans erreur, route Discord générée sans filtre de namespace, alerte de test reçue au format Discord par un
faux webhook dans le cluster (titre `[WARNING] AlerteDeTest`, résumé et description). SSO (#48), avec Keycloak et
dex sur kind : `test-grafana-sso.sh` passe (redirections, retour dans Grafana, `demo` en Viewer). Pas encore testé
sur AWS.

## 8. Dépannage

| Symptôme | Piste |
|---|---|
| target `kube-scheduler` / `kube-controller-manager` / `kube-etcd` / `kube-proxy` en `down`, `connection refused` | cluster créé avant ce réglage (§ 3) |
| Prometheus en `Pending` | volume `efs-sc` non lié : `kubectl -n monitoring describe pvc` |
| Application `OutOfSync` sur les CRDs | `ServerSideApply=true` retiré de l'Application (CRDs trop grosses pour `kubectl apply`) |
| dashboard absent de Grafana | ConfigMap sans le label `grafana_dashboard: "1"`, ou JSON invalide : `kubectl -n monitoring logs deploy/kube-prometheus-stack-grafana -c grafana-sc-dashboard` |
| Grafana : `Invalid username or password` avec le compte admin | secret `grafana-admin` changé après le premier démarrage : Grafana garde l'ancien mot de passe jusqu'à la recréation du pod |
| Grafana : `invalid_grant` ou erreur au retour de dex | `grafana-oauth` différent de `GRAFANA_CLIENT_SECRET` de dex |
| Grafana : `Unregistered redirect_uri` sur dex | `root_url` ne correspond pas au domaine de dex (`baseDomain`) |
| Grafana : connexion refusée après Keycloak | compte sans groupe `kube-*` (`role_attribute_strict`) |
| rien sur Discord | secret `alertmanager-discord` absent ou webhook supprimé : `kubectl -n monitoring logs deploy/kube-prometheus-stack-operator \| grep -i discord`, puis `kubectl -n monitoring logs alertmanager-kube-prometheus-stack-alertmanager-0` |
| un `ServiceMonitor` n'apparaît pas dans les targets | le Service n'a pas le port nommé dans le `ServiceMonitor`, ou les labels du `selector` ne correspondent pas |
