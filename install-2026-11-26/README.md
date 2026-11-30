# Installation Kafka — dossier du 26 novembre 2026

Ce dossier permet de déployer le POC Kafka dans un **namespace de destination distinct de `midlleware`**, en réutilisant les images déjà présentes dans le registre OpenShift. Il ne lance pas Skopeo. Le namespace `midlleware` reste protégé comme source.

## Une seule commande pour installer ou réinstaller TOUT

Depuis la racine du dépôt :

```bash
git pull --ff-only
oc project NOM_DU_NAMESPACE_CIBLE
bash install-2026-11-26/install.sh
```

**`install.sh` est le point d'entrée recommandé** : il crée ou réutilise Kafka KRaft, Services headless/bootstrap, Registry, Connect, REST Proxy, Kafbat, puis **les deux Routes** :

- `route/kafka-ui` : navigateur Kafbat **HTTPS :443**, TLS `edge`, redirection HTTP→HTTPS, `AUTH_TYPE=LOGIN_FORM` ;
- `route/kafka-poc-external` : client Kafka natif TLS/mTLS **:443**, `passthrough` (SNI) vers `svc/kafka-poc-external:9094`, **sans REST Proxy**.

Il vérifie le `rollout status` des composants, puis imprime les ressources et les hostnames des Routes.

## Quand les ressources existent déjà

`install.sh` **réutilise sans les remplacer** les Services, Deployments, Routes, identifiants Kafbat, Cluster ID Kafka et PVC. Un StatefulSet Kafka existant n'est pas écrasé par le modèle historique.

S'il faut recréer le StatefulSet après un clean et que le Secret `kafka-poc-external-tls` existe, le script réinstalle le listener EXTERNAL avec **le certificat serveur du Secret existant** ; il vérifie que le SAN correspond au hostname de la Route et que le certificat est encore valide.

**Certificats créés une seule fois :** lors de la première exposition, `install.sh` appelle `install-external.sh`, qui génère dans `generated/<namespace>/<date_heure>/` les certificats CA/serveur/client, fichiers PKCS12 et JKS (clients Java/MuleSoft), mots de passe et endpoint. Le Secret broker est conservé d'une réinstallation à l'autre. Les certificats de ce POC sont valables **30 jours par défaut** : réutilisables tant qu'ils sont valides, pas éternellement.

Si un Service ou une Route Kafka externe existe mais que le Secret TLS n'existe plus, le script s'arrête pour éviter de remplacer accidentellement une identité existante. Restaurer le Secret d'origine ; ne pas régénérer silencieusement les certificats.

**Important :** ce wrapper préserve une configuration déjà existante. Il ne corrige pas automatiquement une configuration divergente d'un Deployment ; les changements des manifests nécessitent un déploiement contrôlé.

## Secrets TLS persistants : aucun lien avec le dépôt local

Deux Secrets sont conservés dans le namespace OpenShift :

- `kafka-poc-external-tls` : certificat serveur PKCS12, CA publique, mot de passe serveur.
- `kafka-poc-client-tls` : certificat client PKCS12, CA publique, configuration `client.properties` avec chemins internes au Pod, et, pour l'installateur du 26/11, keystore/truststore JKS et mots de passe clients.

À la première installation, `install-external.sh` crée **les deux Secrets**. Les prochaines installations réutilisent les Secrets sans rotation et le test `kafka-external/smoke-test.sh` monte directement le Secret client dans le Job, **sans accéder à `generated/`**.

Si le POC a été installé **avant cette correction**, migrer les fichiers client existants une seule fois :

```bash
oc project NOM_DU_NAMESPACE_CIBLE
CERT_DIR=/chemin/vers/generated/namespace/date_heure bash install-2026-11-26/persist-client-tls.sh
NS="$(oc project -q)" bash kafka-external/smoke-test.sh
```

Le script de migration refuse de remplacer un Secret client déjà présent et ne génère aucun nouveau certificat. Le Secret serveur seul ne permet **pas** de reconstruire la clé privée du client : conserver une sauvegarde initiale jusqu'à validation de la migration.

**Sécurité et résilience :** les Secrets Kubernetes ne sont pas un coffre PKI ni une sauvegarde indépendante du cluster. Leur contenu est accessible aux comptes autorisés à lire les Secrets du namespace. Protéger ces droits, activer le chiffrement des Secrets au repos selon la politique du cluster et conserver une sauvegarde sécurisée hors cluster pour la reprise après perte du namespace. L'expiration des certificats et leur rotation restent à gérer.

## Nettoyage des workloads, sans toucher Routes et certificats

```bash
oc project NOM_DU_NAMESPACE_CIBLE
bash install-2026-11-26/clean.sh
bash install-2026-11-26/install.sh
```

Le script `clean.sh` supprime uniquement le StatefulSet Kafka et les quatre Deployments. Il **conserve** le PVC, le Cluster ID, les Secrets TLS/Kafbat, les Services et les deux Routes (donc leurs hostnames). Il demande une confirmation et refuse si la politique de rétention risquerait de supprimer les PVC.

## Vérifications

```bash
oc -n NOM_DU_NAMESPACE_CIBLE get sts,deploy,pods,svc,route,pvc
oc -n NOM_DU_NAMESPACE_CIBLE get route kafka-ui -o jsonpath='{.spec.tls.termination}{"\n"}'
oc -n NOM_DU_NAMESPACE_CIBLE get route kafka-poc-external -o jsonpath='{.spec.tls.termination}{"\n"}'
```

Les résultats attendus sont `edge` pour Kafbat et `passthrough` pour Kafka natif. Le test client Kafka via la Route est inclus dans `install-external.sh` pour une première installation. Après réinstallation avec Secret TLS existant, ce wrapper vérifie le rollout mais **ne rejoue pas le test Producer/Consumer externe**. Les tests clients mTLS peuvent être relancés avec les fichiers clients conservés en lieu sûr.

## Scripts historiques

- `install-all.sh` : ancien installeur **fresh only** ; échoue si les ressources existent et ne doit plus être le point d'entrée recommandé.
- `install-external.sh` : génération TLS initiale et exposition Kafka ; exécuté automatiquement par le nouveau `install.sh` lors du premier déploiement.
- `common.sh` : adaptation locale des manifests au namespace cible, contrôle de contexte, utilitaires.
- `install.sh` : **nouvelle commande unique**, création ou réutilisation de tous les composants.
- `clean.sh` : retrait des workloads, avec conservation du TLS, du PVC et des Routes.

## Prérequis et limites

Accès `oc` au namespace cible, droits de création Routes/Secrets/Pods/Deployments/PVC/StatefulSet, `python3`, `openssl`, `keytool`, `sed`, `base64`, stockage `gp3`, permissions d'image-pull depuis `midlleware`. Le namespace ne doit **pas** être `midlleware` : `common.sh` le protège.

L'architecture reste un **POC mono-broker/controller, sans haute disponibilité**. Listener interne PLAINTEXT, client Kafka externe en SSL + mTLS, CA auto-signée. Le fonctionnement complet de ce nouveau point d'entrée `install.sh` n'a pas encore été testé sur un cluster vierge : prévoir une exécution contrôlée avant de le considérer validé.
