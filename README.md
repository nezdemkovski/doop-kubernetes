![The Doop and Kubernetes logos beside the title Doop on Kubernetes](.github/assets/banner.png)

# Doop on Kubernetes

[![Chart tests](https://github.com/nezdemkovski/doop-kubernetes/actions/workflows/ci.yml/badge.svg)](https://github.com/nezdemkovski/doop-kubernetes/actions/workflows/ci.yml)
[![Helm chart releases](https://img.shields.io/github/v/release/nezdemkovski/doop-kubernetes?label=Helm%20chart)](https://github.com/nezdemkovski/doop-kubernetes/releases)

A community-maintained Helm chart for [Doop](https://github.com/doop-design/doop), a collaborative design canvas with a built-in MCP server.

The default install runs Doop, PostgreSQL and RustFS in one Helm release. PostgreSQL and RustFS use separate persistent volumes. The chart generates credentials, creates a private bucket and gives Doop a database-owner role and a bucket-scoped S3 account. You can connect external PostgreSQL and S3 independently.

## Quick start

You'll need Kubernetes 1.28+, Helm 3+, a Linux amd64 node for the default Doop image, and a default StorageClass that can provision two ReadWriteOnce PVCs. The default claim sizes are 5 GiB for PostgreSQL and 10 GiB for RustFS.

```bash
helm repo add doop https://nezdemkovski.github.io/doop-kubernetes
helm repo update
helm install doop doop/doop \
  --namespace doop --create-namespace --wait --timeout 10m

kubectl -n doop port-forward svc/doop 4400:4400
```

Open [http://localhost:4400](http://localhost:4400) to create an account. For local MCP clients, use `http://localhost:4400/mcp`. The app, PostgreSQL and RustFS Services are ClusterIP by default. RustFS serves its S3 API inside the cluster.

Run `helm test doop -n doop --logs` to check the app Service from Kubernetes. For repeatable installs, choose an exact chart version with `helm search repo doop/doop --versions` and pass it with `--version`.

## Deployment options

| Setup | Database | Assets | Example |
| --- | --- | --- | --- |
| Default | Bundled PostgreSQL | Bundled RustFS | Quick start above |
| Bring your database | External PostgreSQL | Bundled RustFS | [postgres.yaml](examples/postgres.yaml) |
| Bring your bucket | Bundled PostgreSQL | External S3-compatible service | [rustfs.yaml](examples/rustfs.yaml) |
| Bring both | External PostgreSQL | External S3-compatible service | [postgres-s3.yaml](examples/postgres-s3.yaml) |

### Expose Doop over HTTPS

Set `doop.publicURL` to the canonical origin (for example, `https://doop.example.com`). Set `ingress.enabled: true`, configure the Ingress class and set `ingress.tlsSecretName` if that Ingress terminates TLS. Kubernetes needs an Ingress controller and the matching TLS Secret or certificate automation. A Gateway or reverse proxy can route to the app Service instead. Forward the root path and allow WebSocket upgrades at `/ws`.

For an internet-facing instance, configure SMTP for email verification and password resets. Use `SIGNUP_EMAIL_DOMAINS` to restrict registration when appropriate. Keep `SECRETS_ENCRYPTION_KEYS` in your Secret manager if you provide your own authentication Secret and users will store model-provider credentials. [Example production settings](examples/postgres-s3.yaml) · [Doop self-hosting guide](https://doop.design/docs/self-hosting)

### External PostgreSQL

Set `database.mode: external` and reference a Secret with the database URI through `database.existingSecret`. The default key is `DATABASE_URL`. If you already set `doop.existingSecret`, you can keep both keys in that Secret.

Use a dedicated database and a role that owns it. Doop applies migrations on startup. Include the appropriate TLS parameters in the URI when your database requires TLS. [Example with bundled RustFS](examples/postgres.yaml)

### External S3 or RustFS

Set `storage.type: s3` and configure an existing private bucket and region. Supply static credentials via a Secret with `ACCESS_KEY_ID` and `SECRET_ACCESS_KEY`, or let the AWS SDK use its default credential chain. Grant access only to the Doop bucket. The app proxies asset reads, so keep the bucket private.

For AWS S3, leave `storage.s3.endpoint` empty. For a compatible provider, set the endpoint and use the addressing style supported by that endpoint and the Doop SDK. For a path-style-only RustFS instance in the same namespace, set `storage.s3.serviceName` to its IPv4 ClusterIP Service and `storage.s3.servicePort` to its S3 port (usually 9000). Install the Service before Doop so Kubernetes can pass its IP to the pod. For an instance in another namespace, supply its IPv4 Service URL as `storage.s3.endpoint` or configure virtual-host addressing on the storage endpoint. [RustFS example](examples/rustfs.yaml) · [RustFS Helm guide](https://docs.rustfs.com/en/installation/cloud-native)

When moving an existing installation, bring over the database and asset objects together. Switching chart values alone does not copy their contents.

### Canvas actors

Actors are off by default. Doop 0.20.0 supports [canvas actors](https://github.com/doop-design/doop/pull/913).
Starting with chart 0.1.4, the app and bundled runtime use one image pinned by digest.
They run in separate Deployments. The app starts Node and the runtime starts Bun.
The runtime keeps its own SQLite claim and the same project ID and key on upgrade.

The standalone community runtime from 0.1.3 is retired. For bundled actors,
use 0.1.4 or newer for installs and recovery. To upgrade from 0.1.3, pass your existing configuration with the new chart defaults.
Remove old image pins from your values to pick up the unified build. Avoid
`--reuse-values` when switching images as it retains the previous defaults.
An explicit `actors.image` (repository, tag and digest) selects a legacy standalone
image with its own entrypoint. For a custom unified build, override only `image`.

Replace the example hostname and TLS Secret in [actors.yaml](examples/actors.yaml).
Bundled actors use `doop.publicURL` by default. With the app Ingress enabled, the same hostname
and certificate serve both WebSockets. Doop calls the runtime internally over ClusterIP on port 7100.

| Public path | Backend |
| --- | --- |
| `/v1/socket` (exact) | `<fullname>-actors:7100` |
| Everything else, including `/ws` | Doop app Service |

Both browsers and the Doop pod need access to the public WebSocket URL. With a tunnel or your
own reverse proxy, put the exact socket rule before the app catch-all. Preserve the upgrade and
query string, keep ticket keys out of access logs and allow the proxy to reach port 7100.
Keep the runtime's management API private. Port-forwarding only the app Service bypasses this route.

To use another host, set `actors.publicURL` to its HTTPS origin and optionally set
`actors.ingress.tlsSecretName`. To manage the socket route separately, set `actors.ingress.enabled: false`.

| Settings | What Helm runs |
| --- | --- |
| `actors.enabled: false` | No actor workload, Service or actor environment variables |
| `enabled: true`, `mode: bundled` | One Recreate deployment with a dedicated SQLite volume, shared key and project ID (default `default`) |
| `enabled: true`, `mode: external` | A connection to an existing runtime running the matching CanvasActor |

Bundled mode uses the [single-machine runtime](https://github.com/TerseAI/durable-actors/blob/v0.26.2/docs/self-hosting-one-machine.md).
Run only trusted actor code. Actors share one container and do not provide high availability.
On a fresh install Helm adds the actor key to the retained runtime Secret. For upgrades enabling actors for the first time,
GitOps rendering or a reused claim, supply `actors.existingSecret` with a random `DURABLE_ACTORS_API_KEY`.
Use `actors.persistence.existingClaim` to bring your own volume.

External mode requires `actors.controlPlaneURL` (HTTPS), `actors.projectID` and `actors.existingSecret`
with the same key name. It creates no runtime resources.

`actors.signupCap: 0` disables automatic enrollment. To try one account, run `bun run flags enable canvas-actors editor@example.com`
from the matching upstream checkout against the same database. A positive cap counts all enrolled accounts,
including manual enrollments. Existing canvases stay in place.

Back up the runtime alongside PostgreSQL and assets. Lowering the cap leaves enrolled accounts active.
Before disconnecting the runtime or rolling back Doop, stop writes and follow the
[upstream move-back procedure](https://github.com/doop-design/doop/blob/e3f38877d700c7bc2532443c0b515b4647af3e9c/README.md#optional-canvas-actors)
for every affected account. Keep the same runtime and credentials available until migration is verified.

## Configuration

| Value | Default | Purpose |
| --- | --- | --- |
| `doop.publicURL` | `http://localhost:4400` | Canonical origin used by the browser and OAuth |
| `doop.existingSecret` | Empty | Override the generated authentication key with a pre-provisioned Secret |
| `doop.extraEnv` | `[]` | Extra Kubernetes environment entries, including Secret references |
| `database.mode` | `bundled` | Deploy PostgreSQL or use `external` |
| `database.existingSecret` | Same as `doop.existingSecret` when set | Secret containing the external database URI |
| `storage.type` | `bundled` | Deploy RustFS, use external `s3`, or store assets on a `local` PVC |
| `storage.s3.bucket` | `doop-assets` | The bucket Doop uses |
| `postgresql.persistence.size` | `5Gi` | Size of the bundled database claim |
| `rustfs.persistence.size` | `10Gi` | Size of the bundled object storage claim |
| `persistence.enabled` | `false` | Enable the app PVC for `storage.type: local` |
| `credentials.existingSecret` | Empty | Pre-provision the credentials otherwise generated by Helm |
| `ingress.enabled` | `false` | Create an Ingress for the hostname in `doop.publicURL` |
| `image.repository`, `image.tag`, `image.digest` | Community image for the chart's app version | Override all three when using a custom image |
| `nodeSelector` | `kubernetes.io/arch: amd64` | Schedule the app on nodes supported by the selected image |

See [values.yaml](charts/doop/values.yaml) for all settings. For each bundled backend, `persistence.storageClass` selects the StorageClass and `persistence.existingClaim` selects a pre-provisioned claim.

### Credentials and GitOps

Helm creates a Secret named `<release-fullname>-runtime` on a fresh install and reuses its values on upgrades. An upgrade or install using existing claims requires the original credentials. Restore the Secret or use `credentials.existingSecret` if a required key is missing. For offline rendering or GitOps, provision the keys used by your setup and configure `credentials.existingSecret` before installing.

| Component | Secret keys |
| --- | --- |
| Doop, when `doop.existingSecret` is unset | `BETTER_AUTH_SECRET`, `SECRETS_ENCRYPTION_KEYS` |
| Bundled PostgreSQL | `POSTGRES_PASSWORD`, `DOOP_DATABASE_PASSWORD` |
| Bundled RustFS | `RUSTFS_ACCESS_KEY`, `RUSTFS_SECRET_KEY`, `ACCESS_KEY_ID`, `SECRET_ACCESS_KEY` |

Generate distinct credentials. Use a URL-safe value for `DOOP_DATABASE_PASSWORD` because Doop receives it in a PostgreSQL URI. Write `SECRETS_ENCRYPTION_KEYS` as `k1:<base64 of 32 random bytes>`. Coordinate database password rotations with the PostgreSQL roles before restarting Doop. Changing the auth secret invalidates sessions and agent tokens.

## Upgrades and backups

See [GitHub Releases](https://github.com/nezdemkovski/doop-kubernetes/releases) for published charts. [Chart metadata](charts/doop/Chart.yaml) records the app version and upstream revision.

The bundled backends each run one replica. Use external PostgreSQL and S3 services when you need high availability, independent scaling or point-in-time recovery. Arrange regular backups of the database, assets and runtime Secret. A retained PVC protects ordinary uninstall workflows. The [backup and recovery guide](docs/backup-restore.md) covers an off-cluster archive and recovery into a clean environment.

Review the [upstream release notes](https://github.com/doop-design/doop/releases) before changing app versions. Back up the database and assets together, and rehearse migrations on a copy when the data matters. Doop uses one replica and a `Recreate` rollout because collaboration rooms and upload tickets live in memory. Expect a short interruption during upgrades. Helm rollback restores Kubernetes manifests. An incompatible migration requires recovering a compatible database backup. Plan a separate migration to change the bundled PostgreSQL major.

Uninstall with `helm uninstall doop -n doop`. Reuse retained PVCs and the runtime Secret on a fresh install with the corresponding `existingClaim` and `credentials.existingSecret` settings. Deleting the namespace deletes its PVCs and Secrets.

## Contributing

Open an issue or pull request for packaging, documentation and Kubernetes integration. If the problem also happens with upstream Docker Compose, report it in [Doop](https://github.com/doop-design/doop/issues). See [CONTRIBUTING.md](CONTRIBUTING.md) for local tests and release steps.

The chart and repository tooling use [Apache-2.0](LICENSE). The Doop image is built from the unmodified upstream [AGPL-3.0 source](https://github.com/doop-design/doop) with the [community Dockerfile](Dockerfile). The [chart metadata](charts/doop/Chart.yaml) records the exact source revision. This project is maintained independently of Doop.

Banner artwork uses the [Doop logo](https://doop.design/logo.png) and the [official Kubernetes logo](https://github.com/cncf/artwork/tree/main/projects/kubernetes).
