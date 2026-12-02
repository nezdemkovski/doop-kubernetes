#!/bin/sh
set -eu

version=$(postgres --version)
version=${version#postgres (PostgreSQL) }
major=${version%%.*}
if [ "$major" != "$DOOP_POSTGRES_MAJOR" ]; then
  printf 'Bundled PostgreSQL requires major %s, but the image reports %s.\n' "$DOOP_POSTGRES_MAJOR" "$version" >&2
  exit 1
fi

# Check both the current Docker image layout and older/common volume layouts.
# An unrelated PGDATA path would otherwise let initdb start with empty data.
for version_file in "$PGDATA/PG_VERSION" /var/lib/postgresql/PG_VERSION \
  /var/lib/postgresql/data/PG_VERSION /var/lib/postgresql/*/docker/PG_VERSION; do
  [ -f "$version_file" ] || continue
  if [ "$version_file" != "$PGDATA/PG_VERSION" ] || [ "$(cat "$version_file")" != "$major" ]; then
    printf 'PostgreSQL data at %s requires an explicit migration or restore.\n' "$version_file" >&2
    exit 1
  fi
done

exec docker-entrypoint.sh postgres
