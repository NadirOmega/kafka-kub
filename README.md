# Kafka OpenShift — Confluent POC natif Kubernetes, sans Operator

[Handoff d'architecture](HANDOFF.md) · [Scripts d'installation et de nettoyage](bootstrap/README.md) · [Kafka externe TLS passthrough](kafka-external/README.md)

Namespace **`midlleware`**, 1 StatefulSet Kafka KRaft (1 broker/controller + PVC gp3), Schema Registry, Kafka Connect, Kafka REST Proxy, Kafbat UI, **2 Routes** (UI HTTPS edge, Kafka natif TLS passthrough avec mTLS sur 443).

## Installation/réinstallation simple

```bash
git pull --ff-only
oc project midlleware
bash bootstrap/install-all.sh
bash bootstrap/90-tests.sh
```

`install-all.sh` crée les composants absents et **réutilise ceux qui existent déjà** sans rollout par défaut, y compris les Secrets, le Cluster ID, le PVC et les Routes. Pour appliquer explicitement une nouvelle configuration de Deployment : `RECONCILE=1 bash bootstrap/install-all.sh`.

Le test externe optionnel est `TEST_EXTERNAL=1 bash bootstrap/90-tests.sh` lorsque les fichiers clients mTLS locaux existent.

## Nettoyage des workloads, sans supprimer les données

```bash
bash bootstrap/clean.sh
bash bootstrap/install-all.sh
```

Le nettoyage supprime les 4 Deployments et le StatefulSet Kafka ; conserve les **Routes, Services, Secrets, certificats, images, PVC et messages Kafka**. S'il est interdit de conserver le PVC en supprimant le StatefulSet, il refuse l'opération. Il demande une confirmation interactive.

**Ne jamais appliquer `poc/02-cluster-id-secret.yaml` sur un nouveau volume et ne jamais régénérer le cluster ID d'un PVC existant.**

## TLS

La Route Kafka est configurée en `passthrough` (SNI), **sans REST Proxy** : le protocole Kafka natif circule dans TLS vers `kafka-poc-external:9094`. La configuration externe utilise mTLS. Les certificats de test sont générés une seule fois, conservés dans le Secret et réutilisés tant que leur SAN correspond au hostname et qu'ils sont **encore valides**. Certificats POC historiques : durée initiale de 30 jours, **aucune rotation automatique**.

Les tests du protocole Kafka via le port 443 ont réussi depuis OpenShift ; la connectivité d'un PC externe dépend encore du réseau/proxy.

## Limites

Ce POC n'est ni HA ni homologué production. Le listener interne reste `PLAINTEXT`, la CA POC est auto-signée et le login Kafbat est local. La reconstruction avec cette nouvelle version des scripts nécessite une validation dans l'environnement OpenShift cible.
