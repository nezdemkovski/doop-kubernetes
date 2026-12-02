# Contributing to Doop on Kubernetes

Keep chart behavior close to upstream Doop. Chart changes should work on a stock cluster without an operator-specific dependency. Use Secret references to configure credentials and use example hostnames in documentation.

## Test a change

From the repository root:

```bash
scripts/lint.sh
kind create cluster --name doop-chart
scripts/smoke-test.sh kind-doop-chart
kind delete cluster --name doop-chart
```

Use an amd64 kind node with a default StorageClass for the smoke test. The test runner requires Helm, kubectl, jq, OpenSSL and GnuPG. CI installs the full stack under Kubernetes Restricted Pod Security, exercises HTTP, MCP, RustFS uploads and Chromium, confirms credentials and data survive an upgrade and pod replacement, installs a second release with external PostgreSQL and S3, and restores an encrypted backup into a clean namespace. It also checks that Helm rejects a missing Secret, a missing key, and a bundled PostgreSQL major change. Run the scripts only against the disposable kind cluster. The renderer uses the Chromium shipped with the public image.

To rebuild the matching upstream image for debugging:

```bash
upstream_revision=$(helm show chart charts/doop | awk '$1 == "io.github.nezdemkovski/upstream-revision:" { gsub(/"/, "", $2); print $2 }')
test -n "$upstream_revision"
git clone https://github.com/doop-design/doop.git doop-upstream
git -C doop-upstream checkout --detach "$upstream_revision"
docker buildx build --platform linux/amd64 --load -t doop:local ./doop-upstream
```

## Publish an upstream Doop image

GitHub Actions in this repository builds the unmodified upstream Dockerfile for
`linux/amd64` and publishes it to the public `ghcr.io/nezdemkovski/doop` package.
The package grants this repository's Actions workflow write access.

After reviewing the upstream release and its migrations, dispatch `image.yml`
from `main` with the exact upstream version and commit. Use the digest from the
workflow summary when updating the chart. Retain the published tags and deploy
by digest. If GHCR accepted the image but the workflow stopped before writing
the summary, use `docker buildx imagetools inspect ghcr.io/nezdemkovski/doop:<version>`
to recover the top-level digest. Pull by that digest and verify the image's
`org.opencontainers.image.revision` and `org.opencontainers.image.version`
labels against the intended upstream release before pinning it.

## Publish a chart

1. Bump `version` in [Chart.yaml](charts/doop/Chart.yaml) for chart changes. When updating Doop, set `appVersion` and the upstream revision in `Chart.yaml` and pin the published image digest in `values.yaml`. Review upstream database migrations and changes relevant to existing clients.
2. Run the tests and merge to `main`.
3. Tag the release commit as `doop-<chart-version>`. Write an annotated tag with release notes, and push it. The release workflow packages the chart and checksum, publishes GitHub release assets, and rebuilds the public Helm repository index on GitHub Pages from released archives.

GitHub Pages uses GitHub Actions as its source. If the release archive is already published and the index needs rebuilding, run `gh workflow run release.yml --ref main`. This republishes the index from the existing release archives.
