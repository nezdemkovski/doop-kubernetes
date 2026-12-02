#!/usr/bin/env bash
set -euo pipefail

chart=charts/doop
helm lint "$chart" --strict
helm lint "$chart" --strict -f examples/postgres.yaml
helm lint "$chart" --strict -f examples/postgres-s3.yaml
helm lint "$chart" --strict -f examples/rustfs.yaml

render_dir=$(mktemp -d)
trap 'rm -rf "$render_dir"' EXIT
helm template demo "$chart" --namespace demo > "$render_dir/bundled.yaml"
helm template demo "$chart" --namespace demo -f examples/postgres.yaml > "$render_dir/postgres.yaml"
helm template demo "$chart" --namespace demo -f examples/postgres-s3.yaml > "$render_dir/external.yaml"
helm template demo "$chart" --namespace demo -f examples/rustfs.yaml > "$render_dir/rustfs.yaml"
helm template demo "$chart" --namespace demo --set storage.type=local,persistence.enabled=true,persistence.existingClaim=shared-claim,credentials.existingSecret=doop-runtime,service.port=8080 > "$render_dir/existing-claim.yaml"

grep -q 'claimName: demo-doop-postgres-data' "$render_dir/bundled.yaml"
grep -q 'claimName: demo-doop-rustfs-data' "$render_dir/bundled.yaml"
grep -q 'helm.sh/resource-policy: keep' "$render_dir/bundled.yaml"
grep -Fq 'value: "http://$(DEMO_DOOP_RUSTFS_SERVICE_HOST):9000"' "$render_dir/bundled.yaml"
grep -q 'name: DATABASE_URL' "$render_dir/postgres.yaml"
grep -q 'host: "doop.example.com"' "$render_dir/postgres.yaml"
grep -q 'name: ACCESS_KEY_ID' "$render_dir/external.yaml"
grep -q 'claimName: shared-claim' "$render_dir/existing-claim.yaml"
grep -q 'port: 8080' "$render_dir/existing-claim.yaml"
grep -Fq 'value: "http://$(RUSTFS_SERVICE_HOST):9000"' "$render_dir/rustfs.yaml"

if grep -q '^kind: PersistentVolumeClaim$' "$render_dir/external.yaml"; then
  printf 'The external-only example created an unexpected PersistentVolumeClaim\n' >&2
  exit 1
fi
if grep -q 'claimName: demo-doop-postgres-data' "$render_dir/postgres.yaml" ||
   grep -q 'claimName: demo-doop-rustfs-data' "$render_dir/rustfs.yaml"; then
  printf 'An external backend left its bundled backend enabled\n' >&2
  exit 1
fi

reject() {
  local error=$1 output
  shift
  if output=$(helm template demo "$chart" "$@" 2>&1); then
    printf 'Expected rendering to fail with %s\n' "$error" >&2
    return 1
  fi
  grep -Fq "$error" <<< "$output"
}
reject 'external PostgreSQL requires' --set database.mode=external
reject 'enable persistence for local asset storage' --set storage.type=local
reject 'storage.s3.bucket is required' --set storage.s3.bucket=
reject 'chart-managed or duplicate variable: DATABASE_URL' --set 'doop.extraEnv[0].name=DATABASE_URL,doop.extraEnv[0].value=wrong'
reject 'runtime Secret demo-doop-runtime is missing' --is-upgrade
reject 'runtime Secret demo-doop-runtime is missing' --set postgresql.persistence.existingClaim=reused
reject 'bundled PostgreSQL requires major 18' --is-upgrade \
  --set credentials.existingSecret=doop-runtime,postgresql.image.tag=19.0-alpine,postgresql.image.digest=
