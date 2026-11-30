# Kafka OpenShift — scripts du POC

Dans `install-2026-11-26/`, **quatre scripts de commande**, sans `common.sh`, sans `bootstrap/` et sans appel à d'autres scripts du dépôt. **`install.sh` lit directement les fichiers YAML versionnés** dans les dossiers des composants.

| Script | Usage |
|---|---|
| `install.sh` | Installation/réinstallation de Kafka, Connect, Schema Registry, REST Proxy, Kafbat, Services et deux Routes, avec TLS en Secrets OpenShift |
| `clean.sh` | Nettoyage des workloads et Services ; **conserve** Routes, Secrets, certificats, Cluster ID et PVC |
| `force-clean.sh` | **Remise à zéro définitive** : workloads, Services, Routes, Secrets TLS, identité KRaft et PVC/données Kafka |
| `export-jks.sh` | Export des JKS clients et de `export-config.properties` avec le bootstrap externe `:443` depuis la Route Kafka |

## 1. Installation

Depuis la racine du dépôt :

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/install.sh
```

Le script unique localise la racine du dépôt depuis son propre chemin et applique les manifests YAML versionnés, même si la commande est lancée depuis un autre répertoire. Il suppose que les images Kafka Confluent `8.4.0-1-ubi9` et Kafbat `a0aaba3` sont déjà présentes dans le registre OpenShift, avec accès pull autorisé. Il ne fait aucun import Skopeo. `gp3` doit être disponible. Prérequis : `oc`, `openssl`, `python3`, `sed`, `base64` ; `keytool` pour produire les JKS dès la création du client.

**Composants :** Kafka KRaft mono-broker/controller, PVC gp3 10 GiB, Services Kafka bootstrap/headless/externe ; Schema Registry `8081`, Kafka Connect `8083`, REST Proxy `8082`, Kafbat `8080` avec login ; Route Kafbat HTTPS `edge :443` et Route Kafka native TLS/mTLS `passthrough/SNI :443` vers `9094`. Le listener Kafka interne reste PLAINTEXT pour ce POC.

Kafka Connect utilise `CONNECT_LISTENERS=http://0.0.0.0:8083`, `startupProbe` TCP tolérante et `readinessProbe` HTTP `GET /connectors`. Le script applique la configuration Connect même si son Deployment existait.

## 2. Nettoyage normal — conserve TLS, Routes et données

```bash
oc project midlleware
bash install-2026-11-26/clean.sh
bash install-2026-11-26/install.sh
```

`clean.sh` retire le StatefulSet Kafka, les quatre Deployments et les sept Services applicatifs. Il conserve les deux Routes/hostnames, Secrets TLS/KRaft/Kafbat, certificats, PVC et messages Kafka. Confirmation explicite demandée.

## 3. Force clean — DESTRUCTIF, nouvelle identité complète

**À réserver au POC sans données à conserver :** supprime également les deux Routes, les cinq Secrets de la stack Kafka/Kafbat, le Job/Secret de smoke test et le PVC Kafka. Tous les topics/messages et les anciens certificats/identifiants sont perdus. Les anciens JKS exportés doivent être remplacés. **Ne supprime pas le namespace ni les images du registre.**

```bash
oc project midlleware
bash install-2026-11-26/force-clean.sh
# Entrer exactement : FORCE-CLEAN midlleware
bash install-2026-11-26/install.sh
```

Une exécution non interactive ne passe que si `CONFIRM_FORCE_CLEAN="FORCE-CLEAN midlleware"` est fourni explicitement. `force-clean.sh` supprime uniquement les objets nommés du POC, pas tous les objets du namespace. Si le PVC reste présent (finalizer, problème stockage), le script échoue et il faut résoudre la suppression avant réinstallation.

**Important :** le recyclage de la PVC peut laisser un volume backend selon la `reclaimPolicy` de la StorageClass. `force-clean.sh` ne supprime pas les PV ou ressources de stockage administrées par une autre équipe.

## 4. Export JKS et bootstrap externe

```bash
oc project midlleware
bash install-2026-11-26/export-jks.sh
```

Le script lit le Secret `kafka-poc-client-tls` et la Route `kafka-poc-external`, puis crée un dossier privé `kafka-jks-<namespace>-XXXXXXXX/` contenant :

- `client-keystore.jks` : certificat + clé privée client ;
- `truststore.jks` : CA de confiance ;
- `export-config.properties` et `client-jks.properties` : `bootstrap.servers=<hostname-de-la-Route>:443`, `security.protocol=SSL`, chemins des JKS et mots de passe ;
- `connection-info.txt` : hostname, port, protocole ;
- `passwords.txt`, `ca.crt`, `client.crt` (certificat client PEM) et `client.key` (clé privée client PEM non chiffrée).

Les fichiers PEM sont extraits de **la même identité client** que les JKS (depuis `client.p12` ou par conversion du JKS existant), sans régénérer de certificats. Le script vérifie que `client.key` correspond à `client.crt` et que `client.crt` est signé par `ca.crt`. **Attention : `client.key` est non chiffrée et doit rester privée.**

Les chemins JKS relatifs doivent être adaptés sur le poste Windows/MuleSoft. Ne pas utiliser l'URL de Kafbat pour Kafka natif.

## Sécurité et limites

- Les certificats serveur/client sont conservés dans les Secrets OpenShift et réutilisés tant qu'ils sont valides ; pas de renouvellement automatique.
- `kafka-poc-ca-signing` contient la clé privée de la CA. Restreindre l'accès aux Secrets et prévoir une sauvegarde indépendante du cluster.
- Ne jamais committer les fichiers JKS/PKCS12, clés privées, `passwords.txt` et `export-config.properties` générés. Les répertoires d'exports sont ignorés par Git.
- POC mono-broker, sans HA ni PKI de production. Les scripts sont vérifiés statiquement dans le dépôt, **mais pas exécutés sur ton cluster**.
