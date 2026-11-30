# Kafka OpenShift — POC Confluent KRaft

## Une seule commande pour installer ou réinstaller la stack

**Script unique recommandé : [install-2026-11-26/install.sh](install-2026-11-26/install.sh)** — autonome, avec tous les manifests incorporés. Il **ne dépend ni de `bootstrap/`, ni de `common.sh`, ni d'autres fichiers YAML**.

```bash
git pull --ff-only
oc project midlleware
bash install-2026-11-26/install.sh
```

Le script installe Kafka, Schema Registry, Kafka Connect, REST Proxy, Kafbat avec login et **les deux Routes** : Kafbat HTTPS `edge` et Kafka natif TLS/mTLS `passthrough` sur 443. Il réutilise les PVC, Secrets, certificats et Routes existants.

Pour nettoyer uniquement les workloads puis réinstaller :

```bash
bash install-2026-11-26/clean.sh
bash install-2026-11-26/install.sh
```

Le nettoyage conserve les données Kafka, tous les Secrets TLS/KRaft, Services et Routes. Il demande confirmation. **Ne pas supprimer manuellement le PVC ni le Cluster ID.**

Les certificats sont générés une seule fois à la première installation puis conservés dans les Secrets OpenShift ; ils expirent toujours à leur date de validité et nécessitent une rotation contrôlée.

**Prérequis :** images déjà présentes dans le registre OpenShift, StorageClass `gp3`, outils `oc`, `python3`, `openssl`, `sed`, `base64` et droits dans le namespace. Il ne fait pas d'import Skopeo. Pour plus de détails, lire la [documentation du script unique](install-2026-11-26/README.md).

## Documentation historique

- [HANDOFF.md](HANDOFF.md) — architecture, tests et incidents du POC
- [kafka-external/README.md](kafka-external/README.md) — explication TLS passthrough/SNI
- [bootstrap/README.md](bootstrap/README.md) — scripts fonctionnels **historiques**, non nécessaires à l'installation unique

**Limites :** POC Kafka KRaft mono-broker/controller, listener interne PLAINTEXT, pas de HA ni de PKI de production. Le nouveau script unique n'a pas encore été testé de bout en bout sur un cluster vierge.
