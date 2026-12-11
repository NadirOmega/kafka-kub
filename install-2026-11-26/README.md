# Déploiement Kafka OpenShift — procédure actuelle

Tous les scripts sont dans ce dossier. Le point d'entrée de déploiement est **install.sh** ; les cinq ConfigMaps sont versionnées dans les dossiers des composants, et non générées avec des variables Bash en dur.

| Script | Rôle |
|---|---|
| `init.sh` | Initialisation réentrante : Cluster ID KRaft, PVC, identité TLS mTLS, Secrets Kafbat, Routes et hostname |
| `install.sh` | Réconciliation à partir des 5 ConfigMaps et des manifests des workloads/Services. Nécessite `init.sh` au préalable |
| `soft-clean.sh` | Supprime Kafka StatefulSet, 4 Deployments, 7 Services et 5 ConfigMaps, **conserve PVC, Secrets, Routes et les données Kafka** |
| `force-clean.sh` | Supprime l'ensemble du POC y compris PVC, Secrets, certificats et Routes |
| `export-jks.sh` | Exporte les JKS clients, `ca.crt`, `client.crt` et `client.key` non chiffrée |

## Première installation

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/init.sh
bash install-2026-11-26/install.sh
```

La création des ConfigMaps se fait **pendant install**, une par composant :

- `kafka-broker/00-configmap.yaml` : Kafka broker/controller ;
- `kafka-connect/00-configmap.yaml` : Kafka Connect ;
- `schema-registry/00-configmap.yaml` : Schema Registry ;
- `kafka-rest/00-configmap.yaml` : REST Proxy ;
- `kafka-ui/00-configmap.yaml` : Kafbat UI.

Toutes les valeurs sont des chaînes adaptées à `envFrom.configMapRef`. Les valeurs sensibles restent dans les Secrets consommés par `env.valueFrom.secretKeyRef`.

Le script calcule un hash du fichier de ConfigMap rendu et l'inscrit dans le template Pod. Une nouvelle configuration provoque ainsi une mise à jour des Pods correspondants lors de l'installation. Les modifications de configuration Kafka portant sur son identité et ses paramètres KRaft doivent être traitées comme des migrations contrôlées.

## Rôle exact de init.sh

- Vérifie le namespace OpenShift courant et l'accès à la StorageClass `gp3`.
- Crée le Secret `kafka-poc-cluster-id` **seulement si absent** ; si le PVC Kafka existe sans ce Secret, l'initialisation est bloquée.
- Crée **si absent** le PVC `kafka-data-kafka-poc-0` (RWO, `gp3`, 10 GiB) ; ne le formate ni ne le remplace.
- Crée ou réutilise `kafbat-ui-auth`, sans changer le login/password.
- Crée ou réutilise `route/kafka-ui` (edge) et `route/kafka-poc-external` (passthrough). Le hostname Kafka est lu depuis la Route.
- Crée initialement une CA interne, le serveur PKCS12 avec SAN correspondant à la Route, ainsi que le client PKCS12. Stocke les éléments dans `kafka-poc-ca-signing`, `kafka-poc-external-tls` et `kafka-poc-client-tls`. Si l'identité existe, elle est préservée ; le script peut restaurer un certificat serveur manquant **uniquement avec la CA de signature existante**.
- Refuse les incohérences TLS au lieu de changer automatiquement la CA ou les certificats clients.

`init.sh` ne démarre pas Kafka et ne crée ni Services ni Deployments. L'installation peut être lancée dans un second temps.

## Installation et PVC

Le StatefulSet `kafka-broker/03-statefulset.yaml` référence toujours `volumeClaimTemplates.metadata.name=kafka-data` ; Kubernetes monte le PVC nommé `kafka-data-kafka-poc-0`. La politique de rétention est explicite :

```yaml
persistentVolumeClaimRetentionPolicy:
  whenDeleted: Retain
  whenScaled: Retain
