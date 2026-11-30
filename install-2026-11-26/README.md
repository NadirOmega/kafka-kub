# Kafka OpenShift — installation avec UN seul script

**Point d'entrée unique : `install-2026-11-26/install.sh`**. Ce fichier contient **tous les manifests Kubernetes en interne** et la logique TLS : il ne fait aucun `source`, n'appelle aucun autre `.sh` et ne charge aucun YAML du dépôt pendant l'exécution.

Depuis la racine du dépôt :

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/install.sh
```

Le script installe dans **le namespace actif retourné par `oc project -q`**, y compris `midlleware`. Il peut aussi être utilisé dans un nouveau namespace si le ServiceAccount a le droit de récupérer les images déjà présentes dans le registre OpenShift, notamment dans le namespace source `midlleware`.

## Correction Kafka Connect (port 8083)

La configuration intégrée de Kafka Connect a été revue : `CONNECT_LISTENERS=http://0.0.0.0:8083`, `startupProbe` TCP retardée de 30 secondes, `readinessProbe` HTTP `GET /connectors`. Le script unique **réconcilie Kafka Connect à chaque installation**, même si le Deployment existe, pour appliquer ce correctif. Les autres Deployments et le StatefulSet existants restent conservés par défaut.

Une erreur temporaire de connexion refusée sur la startup probe peut être normale tant que l'API REST ne s'est pas ouverte. Si l'erreur persiste après le délai de démarrage, le script affiche les logs Kafka Connect et échoue au lieu de déclarer l'installation réussie. Vérifier les logs :

```bash
oc logs -n midlleware deployment/kafka-connect --tail=100
oc get pods -n midlleware -l app=kafka-connect -o wide
```

Le message historique `STOP: source namespace protected` a été retiré de `common.sh`. Les anciens `install-all.sh` / `install-external.sh` du dossier daté ne contiennent plus de logique de déploiement et redirigent vers l'unique `install.sh`. **Ne pas utiliser les anciens scripts `bootstrap/`.**

**Réinstallation Kafbat :** si `secret/kafbat-ui-auth` existe déjà, `install.sh` le réutilise et vérifie simplement la présence de ses clés `username` et `password`. Il ne tente pas de le recréer et ne change jamais le mot de passe existant. L'absence réelle du Secret déclenche uniquement sa création initiale.

## Ce qu'il installe

- **Kafka KRaft** : 1 StatefulSet/1 Pod broker + controller, PVC gp3 10 GiB, Services bootstrap `9092` et headless ;
- **Schema Registry** : Deployment et Service `8081` ;
- **Kafka Connect** : Deployment et Service `8083` ;
- **REST Proxy** : Deployment et Service `8082` ;
- **Kafbat UI** : Deployment et Service `8080`, Secret de login `kafbat-ui-auth`, Route HTTPS `edge :443` ;
- **Kafka natif externe** : Service `kafka-poc-external:9094`, Route `passthrough` (SNI) `:443`, listener SSL avec **mTLS** (aucun REST Proxy sur ce trajet).

Les probes `startupProbe` et `readinessProbe` des manifests sont TCP, avec un seuil tolérant. Un test applicatif complet reste nécessaire après installation.

### Récupération du Secret serveur TLS manquant (CA déjà présente)

Si le Secret `kafka-poc-external-tls` a disparu alors que `kafka-poc-ca-signing` et éventuellement `kafka-poc-client-tls` existent encore, **le script unique** lit le certificat et la clé privée de la CA depuis le Secret de signature, vérifie leur concordance, compare la CA du client existant et réémet **uniquement un certificat serveur** pour le même hostname de Route. Le Secret client n'est pas modifié, les JKS clients restent valides, la Route est conservée.

Si le Secret de signature a disparu, les certificats clients seuls ne permettent pas de recréer un certificat serveur signé par l'ancienne CA. Le script s'arrête plutôt que d'effectuer une rotation implicite. Vérifier les noms de Secrets (sans afficher les clés) :

```bash
oc project midlleware
oc get secrets -n midlleware | grep kafka-poc
oc get sts kafka-poc -n midlleware -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="KAFKA_LISTENERS")].value}{"\n"}'
```

Restaurer le Secret de signature ou le Secret serveur d'origine depuis la sauvegarde. Sans cette clé, un remplacement complet de l'identité TLS nécessite une **rotation explicite** de la CA et des certificats clients, et de réexporter les JKS.

### Reprise après installation interrompue (Route Kafka déjà créée)

Si `route/kafka-poc-external` existe mais que `secret/kafka-poc-external-tls` n'existe pas encore, le script réutilise la Route et son hostname, puis génère le TLS initial **uniquement si** aucun ancien Secret client, aucune clé CA de signature et aucun listener Kafka `EXTERNAL` ne signalent une identité TLS antérieure. Ainsi, `clean.sh` (qui préserve les Routes) ne bloque plus la première génération des certificats.

S'il reste des éléments d'une ancienne identité TLS, le script arrête l'installation plutôt que de créer un certificat incompatible. Il faut alors restaurer le Secret serveur original, ou réaliser une rotation explicite contrôlée.

## Réinstallation et TLS

