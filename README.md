# rabbitmq-operator-chart

Helm chart for the RabbitMQ Cluster Operator, wrapping the upstream manifests.
Requires the CRDs from
[rabbitmq-crd-chart](https://github.com/vshn/rabbitmq-crd-chart).

## Usage

```bash
helm install crds oci://ghcr.io/vshn/rabbitmq-crd-chart/rabbitmq-crd --version 0.0.1
helm install operator oci://ghcr.io/vshn/rabbitmq-operator-chart/rabbitmq-operator --version 0.0.1 --create-namespace --namespace rabbitmq-system
```

## Multi-instance support

All namespaced resources are rendered into `.Release.Namespace` and all
cluster-scoped resources (ClusterRoles, ClusterRoleBindings) are suffixed with
`.Release.Name`, so multiple operator instances can be installed into one
cluster. Upstream recommends running one operator per cluster.

## Compare with upstream

Verify that the chart's rendered manifests still match the upstream release:

```bash
./scripts/compare-upstream.sh
```

**Prerequisites:** `curl`, `git`, `helm`, and Mike Farah `yq` v4.

The script reads `appVersion` from `Chart.yaml` and the operator image
`registry`/`repository` from `values.yaml` to select the matching upstream
release asset (`cluster-operator-ghcr-io.yml` for `ghcr.io`;
`cluster-operator-quay-io.yml` for `quay.io`, which also requires
`repository: rabbitmqoperator/cluster-operator` in `values.yaml`). It always
downloads the version-pinned release URL
`https://github.com/rabbitmq/cluster-operator/releases/download/v<appVersion>/<asset>`
— never `latest` or the `release-assets.githubusercontent.com` CDN. It downloads
that manifest, validates the Deployment image, renders the chart with
`helm template`, strips `CustomResourceDefinition` resources from both sides
(CRDs live in
[rabbitmq-crd-chart](https://github.com/vshn/rabbitmq-crd-chart)),
normalizes formatting (mapping keys sorted, comments and styles stripped —
list/sequence order is preserved, so reordered list items show as drift), and
runs `git diff`.

Known differences:

- we didn't add the validating webhook things, their services, their certificates,...we started simple
- The name of the roles is a little different
- For OpenShift we had to add securityContextConstraint configs.

## Release

Tag `v<version>` to publish the chart to GHCR. The chart version is derived
from the tag.
