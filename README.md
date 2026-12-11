# Kafka OpenShift — POC Confluent (KRaft)

## Déploiement actuel

**Source de vérité : les manifests YAML des composants.** Chaque composant possède sa propre `00-configmap.yaml` et son Deployment ou StatefulSet référence cette ConfigMap par `envFrom`. Les Secrets restent séparés.

| Script | Responsabilité | Ressources conservées |
|---|---|---|
| `install-2026-11-26/init.sh` | Initialise ou vérifie Cluster ID, PVC, identité TLS serveur/client, CA, login Kafbat et Routes | Réutilise les ressources existantes |
| `install-2026-11-26/install.sh` | Applique les cinq ConfigMaps et installe Kafka, Connect, Schema Registry, REST Proxy, Kafbat et les Services | Ne modifie jamais les identités TLS et le Cluster ID |
| `install-2026-11-26/soft-clean.sh` | Supprime StatefulSet, quatre Deployments, sept Services et cinq ConfigMaps | **Conserve PVC, topics/messages, Secrets et Routes** |
| `install-2026-11-26/force-clean.sh` | Efface le POC, y compris les Secrets, les Routes et les PVC | Conserve namespace et images |
| `install-2026-11-26/export-jks.sh` | Exporte les JKS et les fichiers PEM `ca.crt`, `client.crt`, `client.key` | Lecture seule |

