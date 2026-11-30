# Kafka OpenShift — installation avec UN seul script

**Point d'entrée unique : `install-2026-11-26/install.sh`**. Ce fichier contient **tous les manifests Kubernetes en interne** et la logique TLS : il ne fait aucun `source`, n'appelle aucun autre `.sh` et ne charge aucun YAML du dépôt pendant l'exécution.

Depuis la racine du dépôt :

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/install.sh
```

Le script installe dans **le namespace actif retourné par `oc project -q`**, y compris `midlleware`. Il peut aussi être utilisé dans un nouveau namespace si le ServiceAccount a le droit de récupérer les images déjà présentes dans le registre OpenShift, notamment dans le namespace source `midlleware`.

## Ce qu'il installe

- **Kafka KRaft** : 1 StatefulSet/1 Pod broker + controller, PVC gp3 10 GiB, Services bootstrap `9092` et headless ;
- **Schema Registry** : Deployment et Service `8081` ;
- **Kafka Connect** : Deployment et Service `8083` ;
- **REST Proxy** : Deployment et Service `8082` ;
- **Kafbat UI** : Deployment et Service `8080`, Secret de login `kafbat-ui-auth`, Route HTTPS `edge :443` ;
- **Kafka natif externe** : Service `kafka-poc-external:9094`, Route `passthrough` (SNI) `:443`, listener SSL avec **mTLS** (aucun REST Proxy sur ce trajet).

Les probes `startupProbe` et `readinessProbe` des manifests sont TCP, avec un seuil tolérant. Un test applicatif complet reste nécessaire après installation.

## Réinstallation et TLS

- Les Routes, les Services et les Secrets existants sont **réutilisés**, sans recréer les hostnames.
- Le PVC et l'identité KRaft sont **conservés**. Le Cluster ID n'est généré qu'en l'absence de Secret et de PVC Kafka.
- Le Secret Kafbat est créé seulement s'il manque.
- Les certificats serveur/client sont générés seulement à la **première** création du Secret serveur, avec `CERT_DAYS=365` par défaut (POC, pas PKI de production). Ils restent dans les Secrets OpenShift `kafka-poc-external-tls` et `kafka-poc-client-tls`. Si `keytool` est installé, les JKS clients sont également stockés.
- Le Secret sensible `kafka-poc-ca-signing` contient la clé privée de la CA pour des opérations d'émission futures explicitement contrôlées ; restreindre fortement ses droits d'accès.
- Si le certificat serveur est expiré ou ne correspond plus au hostname, l'installation s'arrête pour éviter une rotation implicite.
- Si le Secret serveur existe déjà mais pas le Secret client, l'installation ne peut pas retrouver une clé privée client perdue : elle signale le problème ; les anciens certificats clients peuvent être importés avec `persist-client-tls.sh`.
- Un Deployment existant est conservé sans rollout par défaut. Pour réappliquer les manifests des Deployments en sachant que cela peut les redémarrer : `RECONCILE=1 bash install-2026-11-26/install.sh`. Le StatefulSet Kafka existant et ses données ne sont jamais réinitialisés automatiquement.

## Nettoyage séparé, également autonome

```bash
oc project midlleware
bash install-2026-11-26/clean.sh
bash install-2026-11-26/install.sh
```

`clean.sh` efface uniquement le StatefulSet Kafka et les quatre Deployments. Il **ne supprime pas** Routes, Services, PVC, Secrets, certificats, mots de passe et images. Pendant le clean, les Routes sont conservées mais leurs backends sont indisponibles.

## Prérequis / limites

Ce script n'installe pas OpenShift, ne crée pas le namespace ni la StorageClass, et **ne télécharge pas les images** : Kafka et composants doivent déjà être accessibles dans le registre interne (ImageStreamTags Confluent `8.4.0-1-ubi9` et Kafbat `a0aaba3`). Requiert `oc`, `openssl`, `python3`, `sed`, `base64`; `keytool` optionnel pour JKS. Les autorisations namespace et d'image-pull doivent être accordées.

Installation POC mono-broker, non HA, listener interne PLAINTEXT, authentification client par certificat sur le listener externe ; ne pas utiliser comme configuration de production sans revue sécurité/PKI. Les certificats dans les Secrets ne constituent pas une sauvegarde indépendante du cluster : sauvegarder ces identités en lieu sûr. **Le script a été versionné et revu statiquement, mais pas exécuté intégralement sur un cluster vierge après cette refonte.**
