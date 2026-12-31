# T-CLO-901 — KUBE (groupe 12)

Cluster Kubernetes 3 nœuds, déployé en GitOps, tout en HTTPS et OIDC.
Documentation détaillée : [`docs/`](docs/README.md).
Architecture : [Miro](https://miro.com/app/board/uXjVHigyph8=/) — suivi : [GitHub Project](https://github.com/users/KillianBelet/projects/10).

| Nœud | Rôle | IP privée (prod) |
|---|---|---|
| kube-1 | control plane + worker, porte d'entrée (Traefik) | 10.0.0.235 |
| kube-2 | worker | 10.0.0.113 |
| kube-3 | worker | 10.0.0.115 |

## Arborescence du dépôt

- `ansible/` : playbooks de provisioning (local kind + prod AWS kubeadm)
- `bootstrap/` : manifests d'amorçage du cluster (namespaces, CRDs de base...)
- `platform/<composant>/` : un dossier par composant d'infra (traefik, cert-manager, argocd, sealed-secrets, monitoring, logging...)
- `apps/` : définitions ArgoCD Application pointant vers le repo applicatif
- `docs/` : documentation détaillée (infra AWS, Ansible, environnement local)

## Deux environnements, mêmes manifests

| | Local (kind) | Prod (AWS) |
|---|---|---|
| Cluster | kind, 3 nœuds Docker | 3 VM, kubeadm |
| CNI | Calico | Calico |
| Nœuds | label `kube12/node=kube-1/2/3` | label `kube12/node=kube-1/2/3` |
| Entrée | 127.0.0.1:80/443 → NodePorts 30080/30443 | kube-1:80/443 → Traefik (hostPort) |
| Certificats | aucun (Let's Encrypt ne joint pas 127.0.0.1) | Let's Encrypt via cert-manager ([docs](docs/cert-manager.md)) |
| Domaines | `*.127.0.0.1.sslip.io` | `*.<IP publique>.sslip.io` |
| StorageClass `efs-sc` | local-path (pas de RWX) | Amazon EFS |

**On développe tout en local.** La prod AWS n'est allumée que pour l'intégration et la démo.

Règles pour que tout marche dans les deux environnements :
- placer un pod sur un nœud avec le label `kube12/node` (jamais le nom du nœud) ;
- les volumes persistants utilisent la StorageClass `efs-sc` ;
- les Ingress utilisent un domaine construit sur une variable (`127.0.0.1.sslip.io` en local).

## Services exposés

Tous en HTTPS via le chart [`platform/ingress`](platform/ingress) : `<service>.<domaine>`, avec
`<domaine>` = `<IP publique de kube-1>.sslip.io` en prod, `127.0.0.1.sslip.io` en local
([docs/ingress.md](docs/ingress.md)).

| Service | Hostname | Ticket |
|---|---|---|
| application | `app.<domaine>` | #55 |
| ArgoCD | `argocd.<domaine>` | #35 |
| Grafana | `grafana.<domaine>` | #47 |
| Headlamp | `headlamp.<domaine>` | #50 |
| dex | `dex.<domaine>` | #41 |
| Keycloak | `keycloak.<domaine>` | #39 |

## Prérequis

- **Windows** : WSL2 + Ubuntu, et Docker Desktop avec
  *Settings → Resources → WSL integration → Ubuntu* activé.
  Dans Ubuntu : `sudo apt install -y ansible`.
- **macOS** : Docker Desktop, `brew install ansible`.
- **Linux** : Docker et `ansible`.
- Environ 8 Go de RAM disponibles pour Docker si toute la stack tourne.

kind, kubectl et helm sont installés par le playbook, aux mêmes versions pour tout le monde,
dans `~/.local/bin`. Ajouter à son `~/.bashrc` / `~/.zshrc` :

```bash
export PATH="$HOME/.local/bin:$PATH"
```

## Environnement local

```bash
cd ansible
ansible-playbook local.yml        # crée le cluster kind-kube-12 (≈ 2-3 min)
kubectl get nodes -L kube12/node  # 3 nœuds Ready, labels kube-1/2/3
ansible-playbook local-down.yml   # supprime le cluster
```

Les versions (Kubernetes 1.36, Calico, kind, kubectl, helm) sont figées dans
`ansible/local.yml` et `ansible/inventory/group_vars/all/cluster.yml` : ne pas les changer sans prévenir l'équipe.

## Prod (AWS) : accès aux nœuds

Créer, éteindre ou détruire l'infrastructure AWS (VPC, 3 VM, EFS…) : voir
[`docs/infra-aws.md`](docs/infra-aws.md). Ensuite :

L'inventaire `ansible/inventory/` est fixe : groupes `control_plane` (kube-1) et `workers`
(kube-2, kube-3). Les IP privées viennent de `cluster.yml` ; la seule valeur qui change est
l'IP publique de kube-1, à mettre dans `inventory/group_vars/all/aws_outputs.yml`
(ignoré par git, voir `aws_outputs.yml.example`). Les workers sont joints en rebond par kube-1.

```bash
cd ansible
cp inventory/group_vars/all/aws_outputs.yml.example inventory/group_vars/all/aws_outputs.yml
# y mettre l'IP publique de kube-1, puis :
ansible -i inventory all -m ping                                  # clé ~/.ssh/kube-12
ansible -i inventory all -m ping -e ssh_key_path=~/.ssh/id_ed25519  # ou sa propre clé
```

Installer le cluster (kubeadm, containerd, Calico), rejouable sans risque :

```bash
ansible-galaxy collection install -r requirements.yml
ansible-playbook -i inventory site.yml
export KUBECONFIG=~/.kube-12/kubeconfig-aws   # récupéré par le playbook
kubectl get nodes -L kube12/node
```

> **Windows : repo cloné sous `C:\…` et utilisé depuis WSL (`/mnt/c/…`)** — Ansible ignore
> `ansible.cfg` dans ce cas (dossier « world writable »). Ça n'empêche pas `local.yml` de
> fonctionner. Pour corriger : cloner le repo dans le home Linux (`~/`), ou
> `printf '[automount]\noptions = "metadata,umask=22,fmask=11"\n' | sudo tee -a /etc/wsl.conf`
> puis `wsl --shutdown` dans PowerShell.

**Accès personnel (OIDC, #44)** : une fois dex et l'OIDC de l'apiserver en place, chacun utilise son compte
Keycloak au lieu du kubeconfig admin. Voir [`docs/kubectl-oidc.md`](docs/kubectl-oidc.md). Les droits
dépendent du groupe Keycloak (`kube-admins`, `kube-devs`, `kube-viewers`) : [`docs/rbac.md`](docs/rbac.md).

```bash
ansible-playbook -i inventory kubectl-oidc.yml   # installe kubelogin, écrit ~/.kube-12/kubeconfig-oidc
export KUBECONFIG=~/.kube-12/kubeconfig-oidc
kubectl auth whoami                                 # <login>@kube12.local + groupes Keycloak
```

## Restaurer la base de données

La base MySQL de l'application est sauvegardée chaque nuit sur EFS (#56). Pour revenir à une sauvegarde :

```bash
./platform/mysql/restore.sh            # liste les dumps
./platform/mysql/restore.sh latest     # restaure le plus récent, après confirmation
./platform/mysql/test-restore.sh       # test complet : sauvegarde, modification, restauration
```

Avant de restaurer, le script sauvegarde l'état actuel. Couper l'application pendant la restauration, copier un dump
hors du cluster : [docs/database.md](docs/database.md) § 10.
