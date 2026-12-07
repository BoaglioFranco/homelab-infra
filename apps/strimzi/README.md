# Strimzi

The Strimzi operator manages Kafka on Kubernetes: it turns `Kafka`,
`KafkaNodePool`, `KafkaTopic`, `KafkaConnect`, and `KafkaConnector` resources
into running pods, Services, certificates, topics, and connectors. It runs in
namespace `strimzi` and watches only `casita` (`values.yaml`). The Kafka
resources themselves live in `apps/casita/`.

Version: Strimzi 1.3.1, which supports Kubernetes 1.32+ and Kafka up to 4.3.2.
Only the `kafka.strimzi.io/v1` API exists in 1.x.

## Install or upgrade

From the repository root on the server:

```sh
helm upgrade --install strimzi-cluster-operator \
  oci://quay.io/strimzi-helm/strimzi-kafka-operator --version 1.3.1 \
  --namespace strimzi --create-namespace \
  --values apps/strimzi/values.yaml --wait
kubectl get pods -n strimzi
```

Helm installs the CRDs on first install but does not upgrade them. Before
upgrading Strimzi, read the release notes, apply the new release's CRDs
(`strimzi-crds-<version>.yaml` from the GitHub release) with
`kubectl apply --server-side`, then run the command above with the new
version. Check that the Kafka version in `apps/casita/kafka.yaml` and the
Connect image's base image (`kafka-connect/Dockerfile` in the casita
repository) are supported by the new release.
