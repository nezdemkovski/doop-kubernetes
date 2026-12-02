# Doop Helm chart

Run the Doop collaborative design canvas and MCP server on Kubernetes with PostgreSQL and RustFS. The default install generates credentials, provisions two PVCs and creates a private S3 bucket.

Set `database.mode: external` to use your PostgreSQL server. Set `storage.type: s3` to use your S3-compatible bucket. You can change these independently.

See the [installation guide and examples](https://github.com/nezdemkovski/doop-kubernetes#quick-start) for the full setup.