### Première installation

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/init.sh
bash install-2026-11-26/install.sh
```

`init.sh` crée un PVC `kafka-data-kafka-poc-0` de 10 GiB sur `gp3` s'il n'existe pas. Le StatefulSet `kafka-poc` monte toujours **ce même PVC**. Le Cluster ID KRaft est conservé dans `secret/kafka-poc-cluster-id` ; le Secret n'est jamais recréé lorsque le PVC existe.

### Soft clean puis réinstallation sans perte de données

```bash
oc project midlleware
bash install-2026-11-26/soft-clean.sh
bash install-2026-11-26/install.sh
```

`soft-clean.sh` interdit une politique StatefulSet `whenDeleted: Delete` et vérifie que le PVC existe toujours après le nettoyage. La définition StatefulSet inclut `whenDeleted: Retain` et `whenScaled: Retain`. Ni les Routes, ni le Cluster ID, ni les certificats ne sont supprimés. `install.sh` réapplique les ConfigMaps depuis Git ; un hash de configuration dans l'annotation du template Pod permet un redémarrage uniquement lorsque la configuration change. **Modifier une ConfigMap requiert donc de relancer `install.sh`.**

### Remise à zéro définitive

```bash
oc project midlleware
bash install-2026-11-26/force-clean.sh
# Entrer : FORCE-CLEAN midlleware
bash install-2026-11-26/init.sh
bash install-2026-11-26/install.sh
```

**Destructif :** supprime également le PVC des plugins Kafka Connect et ses JAR, les topics/messages Kafka, l'identité KRaft, les certificats TLS et les credentials Kafbat. Réexporter les JKS et PEM après cette opération. La suppression du PVC ne garantit pas la purge du volume physique si la politique de rétention du stockage est différente.

## Configuration par composant

| Composant | ConfigMap | Manifest workload |
|---|---|---|
| Kafka | `kafka-broker/00-configmap.yaml` (`kafka-config`) | `kafka-broker/03-statefulset.yaml` |
| Kafka Connect | `kafka-connect/00-configmap.yaml` | `kafka-connect/02-deployment.yaml` |
| Schema Registry | `schema-registry/00-configmap.yaml` | `schema-registry/02-deployment.yaml` |
| Kafka REST Proxy | `kafka-rest/00-configmap.yaml` | `kafka-rest/02-deployment.yaml` |
| Kafbat UI | `kafka-ui/00-configmap.yaml` | `kafka-ui/02-deployment.yaml` |

Les paramètres `KAFKA_NODE_ID`, `KAFKA_PROCESS_ROLES`, `KAFKA_LOG_DIRS`, les noms de topics internes Kafka Connect et leurs paramètres de réplication sont sensibles à la continuité d'un cluster existant. Ne pas les modifier sans procédure de migration et sauvegarde. `install.sh` vérifie certains invariants Kafka avant la réconciliation. Aucun secret privé n'est stocké dans les ConfigMaps.

## Version 1.0 historique

L'état précédent au commit `8dd497cb45c44b4034bea7fa260b4813afa528be` est sauvegardé sur la branche [release-1.0-snapshot](https://github.com/NadirOmega/kafka-kub/tree/release-1.0-snapshot). La création du **tag Git `1.0`** n'est pas prise en charge par la connexion GitHub utilisée ici. Pour créer le véritable tag sur cet état sauvegardé :

```bash
git fetch origin
git tag -a 1.0 8dd497cb45c44b4034bea7fa260b4813afa528be -m "Kafka POC version 1.0"
git push origin refs/tags/1.0
```

Vérifier préalablement que le tag `1.0` n'existe pas déjà. Les anciens helpers `bootstrap/`, `install-kafka.sh` et scripts de préparation TLS ont été retirés de `main` ; ils restent dans la sauvegarde.

## Prérequis et limites

OpenShift `oc` (droits namespace), `gp3` et images Confluent UBI `8.4.0-1-ubi9` + Kafbat `a0aaba3` disponibles dans le registre ; outils `openssl`, `python3`, `base64`, `sed`, `sha256sum`, `keytool` (pour JKS). Kafka mono-broker/controller, listener interne PLAINTEXT, listener externe TLS/mTLS sur Route passthrough/SNI 443, Kafbat HTTPS via Route edge. **Ce refactoring n'a pas encore été exécuté de bout en bout sur ton cluster.**

Voir [install-2026-11-26/README.md](install-2026-11-26/README.md) et [kafka-broker/README.md](kafka-broker/README.md).

## Garde-fous images et TLS (audit du 2 décembre 2026)

- **Images :** `install.sh` lit désormais la référence souhaitée depuis le `image:` du YAML Git de chaque composant, **et non depuis le workload déjà déployé**. Modifier un tag ou un digest dans le manifest puis relancer `install.sh` applique ce changement.
- **Kafka mono-broker :** lorsque l'image déclarée pour `sts/kafka-poc` diffère de celle actuellement déployée, une confirmation `UPDATE-KAFKA-IMAGE` est requise. En CI non interactive, utiliser `CONFIRM_KAFKA_IMAGE_UPDATE=YES` uniquement après validation de la montée de version et de la sauvegarde. Aucun changement de version n'est effectué par simple découverte d'un nouveau tag ImageStream.
- **Identités TLS :** `init.sh` vérifie, **avant toute modification**, si `sts/kafka-poc` ou `pvc/kafka-data-kafka-poc-0` existe. Si oui, tout Secret manquant parmi `kafka-poc-cluster-id`, `kafka-poc-external-tls` et `kafka-poc-client-tls` provoque un arrêt, sans création d'une nouvelle CA. Il n'interroge plus `KAFKA_LISTENERS` dans les variables du Pod (cette configuration appartient à `kafka-config`).
- **Première initialisation :** `init.sh` crée le PVC **après** avoir préparé et vérifié la configuration TLS. En cas d'interruption avant la création du PVC, il peut reprendre les étapes manquantes sans réinitialiser un volume existant.

La protection TLS est volontairement stricte : si un ancien PVC existe mais que des Secrets TLS manquent, il faut restaurer les identités d'origine depuis une sauvegarde ou effectuer une remise à zéro **explicitement destructrice** du POC. Les images Confluent en version/tag mutable doivent être figées par digest dans Git pour garantir une reproductibilité stricte.

## Plugins Kafka Connect persistants

`install.sh` crée le PVC `kafka-connect-plugins` (gp3, 5 GiB, RWO). Le Deployment monte `/opt/kafka/plugins` et la ConfigMap ajoute ce chemin à `CONNECT_PLUGIN_PATH`. Le soft-clean conserve ce PVC, le force-clean le supprime. Voir [Kafka Connect](kafka-connect/README.md) pour le transfert des JAR sans tar et le redémarrage ciblé.

## CI/CD

Voir [CI/CD GitLab](ci-cd/README.md). Pour un déploiement local ciblé, utiliser `bash install-2026-11-26/install.sh kafka` (ou `schema-registry`, `kafka-connect`, `kafka-rest`, `kafbat`). Sans argument, installation globale. Le mode `dry-run` ne persiste aucune ressource.
