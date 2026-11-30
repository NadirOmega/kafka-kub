# Déploiement Kafka OpenShift — scripts idempotents (POC)

Namespace **`midlleware`**. Déploiement natif Kubernetes **sans Operator**, avec 1 broker/controller KRaft, 4 Deployments middleware, 7 Services et 2 Routes.

**Attention : cette documentation concerne un POC, pas une architecture de production HA.** Les scripts d'installation sont versionnés, mais leur exécution intégrale sur un nouveau namespace n'a pas encore été testée en direct à l'issue de cette refonte.

## Installation simple, y compris les Routes

Depuis la racine de `kafka-kub` dans Dev Spaces :

```bash
git pull --ff-only
oc project midlleware
bash bootstrap/install-all.sh
bash bootstrap/90-tests.sh
```

`install-all.sh` enchaîne : prérequis, images, Kafka, Schema Registry, Kafka Connect, REST Proxy, Kafbat UI, **Route HTTPS Kafbat**, **Route TLS passthrough Kafka natif 443**.

Si les fichiers clients mTLS d'origine sont encore présents localement :

```bash
TEST_EXTERNAL=1 bash bootstrap/90-tests.sh
```

Le test TLS crée un Job client éphémère. Le test standard crée des topics et sujets de test ; il ne supprime pas les données applicatives.

## Nettoyage / réinstallation en conservant les données et le TLS

```bash
bash bootstrap/clean.sh
bash bootstrap/install-all.sh
bash bootstrap/90-tests.sh
```

`clean.sh` demande de taper `CLEAN`. En exécution non interactive, utiliser `CONFIRM_CLEAN=YES bash bootstrap/clean.sh` après validation.

**Ce nettoyage supprime uniquement** le StatefulSet Kafka, les quatre Deployments et le Job de test désigné s'il subsiste. Il **conserve** les 2 Routes, les 7 Services, tous les Secrets, les mots de passe, les images, les PVC et données Kafka, ainsi que les certificats locaux. Il refuse de supprimer un StatefulSet configuré avec `persistentVolumeClaimRetentionPolicy.whenDeleted=Delete`.

Pendant le nettoyage, les Routes demeurent mais leurs backends sont indisponibles. L'installation suivante réutilise le hostname attribué à ces Routes.

## Comportement des scripts existants

- Ressource déjà installée : **REUSE**, aucun redémarrage par défaut.
- Service existant ou Route existante : conservé, y compris son hostname.
- Images déjà présentes dans le registre OpenShift : pas de nouveau téléchargement ; `FORCE_IMAGES=1` pour forcer le miroir.
- Deployment existant : pas de rollout par défaut ; `RECONCILE=1 bash bootstrap/install-all.sh` pour appliquer explicitement les changements des manifests complets (prévoir redémarrages).
- StatefulSet Kafka présent : préservé. Avec `RECONCILE=1`, seul le StatefulSet **TLS** sera reconfiguré si la partie TLS est active ; ne jamais remplacer automatiquement le cluster KRaft ou son PVC.
- `kafka-poc-cluster-id` : généré seulement sur un tout nouveau PVC ; **jamais** régénéré s'il existe déjà.
- `kafbat-ui-auth` : créé une seule fois, puis réutilisé.
- `kafka-poc-external-tls` : créé une seule fois, puis réutilisé. Si le Secret persiste et que les fichiers locaux n'existent plus, le broker peut être remis en service à partir du Secret OpenShift. Pour tester avec un client mTLS, garder également `kafka-external/generated/client.p12`, `ca.crt` et `client.properties` dans un stockage sûr.

## Cycle de vie des certificats

Le POC actuel génère une CA et des certificats auto-signés **valides 30 jours**. Le nettoyage/re-déploiement **ne les renouvelle pas**. Un certificat peut être réutilisé lors d'autant de réinstallations que souhaité **tant qu'il n'a pas expiré et que le hostname de la Route reste identique**.

`70-external-tls.sh` lit le certificat serveur depuis le Secret existant, vérifie le SAN/hostname et la date d'expiration. Si le certificat est expiré, il échoue explicitement : prévoir une **rotation TLS contrôlée**. Il serait incorrect de présenter une paire de certificats à durée limitée comme éternelle.

**Ne jamais lancer `kafka-external/prepare.sh` sur un ensemble de certificats actifs pour les écraser.** Ne jamais pousser `generated/` sur Git. Un nouveau client externe a besoin d'une identité cliente mTLS compatible.

## Probes

Les manifests utilisent des probes `startupProbe` et `readinessProbe` **TCP** sur le port de chaque conteneur (Kafka 9092, Registry 8081, Connect 8083, REST 8082, Kafbat 8080). Elles ne dépendent pas de chemins HTTP éventuellement protégés par l'authentification, et laissent jusqu'à ~10 minutes au démarrage avant échec de la startup probe.

Un port TCP ouvert **n'est pas une preuve de bonne santé fonctionnelle** ; `90-tests.sh` réalise séparément les vérifications des APIs et Producer/Consumer. Avec `LOGIN_FORM`, le test Kafbat accepte les réponses HTTP 200, 30x, 401 ou 403 sans interpréter une authentification exigée comme une panne.

## Fichiers et responsabilités

| Script | Rôle |
|---|---|
| `00-preflight.sh` | vérification du namespace/droits, de gp3 et du PVC/Cluster ID |
| `10-images.sh` | images Confluent UBI 9 et Kafbat, réutilisation des tags disponibles |
| `20-kafka.sh` | StatefulSet Kafka, Services headless/bootstrap, Cluster ID et PVC |
| `30-schema-registry.sh` | Registry interne :8081 |
| `40-connect.sh` | Kafka Connect distributed :8083 |
| `50-rest-proxy.sh` | REST Proxy :8082 |
| `60-kafbat.sh` | Kafbat UI :8080 + credentials persistants |
| `65-kafbat-route.sh` | Route HTTPS edge UI :443 |
| `70-external-tls.sh` | Service Kafka 9094 + Route passthrough 443 + TLS Secret existant/initial |
| `90-tests.sh` | Kafka, Registry, Connect, REST, Kafbat, TLS en option |
| `clean.sh` | nettoyage des workloads uniquement |
| `install-all.sh` | orchestration des 9 étapes d'installation |

## Points de vigilance

- Namespace **`midlleware`** codé dans les manifests ; pas un installeur portable multi-namespace sans adaptation.
- `poc/02-cluster-id-secret.yaml` contient l'ancien ID du POC : ne pas appliquer tout `poc/` sur un PVC neuf.
- Listener interne Kafka 9092 : `PLAINTEXT`. Listener externe : `SSL` + authentification client **mTLS obligatoire** via TLS passthrough/SNI.
- Les Routes ne sont pas un proxy HTTP vers Kafka ; le client doit utiliser son protocole Kafka natif via TLS sur :443.
- Kafbat : UI non-UBI (exception POC), login à vérifier avant exposition réseau.
- Les clients testés sur la Route l'ont été **depuis OpenShift** ; l'accès depuis un PC externe reste distinct.
- Pas de plugins Connect métier, HA Kafka, rotation de certificats ou CI complète de production.

Voir [le handoff d'architecture](../HANDOFF.md) et [la configuration Kafka externe](../kafka-external/README.md).