```

L'installation redémarre Kafka sur le **même PVC** et avec le **même Cluster ID**. Les données, topics et messages sont conservés si le volume n'est pas corrompu ou supprimé. L'accès aux données après reprise dépend également de la cohérence des paramètres KRaft (node ID, log dirs, etc.). Les scripts refusent certains changements structurants sans migration explicite.

## Soft clean (sans perte de données)

```bash
oc project midlleware
bash install-2026-11-26/soft-clean.sh
# Entrer : CLEAN
bash install-2026-11-26/install.sh
```

`soft-clean.sh` prévient si `whenDeleted=Delete` et confirme que le PVC existe toujours à la fin. Les Routes conservent leurs hostnames, les Secrets restent valides et les ConfigMaps sont recréées à partir de Git à la prochaine installation. **Ne pas réexécuter init après un simple soft clean.**

## Force clean (destructif)

```bash
oc project midlleware
bash install-2026-11-26/force-clean.sh
# Entrer : FORCE-CLEAN midlleware
bash install-2026-11-26/init.sh
bash install-2026-11-26/install.sh
```

Cette opération détruit les topics/messages du POC, les identités TLS et le Cluster ID. Ne pas l'utiliser pour appliquer des changements de configuration ou réinstaller le logiciel. Les anciennes copies JKS exportées seront invalidées par une nouvelle CA.

## Export de certificats

```bash
bash install-2026-11-26/export-jks.sh
```

Le script exporte notamment `client-keystore.jks`, `truststore.jks`, `ca.crt`, `client.crt`, `client.key`, `passwords.txt` et `export-config.properties`. **`client.key` est une clé privée non chiffrée** : protections d'accès et interdiction de commit obligatoires.

## Prérequis et limites

ImageStreams Confluent `8.4.0-1-ubi9` et Kafbat `a0aaba3` déjà présents ; `gp3` disponible ; droits namespace et outils CLI `oc`, `openssl`, `python3`, `base64`, `sha256sum`, `sed`, `keytool` (facultatif dans init). Kafka reste un POC mono-broker/controller, listener interne PLAINTEXT, listener externe TLS/mTLS sur Route passthrough/SNI 443. **La nouvelle procédure doit être validée sur un cluster de test avant d'être appliquée à des données importantes.**

## Garde-fous images et TLS (audit du 2 décembre 2026)

- **Images :** `install.sh` lit désormais la référence souhaitée depuis le `image:` du YAML Git de chaque composant, **et non depuis le workload déjà déployé**. Modifier un tag ou un digest dans le manifest puis relancer `install.sh` applique ce changement.
- **Kafka mono-broker :** lorsque l'image déclarée pour `sts/kafka-poc` diffère de celle actuellement déployée, une confirmation `UPDATE-KAFKA-IMAGE` est requise. En CI non interactive, utiliser `CONFIRM_KAFKA_IMAGE_UPDATE=YES` uniquement après validation de la montée de version et de la sauvegarde. Aucun changement de version n'est effectué par simple découverte d'un nouveau tag ImageStream.
- **Identités TLS :** `init.sh` vérifie, **avant toute modification**, si `sts/kafka-poc` ou `pvc/kafka-data-kafka-poc-0` existe. Si oui, tout Secret manquant parmi `kafka-poc-cluster-id`, `kafka-poc-external-tls` et `kafka-poc-client-tls` provoque un arrêt, sans création d'une nouvelle CA. Il n'interroge plus `KAFKA_LISTENERS` dans les variables du Pod (cette configuration appartient à `kafka-config`).
- **Première initialisation :** `init.sh` crée le PVC **après** avoir préparé et vérifié la configuration TLS. En cas d'interruption avant la création du PVC, il peut reprendre les étapes manquantes sans réinitialiser un volume existant.

La protection TLS est volontairement stricte : si un ancien PVC existe mais que des Secrets TLS manquent, il faut restaurer les identités d'origine depuis une sauvegarde ou effectuer une remise à zéro **explicitement destructrice** du POC. Les images Confluent en version/tag mutable doivent être figées par digest dans Git pour garantir une reproductibilité stricte.
