#!/bin/sh
set -eu

export RC_CONFIG_DIR=/tmp/rc
ready=false
for attempt in $(seq 1 90); do
  if rc alias set local "$RUSTFS_URL" "$RUSTFS_ACCESS_KEY" "$RUSTFS_SECRET_KEY" --bucket-lookup path --region "$REGION" >/dev/null 2>&1 &&
    rc bucket create "local/$BUCKET" --ignore-existing >/dev/null 2>&1; then
    ready=true
    break
  fi
  sleep 2
done
if [ "$ready" != true ]; then
  echo "Bundled RustFS did not become ready with the configured administrative credentials." >&2
  exit 1
fi

rc admin policy create local doop-assets /bootstrap/policy.json
rc admin user add local "$ACCESS_KEY_ID" "$SECRET_ACCESS_KEY"
rc admin policy attach local doop-assets --user "$ACCESS_KEY_ID"
