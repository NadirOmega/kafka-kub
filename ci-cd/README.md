# GitLab CI/CD – Kafka OpenShift
This directory is a staging area for two separate GitLab repositories, not an active GitHub Actions workflow.

- ci-templates/ corresponds to the shared GitLab CI templates repository. Copy its contents to that repository.
- kafka-infra/ corresponds to the Kafka infrastructure repository. Copy its contents to the root containing the existing manifests and install-2026-11-26/.
- Replace YOUR_GROUP/ci-templates and pin ref to an approved tag or commit. Run GitLab CI Lint before use.

Variables: OPENSHIFT_API, OPENSHIFT_TOKEN (masked/protected), OPENSHIFT_CA (File), OPENSHIFT_NAMESPACE, OPENSHIFT_CI_IMAGE (approved image with oc, bash, git, python3, openssl, sed, sha256sum, grep, awk, base64, cut, cmp; optional keytool for JKS). Runner openshift-test. Use isolated runners, protected environments/branches, and do not enable debug trace. A shell executor must have the tools installed.

Stages: precheck, dry-run, deploy. Both manual jobs are optional (allow_failure true), independently selectable and serialized per namespace within the GitLab project. Inspect their individual status; optional job failures do not necessarily fail the pipeline. On fresh installations run init-kafka first and wait for success; deploy-kafka refuses missing prerequisites. On existing installations init may be skipped. The existing init also creates Kafbat prerequisites. Broker installation preserves original TLS, PVC, KRaft checks and image-change approval. It uses the reviewed installer prefix guarded by exact blob hash; replace this temporary adapter with a proper component function when refactoring. Other component deployments are not yet implemented.

Dry-run validates existing workload manifests, not dynamically generated init Secrets, PVC or Routes, nor the injected config hash. For a new namespace set KAFKA_EXTERNAL_HOST to the expected assigned Route hostname. It does not guarantee runtime readiness, image access, or storage mounting. The current manifests use the source image registry namespace midlleware; ensure target image pull permissions. Precheck checks common permissions; actual admission and additional permissions may vary. No live ROSA deployment or GitLab CI Lint performed.
