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

# Upgrades reusing values from 0.1.2 can omit the actors section entirely.
helm template demo "$chart" --is-upgrade --set actors=null,credentials.existingSecret=doop-runtime > "$render_dir/legacy.yaml"

actors=(--set actors.enabled=true,actors.controlPlaneURL=https://actors.example.com,actors.projectID=design,actors.existingSecret=doop-actors)
if grep -Eq 'DURABLE_ACTORS_|CANVAS_ACTORS_' "$render_dir/bundled.yaml" "$render_dir/legacy.yaml"; then
  echo 'Unexpected actor configuration in the default deployment' >&2
  exit 1
fi
helm template demo "$chart" "${actors[@]}" > "$render_dir/actors.yaml"
grep -A1 'name: DURABLE_ACTORS_CONTROL_PLANE_URL' "$render_dir/actors.yaml" | grep -Fq 'value: "https://actors.example.com"'
grep -A1 'name: DURABLE_ACTORS_PROJECT_ID' "$render_dir/actors.yaml" | grep -Fq 'value: "design"'
grep -A4 'name: DURABLE_ACTORS_API_KEY' "$render_dir/actors.yaml" | grep -Fq 'name: "doop-actors"'
grep -Fq 'key: DURABLE_ACTORS_API_KEY' "$render_dir/actors.yaml"
grep -A1 'name: CANVAS_ACTORS_SIGNUP_CAP' "$render_dir/actors.yaml" | grep -Fq 'value: "0"'
reject 'actor-capable Doop image' "${actors[@]}" --set image.tag=custom,image.digest=sha256:885026f8275f08bb0dde841621367919975311caa29e0bd8d5d936b426b6d662
reject 'actor-capable Doop image' "${actors[@]}" --set image.digest=,image.tag=0.19.0
reject 'actors.controlPlaneURL' "${actors[@]}" --set actors.controlPlaneURL=
reject 'actors.projectID' "${actors[@]}" --set actors.projectID=
reject 'actors.existingSecret' "${actors[@]}" --set actors.existingSecret=
reject 'controlPlaneURL' "${actors[@]}" --set actors.controlPlaneURL=https://actors.example.com/path
reject 'signupCap' "${actors[@]}" --set actors.signupCap=-1
reject 'duplicate variable: DURABLE_ACTORS_SECRET' "${actors[@]}" \
  --set 'doop.extraEnv[0].name=DURABLE_ACTORS_SECRET,doop.extraEnv[0].value=wrong'
helm template demo "$chart" "${actors[@]}" --set actors.signupCap=12 > "$render_dir/signup.yaml"
grep -A1 'name: CANVAS_ACTORS_SIGNUP_CAP' "$render_dir/signup.yaml" | grep -Fq 'value: "12"'
helm template demo "$chart" --set 'doop.extraEnv[0].name=CANVAS_ACTORS_SIGNUP_CAP,doop.extraEnv[0].value=custom' > "$render_dir/manual.yaml"
grep -q 'name: CANVAS_ACTORS_SIGNUP_CAP' "$render_dir/manual.yaml"

bundled=(-f examples/actors.yaml)
helm template demo "$chart" "${bundled[@]}" > "$render_dir/runtime.yaml"
helm template demo "$chart" "${bundled[@]}" --set image.repository=custom/doop,image.tag=test,image.digest= > "$render_dir/unified.yaml"
[[ $(grep -c 'image: "custom/doop:test"' "$render_dir/unified.yaml") -ge 3 ]]
grep -Fq 'value: /data/state' "$render_dir/unified.yaml"
grep -Fq 'value: actors/actor.ts' "$render_dir/unified.yaml"
helm template demo "$chart" "${bundled[@]}" --set actors.image.repository=legacy/actors,actors.image.tag=old,actors.image.digest= > "$render_dir/legacy-runtime.yaml"
grep -Fq 'image: "legacy/actors:old"' "$render_dir/legacy-runtime.yaml"
if grep -q 'DURABLE_ACTORS_ENTRYPOINT' "$render_dir/legacy-runtime.yaml"; then
  echo 'Standalone actor image should keep its own entrypoint' >&2
  exit 1
fi
grep -Fq 'value: "http://demo-doop-actors:7100"' "$render_dir/runtime.yaml"
grep -A1 'name: DURABLE_ACTORS_PUBLIC_URL' "$render_dir/runtime.yaml" | grep -Fq 'value: "https://doop.example.com"'
grep -A5 'path: /v1/socket' "$render_dir/runtime.yaml" | grep -Fq 'name: demo-doop-actors'
grep -A1 'path: /v1/socket' "$render_dir/runtime.yaml" | grep -Fq 'pathType: Exact'
[[ $(grep -c ' - host:' "$render_dir/runtime.yaml") == 1 ]]
helm template demo "$chart" "${bundled[@]}" --set actors.publicURL=https://actors.example.com,actors.ingress.tlsSecretName=actors-tls > "$render_dir/split.yaml"
grep -A3 'host: "actors.example.com"' "$render_dir/split.yaml" | grep -Fq 'path: /v1/socket'
grep -Fq 'secretName: "actors-tls"' "$render_dir/split.yaml"
grep -Fq 'claimName: demo-doop-actors-data' "$render_dir/runtime.yaml"
grep -Fq 'name: DURABLE_ACTORS_SECRET' "$render_dir/runtime.yaml"
helm template demo "$chart" "${bundled[@]}" --set actors.enabled=false > "$render_dir/off.yaml"
if grep -Eq 'demo-doop-actors|actors.example.com|DURABLE_ACTORS_' "$render_dir/off.yaml" ||
   grep -q 'templates/actors.yaml' "$render_dir/actors.yaml"; then
  echo 'Bundled runtime leaked into disabled or external mode' >&2
  exit 1
fi
helm template demo "$chart" "${bundled[@]}" --set actors.persistence.existingClaim=shared-actors,actors.existingSecret=keys,credentials.existingSecret=runtime > "$render_dir/reuse.yaml"
grep -q 'claimName: shared-actors' "$render_dir/reuse.yaml"
reject 'runtime Secret demo-doop-runtime is missing' "${bundled[@]}" \
  --set actors.persistence.existingClaim=shared-actors,actors.existingSecret=keys,database.mode=external,database.existingSecret=db,storage.type=s3
reject 'shared actor Ingress' "${bundled[@]}" --set actors.ingress.tlsSecretName=extra
reject 'reachable by Doop' "${bundled[@]}" --set actors.publicURL=http://localhost:7100
reject 'only for external' "${bundled[@]}" --set actors.controlPlaneURL=https://other.example.com
reject 'nameOverride conflicts' "${bundled[@]}" --set nameOverride=doop-actors
