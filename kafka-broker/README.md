# Kafka natif externe TLS/mTLS sur OpenShift

Kafka utilise deux listeners réseau :
- **INTERNAL** en PLAINTEXT (Service interne `kafka-poc-bootstrap:9092`) ;
- **EXTERNAL** en SSL avec certificats clients (broker :9094), exposé via `route/kafka-poc-external` en TLS passthrough/SNI sur **TCP 443**.

## Sources YAML versionnées

- `kafka-broker/external-service.yaml` : Service `kafka-poc-external` sur 9094.
- `kafka-broker/external-route.yaml` : Route passthrough, hostname attribué par OpenShift.
- `kafka-broker/00-configmap.yaml` : listeners Kafka, `advertised.listeners`, SSL et configuration KRaft.
- `kafka-broker/03-statefulset.yaml` : unique StatefulSet Kafka, volumes, Secrets, probes, ressources et mTLS.
- `install-2026-11-26/init.sh` : crée les Routes et les Secrets TLS (CA, serveur PKCS12, client PKCS12).
- `install-2026-11-26/install.sh` : applique la ConfigMap et le StatefulSet en conservant le PVC.
- `kafka-broker/external-smoke-test.sh` : test Kafka natif producteur/consommateur, sans remplacer la configuration du cluster.

Les anciens `prepare.sh`, `render.sh`, `create-tls-secret.sh` et les StatefulSets TLS dupliqués ont été retirés. Ils restent consultables sur la branche `release-1.0-snapshot`.

## Déploiement recommandé

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/init.sh
bash install-2026-11-26/install.sh
```

Le hostname est extrait de la Route et injecté dans la ConfigMap rendue avant l'installation. Le SAN du certificat serveur est vérifié contre le hostname. Aucun Secret n'est recréé par `install.sh`. Le PVC `kafka-data-kafka-poc-0` et le Cluster ID sont préservés en réinstallation.

## Test de connectivité

```bash
bash kafka-broker/external-smoke-test.sh
```

Le test utilise les éléments TLS existants et publie puis consomme un message via le listener Kafka externe. Il teste le chemin depuis l'environnement où le Job s'exécute ; **cela ne prouve pas l'accessibilité depuis ton poste Windows ou Internet**. Tester également DNS, TCP 443, SNI et autorisations réseau depuis les clients réels.

Pour transférer les certificats mTLS et les paramètres client :

```bash
bash install-2026-11-26/export-jks.sh
```

Les exports contiennent des clés privées, notamment `client.key` non chiffrée, et doivent rester protégés. Les certificats auto-signés du POC doivent être remplacés par une PKI gérée avant usage de production.

La validation de bout en bout de la nouvelle organisation `init/install` reste à réaliser sur le cluster.

Le Cluster ID est généré uniquement par init.sh sur une installation neuve. Pour une restauration, reprendre l'identifiant original du volume ou du Secret sauvegardé; aucun manifest contenant un ID fixe n'est livré.
