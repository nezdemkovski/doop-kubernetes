#!/usr/bin/env bash
set -euo pipefail
umask 077

context=${1:?Pass the disposable kind context}
[[ $context == kind-* ]] || { printf 'Recovery tests require a kind cluster\n' >&2; exit 1; }
canvas_id=${2:?Pass a fixture canvas ID}
asset_path=${3:?Pass a fixture asset path}

source_ns=doop-chart-test
target_ns=doop-chart-restored
source_kube=(kubectl --context "$context" --namespace "$source_ns")
target_kube=(kubectl --context "$context" --namespace "$target_ns")
source_helm=(helm --kube-context "$context" --namespace "$source_ns")
target_helm=(helm --kube-context "$context" --namespace "$target_ns")
chart=charts/doop
values=()
if [[ -n ${DOOP_TEST_VALUES:-} ]]; then values=(-f "$DOOP_TEST_VALUES"); fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/plain" "$scratch/gnupg"
chmod 700 "$scratch/gnupg"
openssl rand -hex 32 > "$scratch/passphrase"
gpg_local=(gpg --no-options --homedir "$scratch/gnupg" --batch --yes --pinentry-mode loopback --no-symkey-cache --passphrase-fd 3)

# Use the same CLI image as the installed chart and its bucket-scoped credentials.
helper_image=$("${source_kube[@]}" get deployment doop -o 'jsonpath={.spec.template.spec.initContainers[?(@.name=="rustfs-bootstrap")].image}')
start_s3_helper() {
  local namespace=$1
  kubectl --context "$context" -n "$namespace" apply -f - <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: backup-client
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    runAsGroup: 1000
    fsGroup: 1000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: rc
      image: $helper_image
      command: ["/bin/sh", "-ec"]
      args:
        - |
          rc alias set local http://doop-rustfs:9000 "\$ACCESS_KEY_ID" "\$SECRET_ACCESS_KEY" --bucket-lookup path >/dev/null
          mkdir -p /tmp/objects
          exec sleep 3600
      env:
        - name: HOME
          value: /tmp
        - name: ACCESS_KEY_ID
          valueFrom:
            secretKeyRef: {name: doop-runtime, key: ACCESS_KEY_ID}
        - name: SECRET_ACCESS_KEY
          valueFrom:
            secretKeyRef: {name: doop-runtime, key: SECRET_ACCESS_KEY}
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities: {drop: ["ALL"]}
      volumeMounts:
        - {name: tmp, mountPath: /tmp}
  volumes:
    - name: tmp
      emptyDir: {}
YAML
  kubectl --context "$context" -n "$namespace" wait pod/backup-client --for=condition=Ready --timeout=2m
}

stop_doop() {
  local namespace=$1 release=$2 pods pod
  local kube=(kubectl --context "$context" --namespace "$namespace")
  pods=$("${kube[@]}" get pod -l app.kubernetes.io/instance="$release",app.kubernetes.io/name=doop,pod-template-hash -o name)
  "${kube[@]}" scale "deployment/$release" --replicas=0
  while IFS= read -r pod; do
    if [[ -n "$pod" ]]; then "${kube[@]}" wait "$pod" --for=delete --timeout=2m; fi
  done <<< "$pods"
}

reject_helm() {
  local expected=$1 output
  shift
  if output=$("$@" 2>&1) || ! grep -Fq "$expected" <<< "$output"; then
    printf 'Expected Helm to reject this operation with %s\n' "$expected" >&2
    return 1
  fi
  printf 'Helm rejected %s\n' "$expected"
}

# Exercise the deployed key before exporting it. Save only synthetic ciphertext.
"${source_kube[@]}" exec deployment/doop -c doop -- node --input-type=module -e \
  'import { isSealed, seal } from "./server/secretBox.ts"; const value = seal("recovery-fixture"); if (!isSealed(value)) process.exit(1); console.log(value)' \
  > "$scratch/plain/sealed-fixture"
stop_doop "$source_ns" external-doop
stop_doop "$source_ns" doop
"${source_kube[@]}" exec deployment/doop-postgres -- pg_dump -U doop -d doop -Fc > "$scratch/plain/database.dump"
"${source_kube[@]}" get secret doop-runtime -o json | jq '{
  apiVersion, kind, type, data, metadata: {name: .metadata.name}
}' > "$scratch/plain/runtime.json"
start_s3_helper "$source_ns"
"${source_kube[@]}" exec backup-client -- rc mirror local/doop-assets /tmp/objects >&2
"${source_kube[@]}" exec backup-client -- tar -C /tmp/objects -cf - . > "$scratch/plain/bucket.tar"
"${source_kube[@]}" exec backup-client -- sh -ec 'cd /tmp/objects; find . -type f -exec sha256sum {} + | LC_ALL=C sort' \
  > "$scratch/plain/bucket.sha256"
