#!/usr/bin/env bash
set -euo pipefail
set -o errtrace
trap 'exit 2' ERR

export readonly HELM_IMAGE=${HELM_IMAGE:-ghcr.io/appuio/helm-v4}
# renovate: datasource=docker depName=ghcr.io/appuio/helm-v4
DEFAULT_HELM_VERSION=4.3.0
export readonly HELM_VERSION=${HELM_VERSION:-$DEFAULT_HELM_VERSION}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

for cmd in curl git helm yq; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "error: '$cmd' is required but not installed. Install it and retry." >&2
    exit 2
  fi
done

yq_version_output="$(yq --version)"
if [[ "$yq_version_output" != *"mikefarah"* || "$yq_version_output" != *"version v4"* ]]; then
  echo "error: yq must be Mike Farah yq v4 (got: $yq_version_output). Install from https://github.com/mikefarah/yq" >&2
  exit 2
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cd "$repo_root"

app_version="$(yq '.appVersion' Chart.yaml)"
if [[ -z "$app_version" || "$app_version" == "null" || "$(yq '.appVersion | tag' Chart.yaml)" != "!!str" ]]; then
  echo "error: appVersion missing or not a string in Chart.yaml" >&2
  exit 2
fi

for field in registry repository; do
  val="$(yq ".clusterOperator.image.$field" values.yaml)"
  if [[ "$(yq ".clusterOperator.image.$field | tag" values.yaml)" != "!!str" || -z "$val" ]]; then
    echo "error: clusterOperator.image.$field must be a non-empty string in values.yaml" >&2
    exit 2
  fi
done
registry="$(yq '.clusterOperator.image.registry' values.yaml)"
repository="$(yq '.clusterOperator.image.repository' values.yaml)"

expected_image="${registry}/${repository}:${app_version}"

case "$registry" in
  ghcr.io)  asset="cluster-operator-ghcr-io.yml" ;;
  quay.io)  asset="cluster-operator-quay-io.yml" ;;
  *)
    echo "error: unsupported registry '$registry'. Expected ghcr.io or quay.io." >&2
    exit 2
    ;;
esac

url="https://github.com/rabbitmq/cluster-operator/releases/download/v${app_version}/${asset}"
echo "Fetching upstream manifest: $url"
curl -fsSL "$url" -o "$tmpdir/upstream-raw.yaml"

deployment_count="$(cat "$tmpdir/upstream-raw.yaml" | yq eval-all '[select(.kind == "Deployment" and .metadata.name == "rabbitmq-cluster-operator")] | length')"
if [[ "$deployment_count" != "1" ]]; then
  echo "error: expected exactly one Deployment named rabbitmq-cluster-operator in upstream manifest, found $deployment_count" >&2
  exit 2
fi

upstream_image="$(cat "$tmpdir/upstream-raw.yaml" | yq eval-all 'select(.kind == "Deployment" and .metadata.name == "rabbitmq-cluster-operator") | .spec.template.spec.containers[0].image')"
if [[ "$upstream_image" != "$expected_image" ]]; then
  echo "error: upstream manifest image '$upstream_image' does not match expected '$expected_image'" >&2
  exit 2
fi

echo "Validated upstream image: $expected_image"

rabbitmq_upstream_namespace=rabbitmq-system
scripts/helm-docker.sh template rabbitmq /app --namespace $rabbitmq_upstream_namespace  > "$tmpdir/chart-rendered.yaml"

normalize() {
  local side="$1"
  local input="$2"
  local out_dir="$tmpdir/$side"
  mkdir -p "$out_dir"

  declare -A seen
  local doc_index=0
  local total
  total="$(cat "$input" | yq eval-all '[.] | length')"

  while (( doc_index < total )); do
    local doc_tag
    doc_tag="$(cat "$input" | yq eval-all "select(document_index == $doc_index) | tag")"
    # comment-only/stray '---' docs parse as null and carry no resource data
    if [[ "$doc_tag" == "!!null" ]]; then
      (( doc_index++ )) || true
      continue
    fi
    local kind name
    kind="$(cat "$input" | yq eval-all "select(document_index == $doc_index) | .kind")"
    name="$(cat "$input" | yq eval-all "select(document_index == $doc_index) | .metadata.name")"

    if [[ "$kind" != "CustomResourceDefinition" ]]; then
      if [[ -z "$kind" || "$kind" == "null" || -z "$name" || "$name" == "null" ]]; then
        echo "error: $side manifest document_index $doc_index has no kind and/or metadata.name; cannot compare it" >&2
        exit 2
      fi
      local key="$kind/$name"
      if [[ -n "${seen[$key]:-}" ]]; then
        # shortcut: failing fast beats inventing a name-mangling scheme; upgrade if a future upstream release actually duplicates kind/name within one side
        echo "error: $side manifest has duplicate '$key' (document_index ${seen[$key]} and $doc_index); cannot unambiguously split into <kind>/<name>.yaml" >&2
        exit 2
      fi
      seen[$key]="$doc_index"
      mkdir -p "$out_dir/$kind"
      cat "$input" | yq eval-all "select(document_index == $doc_index) | ... comments=\"\" | sort_keys(..) | .. style=\"\"" > "$out_dir/$kind/$name.yaml"
    fi

    (( doc_index++ )) || true
  done
}

normalize "upstream" "$tmpdir/upstream-raw.yaml"
normalize "chart" "$tmpdir/chart-rendered.yaml"

echo ""
echo "=== Compare upstream vs chart ==="
echo "Version:   $app_version"
echo "Source:    $url"
echo "Release:   rabbitmq"
echo "Namespace: rabbitmq-system"
echo ""

diff_exit=0
git -C "$tmpdir" diff --no-index --find-renames upstream chart || diff_exit=$?

if ((diff_exit > 1)); then
  exit 2
fi
exit "$diff_exit"
