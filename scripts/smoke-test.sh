#!/usr/bin/env bash
set -euo pipefail

context=${1:?Pass the name of a disposable kind context}
[[ $context == kind-* ]] || { printf 'Smoke tests require a kind cluster\n' >&2; exit 1; }

namespace=doop-chart-test
kube=(kubectl --context "$context" --namespace "$namespace")
helm_test=(helm --kube-context "$context" --namespace "$namespace")
chart=charts/doop
base=http://localhost:4400
values=()
if [[ -n ${DOOP_TEST_VALUES:-} ]]; then values=(-f "$DOOP_TEST_VALUES"); fi

kubectl --context "$context" create namespace "$namespace"
# Admission checks the three workloads and the Helm test against Restricted.
kubectl --context "$context" label namespace "$namespace" pod-security.kubernetes.io/enforce=restricted

"${helm_test[@]}" install doop "$chart" "${values[@]}" --wait --timeout 7m
"${helm_test[@]}" test doop --logs --timeout 2m
read -r canvas_id asset_path < <(
  "${kube[@]}" exec -i deployment/doop -- node --input-type=module - "$base" < scripts/smoke-test.mjs
)

# A Helm upgrade must preserve runtime credentials; a replacement of every
# backend pod must preserve the canvas and the uploaded asset independently.
secret_digest() {
  "${kube[@]}" get secret doop-runtime -o jsonpath='{.data}' | shasum -a 256
}
before=$(secret_digest)
"${helm_test[@]}" upgrade doop "$chart" "${values[@]}" --wait --timeout 7m
after=$(secret_digest)
[[ "$before" == "$after" ]]
"${kube[@]}" rollout restart deployment/doop-postgres deployment/doop-rustfs deployment/doop
for deployment in doop-postgres doop-rustfs doop; do
  "${kube[@]}" rollout status "deployment/$deployment" --timeout=5m
done
"${kube[@]}" exec -i deployment/doop -- node --input-type=module - "$base" --after-restart "$canvas_id" "$asset_path" < scripts/smoke-test.mjs

# Use the already-running infrastructure as external services for a second
# release, with a different PostgreSQL database and no chart-created backends.
"${kube[@]}" exec deployment/doop-postgres -- psql -U postgres -d doop -XAt -v ON_ERROR_STOP=1 \
  -c 'CREATE DATABASE doop_external OWNER doop;'
db_password=$("${kube[@]}" get secret doop-runtime -o jsonpath='{.data.DOOP_DATABASE_PASSWORD}' | base64 --decode)
"${kube[@]}" create secret generic external-postgres \
  --from-literal="DATABASE_URL=postgres://doop:$db_password@doop-postgres:5432/doop_external"
"${helm_test[@]}" install external-doop "$chart" "${values[@]}" --wait --timeout 5m \
  --set database.mode=external,database.existingSecret=external-postgres \
  --set storage.type=s3,storage.s3.serviceName=doop-rustfs,storage.s3.existingSecret=doop-runtime
"${helm_test[@]}" test external-doop --logs --timeout 2m
"${kube[@]}" exec -i deployment/external-doop -- node --input-type=module - "$base" < scripts/smoke-test.mjs
"${kube[@]}" exec deployment/doop-postgres -- psql -U postgres -d doop_external -XAt -v ON_ERROR_STOP=1 \
  -c "SELECT to_regclass('public.canvases');" | grep -Fxq canvases
deployments=$("${kube[@]}" get deployment -l app.kubernetes.io/instance=external-doop -o name)
[[ "$deployments" == deployment.apps/external-doop ]]

scripts/recovery-test.sh "$context" "$canvas_id" "$asset_path"
