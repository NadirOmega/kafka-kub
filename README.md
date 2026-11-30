# Kafka OpenShift — POC Confluent KRaft

## Scripts officiels (dossier unique)

| Commande | Fonction |
|---|---|
| `bash install-2026-11-26/install.sh` | Installe/réinstalle Kafka, Schema Registry, Connect, REST Proxy, Kafbat, Services, Routes et TLS |
| `bash install-2026-11-26/clean.sh` | Nettoie les workloads et Services, **conserve** Routes, Secrets et données |
| `bash install-2026-11-26/force-clean.sh` | **Efface définitivement** le POC : workloads, Services, Routes, Secrets, certificats, Cluster ID et PVC Kafka |
| `bash install-2026-11-26/export-jks.sh` | Exporte les JKS clients et la configuration du bootstrap Kafka externe :443 |

Les scripts sont indépendants les uns des autres. `install.sh` dépend volontairement des manifests YAML versionnés qui sont désormais la source unique de configuration.

### Installation

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/install.sh
```

### Remise à zéro définitive du POC

**Attention : perte irréversible des topics/messages Kafka, mots de passe et certificats TLS.** La remise à zéro conserve seulement le namespace et les images du registre.

```bash
oc project midlleware
bash install-2026-11-26/force-clean.sh
# Confirmer en tapant FORCE-CLEAN midlleware
bash install-2026-11-26/install.sh
bash install-2026-11-26/export-jks.sh
```

Pour une simple réinstallation en conservant TLS, Routes et données, employer `clean.sh` au lieu de `force-clean.sh`.

Voir [install-2026-11-26/README.md](install-2026-11-26/README.md) pour les prérequis, les composants, les Secrets persistants et le fonctionnement exact de chaque script.

## Documentation d'architecture

- [HANDOFF.md](HANDOFF.md) — architecture, tests et incidents du POC.
- [kafka-external/README.md](kafka-external/README.md) — Kafka natif TLS passthrough/SNI et limitations des Routes OpenShift.

Le POC reste mono-broker/controller, sans haute disponibilité. Le listener interne est PLAINTEXT, le listener externe est TLS avec certificats clients. Le script ne télécharge pas les images et n'a pas encore été exécuté de bout en bout sur ton cluster après ces modifications.