[[ -s "$scratch/plain/bucket.sha256" ]]
"${source_kube[@]}" delete pod backup-client --wait
tar -C "$scratch/plain" -cf - . | "${gpg_local[@]}" --symmetric --cipher-algo AES256 --output "$scratch/backup.tar.gpg" 3< "$scratch/passphrase"
rm -r "$scratch/plain"
mkdir "$scratch/restore"
"${gpg_local[@]}" --decrypt "$scratch/backup.tar.gpg" 3< "$scratch/passphrase" | tar -xf - -C "$scratch/restore"

# Negative tests use the source fixture after the recoverable archive exists.
reject_helm 'bundled PostgreSQL requires major 18' \
  "${source_helm[@]}" upgrade doop "$chart" "${values[@]}" --dry-run=server --hide-secret \
  --set postgresql.image.tag=19.0-alpine,postgresql.image.digest=
"${source_kube[@]}" patch secret doop-runtime --type=json --patch '[{"op":"remove","path":"/data/SECRETS_ENCRYPTION_KEYS"}]'
reject_helm 'runtime Secret doop-runtime is missing SECRETS_ENCRYPTION_KEYS' \
  "${source_helm[@]}" upgrade doop "$chart" "${values[@]}" --dry-run=server --hide-secret
"${source_kube[@]}" delete secret doop-runtime
reject_helm 'runtime Secret doop-runtime is missing' \
  "${source_helm[@]}" upgrade doop "$chart" "${values[@]}" --dry-run=server --hide-secret
reject_helm 'runtime Secret doop-runtime is missing' \
  "${source_helm[@]}" install reuse-doop "$chart" "${values[@]}" --dry-run=server --hide-secret --set fullnameOverride=doop

kubectl --context "$context" create namespace "$target_ns"
kubectl --context "$context" label namespace "$target_ns" pod-security.kubernetes.io/enforce=restricted
"${target_kube[@]}" create -f "$scratch/restore/runtime.json"
"${target_helm[@]}" install doop "$chart" "${values[@]}" --set credentials.existingSecret=doop-runtime --wait --timeout 7m
stop_doop "$target_ns" doop

# Recreate only the fresh test database, so pg_restore replays a full archive
# into an empty database with exactly the chart's normal application owner.
"${target_kube[@]}" exec deployment/doop-postgres -- psql -U postgres -d template1 -X -v ON_ERROR_STOP=1 \
  -c 'DROP DATABASE doop;' -c 'CREATE DATABASE doop OWNER doop;'
"${target_kube[@]}" exec -i deployment/doop-postgres -- pg_restore -U doop -d doop --no-owner --no-acl \
  --single-transaction --exit-on-error < "$scratch/restore/database.dump"

start_s3_helper "$target_ns"
"${target_kube[@]}" exec -i backup-client -- tar -C /tmp/objects -xf - < "$scratch/restore/bucket.tar"
"${target_kube[@]}" exec backup-client -- rc mirror /tmp/objects local/doop-assets >&2
"${target_kube[@]}" exec backup-client -- sh -ec 'mkdir -p /tmp/recovered; rc mirror local/doop-assets /tmp/recovered >&2; cd /tmp/recovered; find . -type f -exec sha256sum {} + | LC_ALL=C sort' \
  > "$scratch/restored-bucket.sha256"
cmp "$scratch/restore/bucket.sha256" "$scratch/restored-bucket.sha256"
"${target_kube[@]}" delete pod backup-client --wait

restored_digest=$("${target_kube[@]}" get secret doop-runtime -o json | jq -cS '.data' | shasum -a 256)
backup_digest=$(jq -cS '.data' "$scratch/restore/runtime.json" | shasum -a 256)
[[ "$restored_digest" == "$backup_digest" ]]

"${target_kube[@]}" scale deployment/doop --replicas=1
"${target_kube[@]}" rollout status deployment/doop --timeout=5m
"${target_kube[@]}" exec -i deployment/doop -c doop -- node --input-type=module - http://localhost:4400 --after-restart "$canvas_id" "$asset_path" < scripts/smoke-test.mjs
"${target_kube[@]}" exec deployment/doop -c doop -- node --input-type=module -e \
  'import { open } from "./server/secretBox.ts"; if (open(process.argv[1]) !== "recovery-fixture") process.exit(1)' \
  "$(cat "$scratch/restore/sealed-fixture")"
printf 'Recovered the PostgreSQL dump, RustFS objects and Secret from the encrypted archive.\n'