- Les Routes, les Services et les Secrets existants sont **réutilisés**, sans recréer les hostnames.
- Le PVC et l'identité KRaft sont **conservés**. Le Cluster ID n'est généré qu'en l'absence de Secret et de PVC Kafka.
- Le Secret Kafbat est créé seulement s'il manque.
- Les certificats serveur/client sont générés seulement à la **première** création du Secret serveur, avec `CERT_DAYS=365` par défaut (POC, pas PKI de production). Ils restent dans les Secrets OpenShift `kafka-poc-external-tls` et `kafka-poc-client-tls`. Si `keytool` est installé, les JKS clients sont également stockés.
- Le Secret sensible `kafka-poc-ca-signing` contient la clé privée de la CA pour des opérations d'émission futures explicitement contrôlées ; restreindre fortement ses droits d'accès.
- Si le certificat serveur est expiré ou ne correspond plus au hostname, l'installation s'arrête pour éviter une rotation implicite.
- Si le Secret serveur existe déjà mais pas le Secret client, l'installation ne peut pas retrouver une clé privée client perdue : elle signale le problème ; les anciens certificats clients peuvent être importés avec `persist-client-tls.sh`.
- Un Deployment existant est conservé sans rollout par défaut. Pour réappliquer les manifests des Deployments en sachant que cela peut les redémarrer : `RECONCILE=1 bash install-2026-11-26/install.sh`. Le StatefulSet Kafka existant et ses données ne sont jamais réinitialisés automatiquement.

## Export JKS physiques pour MuleSoft / Java

La génération initiale conserve l'identité mTLS dans le Secret OpenShift `kafka-poc-client-tls`.
Pour exporter des **fichiers physiques** depuis n'importe quelle session Dev Spaces :

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/export-jks.sh
```

Le script `export-jks.sh` est **autonome** et nécessite seulement `oc`, `base64`, `keytool` et les utilitaires shell standard. Il extrait, sans recréer de certificats, les fichiers :

- `client-keystore.jks` : certificat et clé privée client mTLS (keystore) ;
- `truststore.jks` : certificat CA de confiance ;
- `export-config.properties` : **configuration complète du client Kafka externe**, comprenant `bootstrap.servers=<hostname Route Kafka>:443`, SSL/mTLS, les deux JKS et les mots de passe ;
- `connection-info.txt` : adresse de connexion externe, protocole, noms des JKS et prérequis DNS/TCP 443 ;
- `client-jks.properties` : copie de la configuration pour compatibilité avec les usages existants ;
- `passwords.txt` : mots de passe client keystore, clé privée et truststore ;
- `ca.crt` : certificat CA public.

Si le Secret ne contient que `client.p12` et `ca.crt` (installation historique), le script convertit ces fichiers en JKS via `keytool`. La sortie est créée dans un **nouveau dossier `kafka-jks-<namespace>-XXXXXXXX`** avec permissions privées (`0700` pour le dossier, `0600` pour les fichiers). Aucun mot de passe n'est affiché dans le terminal. Les fichiers peuvent ensuite être téléchargés depuis Dev Spaces vers le poste cible par un canal autorisé.

Le script récupère automatiquement le hostname de **`route/kafka-poc-external`** (TLS passthrough), vérifie son type, et l'écrit dans `bootstrap.servers` avec `:443`. Les fichiers `.properties` indiquent les noms de JKS **relatifs** : une fois les fichiers transférés sur Windows/MuleSoft, remplacer ces chemins par des chemins absolus adaptés à la machine cible, ou lancer le client depuis le dossier contenant les JKS. Pour MuleSoft, renseigner séparément les champs Bootstrap Servers, SSL Keystore, Key Password et Truststore à partir de `export-config.properties` et `passwords.txt`. **Ne pas utiliser la Route HTTPS Kafbat** ni REST Proxy pour cette connexion Kafka native.

**Sécurité :** le keystore JKS contient une clé privée client et `passwords.txt` contient ses secrets. Ne jamais les committer, les copier dans un canal public ou les laisser dans un répertoire partagé. Le script ne modifie aucun objet OpenShift.

## Nettoyage séparé, également autonome

```bash
oc project midlleware
bash install-2026-11-26/clean.sh
bash install-2026-11-26/install.sh
```

`clean.sh` supprime le StatefulSet Kafka, les quatre Deployments **et les sept Services applicatifs** (`kafka-poc-headless`, `kafka-poc-bootstrap`, `kafka-poc-external`, `schema-registry`, `kafka-connect`, `kafka-rest`, `kafka-ui`). Il **conserve** les Routes (et leurs hostnames), PVC/données, Secrets (notamment `kafbat-ui-auth`), certificats et images. Pendant le nettoyage, les Routes restent présentes mais sont sans backend jusqu'à la réinstallation.

## Prérequis / limites

Ce script n'installe pas OpenShift, ne crée pas le namespace ni la StorageClass, et **ne télécharge pas les images** : Kafka et composants doivent déjà être accessibles dans le registre interne (ImageStreamTags Confluent `8.4.0-1-ubi9` et Kafbat `a0aaba3`). Requiert `oc`, `openssl`, `python3`, `sed`, `base64`; `keytool` optionnel pour JKS. Les autorisations namespace et d'image-pull doivent être accordées.

Installation POC mono-broker, non HA, listener interne PLAINTEXT, authentification client par certificat sur le listener externe ; ne pas utiliser comme configuration de production sans revue sécurité/PKI. Les certificats dans les Secrets ne constituent pas une sauvegarde indépendante du cluster : sauvegarder ces identités en lieu sûr. **Le script a été versionné et revu statiquement, mais pas exécuté intégralement sur un cluster vierge après cette refonte.**
