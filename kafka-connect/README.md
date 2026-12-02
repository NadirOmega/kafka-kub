# Kafka Connect — POC OpenShift

Un worker Kafka Connect **distributed**, utilisant l'image Confluent UBI 9 déjà transférée dans le registre interne. Service `ClusterIP` uniquement (`kafka-connect:8083`). Pas d'Operator, Route ni nouveaux NetworkPolicies. PVC `kafka-connect-plugins` (5 GiB, gp3, RWO) monté sur `/opt/kafka/plugins`.

La configuration fait créer automatiquement trois topics Kafka compactés `kafka-connect-poc-configs` (1 partition), `kafka-connect-poc-offsets` (3 partitions), et `kafka-connect-poc-status` (3 partitions), avec réplication **1** (POC mono-broker seulement). Leurs noms et `CONNECT_GROUP_ID` doivent rester stables sur les redémarrages. L'API reste disponible même avec zéro connecteur installé.

## Déployer (depuis la racine du dépôt)

```bash
git pull --ff-only
oc apply -f kafka-connect/ -n midlleware
oc rollout restart deployment/kafka-connect -n midlleware
oc rollout status deployment/kafka-connect -n midlleware --timeout=300s
```

## Tester l'API sans exposition externe

Terminal 1 :
```bash
oc port-forward -n midlleware svc/kafka-connect 18083:8083
```

Terminal 2 :
```bash
curl -fsS http://127.0.0.1:18083/connectors
curl -fsS http://127.0.0.1:18083/connector-plugins
```

Attendu : `[]` pour les connecteurs si aucun n'a été créé. La liste des plugins dépend de ce qui est réellement inclus dans l'image.

## Points à valider

- **Statut non testé sur cluster** : manifest versionné, pas encore confirmé Ready.
- L'image est référencée par **tag** tant que son digest interne n'est pas fourni ; après vérification du pull, figer la référence `@sha256:...` dans Git.
- Converters JSON sans Schema Registry pour le premier smoke test. Pour Avro/Protobuf, configurer les converters et l'URL `http://schema-registry:8081` lors d'une étape distincte, avec plugins validés.
- Pour la production, RF=3, plusieurs workers et hostname REST accessible entre workers, politiques de sécurité, TLS, sondes et dimensionnement réévalués.
- Ne pas renommer les trois topics internes ou le groupe dans une plateforme déjà utilisée.

Sources :
- https://docs.confluent.io/platform/current/installation/docker/config-reference.html
- https://docs.confluent.io/platform/8.4/connect/userguide.html

## Ajouter un plugin persistant (sans tar, curl ni wget dans le pod)

Le worker charge `/usr/share/java,/opt/kafka/plugins` au démarrage. Télécharger et extraire l'archive officielle sur le poste, vérifier provenance et empreintes, puis transférer le répertoire lib complet avec le script :

```bash
bash kafka-connect/upload-plugin.sh mongodb mongodb-kafka-connect-mongodb-3.1.3/lib
oc rollout restart deployment/kafka-connect
oc rollout status deployment/kafka-connect --timeout=300s
oc port-forward svc/kafka-connect 18083:8083
# Autre terminal : curl -fsS http://127.0.0.1:18083/connector-plugins
```

Le script refuse de remplacer un plugin existant. Un échec de transfert peut laisser un répertoire partiel : le contrôler et le supprimer explicitement avant de réessayer, sans redémarrer le worker entre-temps. Le PVC survit aux rollouts et au soft-clean ; force-clean le supprime. Vérifier les droits d'écriture du volume sous la SCC attribuée, le quota de stockage et la disponibilité de gp3. Aucun UID fixe ni SCC privilégiée ajouté. Pour plusieurs workers, préférer une image immuable avec les mêmes plugins sur chaque worker. Installation et compatibilité des plugins non testées sur le cluster.
