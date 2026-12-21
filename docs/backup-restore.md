# Backup and restore

A recoverable Doop backup has three parts: PostgreSQL, the asset bucket and the runtime credentials. Record the chart version, app image digest, public URL and backend versions alongside the backup. Store the archive encrypted outside the cluster and manage its decryption key separately.

## Take a consistent backup

1. Schedule a maintenance window and pause writes by stopping the Doop Deployment. Keep PostgreSQL and S3 running. Pause reconciliation if your GitOps controller would immediately restore the replica. Quiesce any other database or bucket writers.
2. Export PostgreSQL in custom format with `pg_dump -Fc`. For the default release name and bundled database, the command is below. Use the database provider's snapshot or PITR tooling when it is your recovery source.
3. Copy the contents of the private bucket to the backup store with your S3 client. With RustFS, `rc mirror <source-alias>/doop-assets <backup-directory>` copies the current objects. Use provider backups when you need object history or other bucket settings. For `storage.type: local`, back up the mounted assets directory instead.
4. Save the original Secret data from your Secret manager or from `doop-runtime` for the default bundled installation. Include credentials managed separately, including the Doop authentication and encryption keys.
5. Check that the archive and decryption key are independently retrievable, then resume Doop. Treat backups as sensitive even when files are on a private volume.

```bash
kubectl --context "$context" -n "$namespace" exec deployment/doop-postgres -- \
  pg_dump -U doop -d doop -Fc > "$private_backup_dir/database.dump"
```

The example writes into an operator-provided private directory. Use restrictive file permissions and encrypt or remove plaintext exports after packaging.

## Restore into an isolated environment

1. Provision clean PostgreSQL and object storage with the original versions. Restore the original Secret in the target namespace and set `credentials.existingSecret` to its name. For external services, point the restored application to the target endpoints and credentials. Preserve `BETTER_AUTH_SECRET` and every encryption key needed to decrypt stored values.
2. Keep the target app stopped during data import. The default chart can first initialize the database role and private bucket. After initial setup, stop Doop and prepare a fresh empty database owned by the Doop role before restoring a full logical archive. Use an isolated namespace and target database, since replacing a database discards its existing contents.
3. Restore the logical archive as the Doop database owner, using `pg_restore --no-owner --no-acl --single-transaction --exit-on-error`. Restore the bucket objects under the same object keys and provision the bucket policy and scoped application account using the chart or your storage provider.
4. Start the same Doop version that created the backup. Check that a user can sign in, open a known canvas and retrieve a known upload. Check that a saved encrypted value can still be read. Restore to a new endpoint until you have verified these checks.

The kind smoke test performs this recovery in a fresh namespace from an encrypted archive, compares the Secret data, reads an existing canvas and object, and decrypts a fixture with the restored key. It uses synthetic data and intentionally removes the source test Secret to exercise the guard.

## Bundled canvas actors

The database and bucket backups alone cannot recover actor canvases. Stop the application first,
then stop the actor deployment and snapshot its entire PVC alongside the database, assets and the
runtime Secret (plus any external Secrets). Store a copy off the node. Restore the same project ID, runtime image, volume and key
before starting Doop. Verify a known actor frame and a WebSocket edit on an isolated restore.

Disabling actors removes the workload. Helm keeps the generated Secret and, with the default
`actors.persistence.retain: true`, the PVC. To stop enrollment use `signupCap: 0` and disable the
account flags. Before disabling the runtime, [move actor data back](../README.md#canvas-actors-preview)
or keep the original runtime available to the app in external mode.

## Upgrade boundaries

For an app upgrade, rehearse the target Doop version against an isolated restore before changing the live release. Doop applies migrations on startup. If an incompatible migration has run, recovery requires a matching database backup as well as the previous application image.

The bundled PostgreSQL image must stay on major 18 until the chart supplies a migration path. To change major, create a separate PostgreSQL database on the new major, migrate and validate a copy, then switch the release to external PostgreSQL using its Secret reference. Preserve the original storage until you have verified the target. For a bucket or S3 endpoint change, copy the objects before switching and verify existing asset URLs through Doop.

- [Doop self-hosting and backups](https://doop.design/docs/self-hosting#upgrades-and-backups)
- [PostgreSQL major upgrades](https://www.postgresql.org/docs/18/upgrading.html)
- [Supabase community PostgreSQL upgrade and rollback scripts](https://github.com/supabase-community/supabase-kubernetes/tree/main/charts/supabase/scripts)
