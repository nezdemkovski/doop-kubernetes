# Doop on Kubernetes

This repository ships a community Helm chart. The Doop application and its database migrations live in the upstream [Doop repository](https://github.com/doop-design/doop).

## Repository layout

- `charts/doop/` contains the chart, defaults, values schema, Kubernetes templates, and backend startup scripts.
- `examples/` contains install values for external PostgreSQL and S3. Keep the two backend choices independent.
- `scripts/lint.sh` verifies rendering and invalid configurations. `scripts/smoke-test.sh` exercises installation, upgrade, and recovery.
- [CONTRIBUTING.md](CONTRIBUTING.md) documents local testing and publishing. [Backup and restore](docs/backup-restore.md) covers data migration and recovery.

## Chart changes

- Keep Doop at one replica with `Recreate`. Collaboration rooms and upload tickets live in its process.
- Generate runtime credentials only on a fresh install with clean storage. Preserve existing Secret values on upgrade, including the encryption keys. Use Secret references for external services and keep example credentials out of Git.
- Preserve the PostgreSQL and RustFS claims by default. Keep the bundled PostgreSQL major guard in both Helm validation and container startup. Read [Backup and restore](docs/backup-restore.md#upgrade-boundaries) before changing a backend major, a storage layout, or a bucket.
- Keep changed values aligned across `values.yaml`, `values.schema.json`, and the relevant examples. Use `Chart.yaml` for chart and app versions and the upstream revision. Use `values.yaml` for image pins.

## Verify and release

- Run `scripts/lint.sh` for chart changes. For changes to startup, credentials, persistent data, or upgrades, also run `scripts/smoke-test.sh kind-doop-chart` on a disposable kind cluster. The recovery test removes a fixture Secret and replaces a fixture database.
- For release work, follow [CONTRIBUTING.md](CONTRIBUTING.md#publish-a-chart). Review upstream migrations and compatibility before updating Doop. Push release tags only when publication is authorized.
