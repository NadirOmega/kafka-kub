# GitLab CI/CD – Kafka OpenShift
Deux dépôts GitLab : kafka/kafka-ci-templates (copier ci-templates/) et kafka/kafka-infra (copier kafka-infra/ à la racine avec les manifests et install-2026-11-26/). Adapter le groupe GitLab et épingler ref sur un tag/commit approuvé. Le dossier ci-cd est un exemple de transfert, pas une pipeline GitHub active.

Variables : OPENSHIFT_API, OPENSHIFT_TOKEN (masked/protected), OPENSHIFT_CA (File), OPENSHIFT_NAMESPACE, OPENSHIFT_CI_IMAGE (oc, bash, python3, openssl, sed, sha256sum, grep, base64, cut, cmp; keytool pour JKS). Runner openshift-test isolé, branches/environnements protégés, sans debug trace. L'image doit être autorisée et compatible avec la version OpenShift.

Stages : precheck, dry-run, deploy. Six jobs manuels facultatifs et sérialisés par namespace dans ce projet : init-kafka, deploy-kafka, deploy-schema-registry, deploy-kafka-connect, deploy-kafka-rest, deploy-kafbat. Sur un nouveau cluster lancer init puis Kafka, puis Registry et Connect, puis REST et Kafbat. Chaque job vérifie ses dépendances existantes; aucune réinstallation implicite. Les jobs optionnels peuvent échouer sans rendre la pipeline rouge : consulter leur statut individuel.

Les scripts CI appellent install.sh avec un argument explicite (all par défaut, kafka, schema-registry, kafka-connect, kafka-rest, kafbat, dry-run). Plus de découpage dynamique ni de hash de l'installateur. Les manifests Git restent la source de vérité. Les changements de ConfigMap déclenchent le rollout via le hash du contenu rendu.

Dry-run utilise les mêmes fonctions de rendu et d'application, en mode server dry-run, y compris les Routes et annotations de configuration. Il ne crée ni Secrets ni PVC d'initialisation générés par init.sh, ne vérifie pas le démarrage effectif, l'accès aux images ni les montages. Si la Route simulée ne fournit pas de hostname, définir KAFKA_EXTERNAL_HOST. Les images gardent le namespace de registre source midlleware. Vérifier les permissions de pull.

Le broker utilise les noms historiques kafka-poc et ses PVC/Secrets existants; ne pas les renommer sans migration. Aucune opération de nettoyage du cluster depuis la CI. Le déploiement réel et CI Lint restent à qualifier sur GitLab/ROSA.
