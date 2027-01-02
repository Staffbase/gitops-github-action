# 🚀 GitHub Action for GitOps

This GitHub Action can be used for our GitOps workflow. The GitHub Action will build and push the Docker image for your
service and deploys
the new version at your Kubernetes clusters.

## Requirement

When you want to use this GitHub Action your GitHub repository should have a `dev` and `master` / `main` branch and it
should use tags for
releases.

- For the `dev` branch we will change the files specified under `gitops-dev`.
- For the `master` / `main` branch we will change the files specified under `gitops-stage`.
- For a new tag the files under `gitops-prod` will be used.

This GitOps setup should be the default for all your repositories. However, if you have a special case, you can
leave `gitops-dev`, `gitops-stage` and `gitops-prod` undefined, then those steps will be skipped.

## Upgrading

### From v11 to v12

Images are now pushed with zstd-compressed layers instead of gzip (see [Layer compression](#layer-compression)).
Clients older than Docker Engine 23.0 or containerd 1.5 can't pull them. To keep gzip, set:

```yaml
with:
  docker-build-compression: 'gzip'
```

### From v8 to v9

The `docker-registry` input was renamed to `docker-registries` to support [pushing to multiple registries](#multiple-registries).
Rename it in your workflow; the value stays the same:

```diff
-- uses: Staffbase/gitops-github-action@v8
+- uses: Staffbase/gitops-github-action@v9
   with:
-    docker-registry: registry.example.com
+    docker-registries: registry.example.com
```

Workflows that never set `docker-registry` (and so used the default `registry.staffbase.com`) need no input changes;
only bump the action reference to `@v9`.

`docker-registry-api` no longer defaults to `https://registry.staffbase.com/v2/`. It is now derived from the first
`docker-registries` entry, so a custom registry no longer needs a matching `docker-registry-api`. An explicitly set
`docker-registry-api` keeps working as before.

## Usages

### Build, Push and Deploy Docker Image

```yaml
name: CD

on: [ push ]

jobs:
  ci-cd:
    name: Build, Push and Deploy

    runs-on: ubuntu-24.04

    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: GitOps (build, push and deploy a new Docker image)
        uses: Staffbase/gitops-github-action@v9
        with:
          docker-username: ${{ vars.HARBOR_USERNAME }}
          docker-password: ${{ secrets.HARBOR_PASSWORD }}
          docker-image: private/my-service
          gitops-token: ${{ secrets.GITOPS_TOKEN }}
          gitops-dev: |-
            clusters/customization/dev/mothership/my-service/my-service-helm.yaml spec.template.spec.containers.redbook.image
          gitops-stage: |-
            clusters/customization/stage/mothership/my-service/my-service-helm.yaml spec.template.spec.containers.redbook.image
          gitops-prod: |-
            clusters/customization/prod/mothership/my-service/my-service-helm.yaml spec.template.spec.containers.redbook.image
```

### Build and Push Docker Image

```yaml
name: CD

on: [ push ]

jobs:
  ci-cd:
    name: Build and Push

    runs-on: ubuntu-24.04

    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: GitOps (build and push a new Docker image)
        uses: Staffbase/gitops-github-action@v9
        with:
          docker-username: ${{ vars.HARBOR_USERNAME }}
          docker-password: ${{ secrets.HARBOR_PASSWORD }}
          docker-image: private/my-service
```

### Deploy Docker Image

```yaml
name: CD

on: [ push ]

jobs:
  ci-cd:
    name: Deploy

    runs-on: ubuntu-24.04

    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: GitOps (deploy a new Docker image)
        uses: Staffbase/gitops-github-action@v9
        with:
          docker-image: private/my-service
          gitops-token: ${{ secrets.GITOPS_TOKEN }}
          gitops-dev: |-
            clusters/customization/dev/mothership/my-service/my-service-helm.yaml spec.template.spec.containers.redbook.image
          gitops-stage: |-
            clusters/customization/stage/mothership/my-service/my-service-helm.yaml spec.template.spec.containers.redbook.image
          gitops-prod: |-
            clusters/customization/prod/mothership/my-service/my-service-helm.yaml spec.template.spec.containers.redbook.image
```

### Deployment tracking annotations

Disabled by default. With `deployment-annotations: 'true'`, whenever the action updates a GitOps file it stamps the following annotations onto the manifest's `metadata.annotations`:

| Annotation | Value |
|------------|-------|
| `deploy.staffbase.com/repositoryFullName` | The source repository in `owner/repo` form (`$GITHUB_REPOSITORY`) |
| `deploy.staffbase.com/commitSha` | The commit SHA being deployed (`$GITHUB_SHA`) |
| `deploy.staffbase.com/version` | The image tag written to the GitOps repo — always the **non-timestamped** tag: `dev-<short-sha>` on `dev`, `main-<short-sha>` on `main`, `master-<short-sha>` on `master`, the version without the leading `v` on `v*` tag pushes, and the tag name on other tag pushes. See [GitOps tag](#gitops-tag) below |

These keys mirror the [Swarmia Deployment API](https://help.swarmia.com/settings/organization/configuring-deployments-in-swarmia) field names. `flux-deployment-reporter` no longer reads them: it takes the commit and repository from the image's [deployment tracking labels](#deployment-tracking-labels) instead. With Flux image automation updating the tags, the action no longer touches most manifests, so the annotations would describe old deployments. That is why they are off by default. The `deploy.staffbase.com` namespace is configurable via [`deployment-domain`](#inputs).

### Deployment tracking labels

Enabled by default (`deployment-labels: 'true'`). The same three values are stamped onto the **built Docker image** as OCI labels, using reverse-DNS keys — the [`deployment-domain`](#inputs) reversed (`deploy.staffbase.com` → `com.staffbase.deploy`):

| Label | Value |
|-------|-------|
| `com.staffbase.deploy.repositoryFullName` | The source repository in `owner/repo` form (`$GITHUB_REPOSITORY`) |
| `com.staffbase.deploy.commitSha` | The commit SHA being deployed (`$GITHUB_SHA`) |
| `com.staffbase.deploy.version` | The **non-timestamped** GitOps tag (same value as the `deploy.staffbase.com/version` annotation) |

`flux-deployment-reporter` reads `commitSha` and `repositoryFullName` from these labels to report deployments to Swarmia, for workloads labelled `deploy.staffbase.com/report: "true"`. It reports the image tag the workload runs as the version, not the `version` label.

> **Note:** labels are baked in at **build time**, so they are only applied on builds. Release (`v*`) and custom-tag runs that **retag** an existing image instead of rebuilding (see [Image tags](#image-tags--flux-image-automation)) do not get fresh labels — the retagged image keeps the labels from the branch build it was promoted from. This feature is independent of the annotations above; enable either, both, or neither.

### Fresh builds

Every build checks all referenced base images for updates (`pull: true`). Floating
tags pick up new base digests; digest-pinned references remain pinned. Build caching
is still enabled by default when the base image and build inputs are unchanged.

Set `docker-build-no-cache: 'true'` for scheduled package or virus-signature refreshes.
This re-executes Dockerfile steps and skips external cache import/export in both
single-arch and multi-arch builds. It increases build time and download traffic;
retag-only runs are unaffected.

```yaml
with:
  docker-build-no-cache: 'true'
```

#### Weekly cache rotation

Layers like `apt-get upgrade` or `apk upgrade` are served from the GitHub Actions layer cache as long as the
base image and the `RUN` line are unchanged, so OS and browser security updates never arrive. Set
`docker-build-cache-rotation: 'weekly'` to refresh them once per ISO week without touching the Dockerfile:

```yaml
with:
  docker-build-cache-rotation: 'weekly'
```

The week is added to the cache scope (e.g. `buildkit-2026-W48`, `amd64-2026-W48` in multi-arch builds). The first
build of each week starts from an empty cache and re-runs every layer; later builds that week reuse the fresh
cache. Unlike `docker-build-no-cache`, the fresh cache is written back, so the next push on `main` does not read
stale layers again. It is off by default, and `docker-build-no-cache: 'true'` takes precedence. A repo that is
not built for a week still keeps its old image; trigger a scheduled build for those.

### Layer compression

Images are pushed with zstd-compressed layers at level 9. They are about 15% smaller than with gzip and
decompress about six times faster, so pods start faster on nodes that don't have the image yet. The base image
layers are re-compressed too (`force-compression=true`), and the image uses OCI media types, because Docker's
media types have no zstd variant.

Docker Engine 23.0+, containerd 1.5+, CRI-O and Podman pull zstd images. There is no fallback to gzip: older
clients, and scanners or tools that unpack layers themselves, fail with an unsupported media type error. Check the
tools that pull your image before you upgrade.

```yaml
with:
  docker-build-compression-level: '19' # smaller image, slower build; pulls stay as fast
  # or keep gzip:
  docker-build-compression: 'gzip'
```

BuildKit groups the levels into steps (`0`–`2`, `3`–`5`, `6`–`9`, `10`–`17`, `18`–`22`); levels within one
step give the same result. The level isn't part of BuildKit's cache key, so a changed level only applies to layers
that are rebuilt. `gzip` also re-compresses zstd layers, such as those of a base image built with zstd, so older clients
can pull the result. The settings are ignored when `docker-build-outputs` is set; add the compression options
there yourself.

### Multi-Arch Images

Our recovery/failover regions have no ARM capacity, so images deployed there must ship both `linux/amd64` and `linux/arm64`. The action never cross-compiles or emulates: each architecture is built natively on its own runner, and the results are combined into one manifest list afterwards.

This needs a job matrix, which a composite action cannot create itself — so the fan-out lives in your workflow, and the action provides the two halves via `multiarch-mode`:

- `multiarch-mode: build` — builds the runner's **native** platform (`docker-build-platforms` is ignored), pushes it **by digest only** (no tags), and uploads the digest as an artifact. GitOps, retagging and Upwind are skipped.
- `multiarch-mode: merge` — downloads all digest artifacts, combines them into one multi-arch image, applies the real tags, and then runs the GitOps and Upwind steps exactly as a normal run would.

```yaml
name: CD

on: [ push ]

jobs:
  build:
    name: Build (${{ matrix.arch }})
    runs-on: ${{ matrix.runs-on }}
    strategy:
      fail-fast: false
      matrix:
        include:
          - arch: amd64
            runs-on: ubuntu-24.04
          - arch: arm64
            runs-on: ubuntu-24.04-arm
    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: GitOps (build and push by digest)
        uses: Staffbase/gitops-github-action@v9
        with:
          multiarch-mode: build
          docker-username: ${{ vars.HARBOR_USERNAME }}
          docker-password: ${{ secrets.HARBOR_PASSWORD }}
          docker-image: private/my-service

  deploy:
    name: Merge and Deploy
    runs-on: ubuntu-24.04
    needs: build
    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: GitOps (merge manifests and deploy)
        uses: Staffbase/gitops-github-action@v9
        with:
          multiarch-mode: merge
          docker-username: ${{ vars.HARBOR_USERNAME }}
          docker-password: ${{ secrets.HARBOR_PASSWORD }}
          docker-image: private/my-service
          gitops-token: ${{ secrets.GITOPS_TOKEN }}
          gitops-dev: |-
            clusters/customization/dev/mothership/my-service/my-service-helm.yaml spec.template.spec.containers.redbook.image
```

Pass the same `docker-*` inputs to both jobs — the merge job recomputes the tags, so `docker-custom-tag`, `docker-tag-timestamp` and friends must match. Notes:

- On branches that do not push (e.g. feature branches), the build jobs just build and validate; the merge job finds nothing to merge and skips straight to the GitOps steps.
- Release (`v*`) and custom-tag runs that retag an existing image do not rebuild, so they promote the existing multi-arch image untouched. Only the merge job performs the retag.
- `docker-build-outputs` cannot be combined with `multiarch-mode: build`; the build already pushes by digest.
- Building more than one image in a single workflow? Give each one a distinct `multiarch-artifact-name`, or the digests get mixed up.

### Multiple Registries

`docker-registries` takes either a single registry (the default, `registry.staffbase.com`) or a newline-separated list of registries to migrate between without losing the ability to roll back. Every build, merge and retag pushes to all of them; GitOps manifests and release-retag lookups always use the **first** entry (the primary registry).

```yaml
- name: GitOps
  uses: Staffbase/gitops-github-action@v9
  with:
    docker-registries: |-
      registry.staffbase.com|${{ vars.HARBOR_USERNAME }}|${{ secrets.HARBOR_PASSWORD }}
      europe-docker.pkg.dev|oauth2accesstoken|${{ steps.gar.outputs.access-token }}
    docker-image: private/my-service
    gitops-token: ${{ secrets.GITOPS_TOKEN }}
```

Notes:

- Each line is `registry[|username[|password]]`. Omitting the username/password on a line falls back to the top-level `docker-username`/`docker-password`.
- The registry part can carry a path prefix after the host (e.g. `europe-docker.pkg.dev/staffbase-artifacts/images-publish`) when a registry addresses a project/repository as part of the push path. Login always uses just the host; the full value is used to build the pushed image ref.
- Two entries sharing a host must use identical credentials — Docker's own credential store is keyed by host alone, so conflicting credentials on the same host fail fast at login instead of silently overwriting each other.
- A username of `oauth2accesstoken` (Google Artifact/Container Registry's convention for "this password is an OAuth2 access token") authenticates release-retag's manifest lookups with a Bearer token instead of HTTP Basic, since that's what GAR's registry API requires.
- To roll back, drop the extra registry from the list (or reorder to make a different one primary) — no rebuild needed, since the primary registry's images are untouched.

## Inputs

| Name                        | Description                                                                                                                    | Default                                              |
|-----------------------------|--------------------------------------------------------------------------------------------------------------------------------|------------------------------------------------------|
| `docker-registries`         | Docker Registry, or a newline-separated list of `registry[\|username[\|password]]` entries to push to more than one, for migrating between registries. See [Multiple Registries](#multiple-registries) | `registry.staffbase.com` |
| `docker-registry-api`       | Docker Registry API used for release-retag manifest lookups. Defaults to the standard v2 API form of the primary `docker-registries` entry's host, preserving its path prefix if it has one (`https://<host>/v2/` or `https://<host>/v2/<path>/`); set explicitly only for a non-standard endpoint. |                              |
| `docker-image`              | Docker Image                                                                                                                   |                                                      |
| `docker-custom-tag`         | Docker Custom Tag to be set on the image                                                                                       |                                                      |
| `docker-tag-timestamp`      | Insert a UTC timestamp into `dev`/`main`/`master` branch tags (`dev-<timestamp>-<short-sha>`) to make them sortable for Flux image automation. Enabled by default; set to `'false'` for the legacy `<prefix>-<short-sha>` format | `true`                              |
| `docker-tag-keep-v-prefix`  | Keep the leading `v` on release (`v*`) tags (`v1.2.3` → `v1.2.3`). Default strips it (`v1.2.3` → `1.2.3`) | `false`                                           |
| `docker-username`           | Username for the Docker Registry                                                                                               |                                                      |
| `docker-password`           | Password for the Docker Registry                                                                                               |                                                      |
| `docker-file`               | Dockerfile                                                                                                                     | `./Dockerfile`                                       |
| `docker-build-args`         | List of build-time variables                                                                                                   |                                                      |
| `docker-build-secrets`      | List of secrets to expose to the build (e.g., key=string, GIT_AUTH_TOKEN=mytoken)                                              |                                                      |
| `docker-build-secret-files` | List of secret files to expose to the build (e.g., key=filename, MY_SECRET=./secret.txt)                                       |                                                      |
| `docker-build-target`       | Sets the target stage to build like: "runtime"                                                                                 |                                                      |
| `docker-build-platforms`       | Sets the target platforms for build. Ignored when `multiarch-mode: build` (the runner's own architecture wins)                                | linux/amd64 |
| `multiarch-mode`            | `build` or `merge` to build a multi-arch image from a job matrix, empty for a normal single-arch build. See [Multi-Arch Images](#multi-arch-images) |                                                      |
| `multiarch-artifact-name`   | Base name of the artifact carrying the per-architecture digests between the build and merge jobs (the architecture is appended)               | `docker-digests`                                     |
| `multiarch-digests-path`    | Directory holding the per-architecture digest files                                                                            | `/tmp/gitops-action-digests`                         |
| `docker-build-provenance`   | Generate [provenance](https://docs.docker.com/build/attestations/slsa-provenance/) attestation for the build                   | `false`                                              |
| `docker-build-no-cache`    | Re-execute Dockerfile steps and skip external cache import/export. Base images are always checked for updates. | `false` |
| `docker-build-cache-rotation` | Rotate the layer cache scope: `weekly` starts a fresh cache each ISO week (refreshes apt/apk layers). Empty keeps one cache. Ignored with `docker-build-no-cache: true`. | `''` |
| `docker-build-compression` | Layer compression of the pushed image: `zstd` or `gzip`. Ignored when `docker-build-outputs` is set. See [Layer compression](#layer-compression) | `zstd` |
| `docker-build-compression-level` | zstd compression level, `0`–`22`. Ignored for `gzip` and when `docker-build-outputs` is set | `9` |
| `docker-build-outputs`      | Custom buildx output destinations. Replaces the default push and the compression settings; include `push=true` to push | |
| `docker-disable-retagging`  | Disables retagging of existing images and run a new build instead                                                              | `false`                                              |
| `deployment-annotations`    | Stamp deployment-tracking annotations (`deploy.staffbase.com/*`) onto updated GitOps manifests. See [Deployment tracking annotations](#deployment-tracking-annotations) | `false`                     |
| `deployment-domain`         | Key namespace for deployment-tracking metadata. Used verbatim for annotation keys (`<domain>/...`) and reversed to reverse-DNS for label keys (`com.staffbase.deploy.*`) | `deploy.staffbase.com`  |
| `deployment-labels`         | Stamp deployment-tracking labels (`com.staffbase.deploy.*`) onto the built image. Only applied on builds, not on release/custom retags. See [Deployment tracking labels](#deployment-tracking-labels) | `true`              |
| `gitops-organization`       | GitHub Organization for GitOps                                                                                                 | `Staffbase`                                          |
| `gitops-repository`         | GitHub Repository for GitOps                                                                                                   | `mops`                                               |
| `gitops-user`               | GitHub User for GitOps                                                                                                         | `Staffbot`                                           |
| `gitops-email`              | GitHub Email for GitOps                                                                                                        | `staffbot@staffbase.com`                             |
| `gitops-token`              | GitHub Token for GitOps                                                                                                        |                                                      |
| `gitops-dev`                | Files which should be updated by the GitHub Action for DEV, must be relative to the root of the GitOps repository              |                                                      |
| `gitops-stage`              | Files which should be updated by the GitHub Action for STAGE, must be relative to the root of the GitOps repository            |                                                      |
| `gitops-prod`               | Files which should be updated by the GitHub Action for PROD, must be relative to the root of the GitOps repository             |                                                      |
| `working-directory`         | The directory in which the GitOps action should be executed. The docker-file variable should be relative to working directory. | `.`                                                  |

## Outputs

| Name            | Description         |
|-----------------|---------------------|
| `docker-digest`  | Digest of the image                                                             |
| `docker-tag`     | Tag of the image                                                                |
| `gitops-tag`     | Non-timestamped tag (see [GitOps tag](#gitops-tag)). Push it alongside `docker-tag` when building the image outside the action, otherwise the release retag can't find it |

## Image tags & Flux image automation

The generated image tag depends on the Git ref:

| Ref | Tag (default) | Tag (`docker-tag-timestamp: 'false'`) | Floating tag |
|-----|---------------|--------------------------------------|--------------|
| `dev` branch | `dev-<utc-timestamp>-<short-sha>` | `dev-<short-sha>` | `dev` |
| `main` branch | `main-<utc-timestamp>-<short-sha>` | `main-<short-sha>` | `main` |
| `master` branch | `master-<utc-timestamp>-<short-sha>` | `master-<short-sha>` | `master` |
| `v*` tag (prod) | the version with the `v` stripped, e.g. `v2025.50.14` → `2025.50.14` (or kept with `docker-tag-keep-v-prefix: 'true'`) | _(unchanged)_ | `latest` |
| other branch | `<short-sha>` (not pushed) | _(unchanged)_ | — |

By default branch tags carry a `YYYYMMDDHHMMSS` (UTC) timestamp inserted before the
SHA. This makes branch tags **sortable** so
[Flux image automation](https://fluxcd.io/flux/components/image/) can pick the
newest build — the Git SHA alone is not orderable. The short SHA is kept for
traceability and Flux sorts on the timestamp only. Set `docker-tag-timestamp: 'false'`
to fall back to the legacy `<prefix>-<short-sha>` shape.

> **Note:** with the timestamp enabled (the default) the build also pushes the plain
> `<prefix>-<short-sha>` tag alongside the timestamped one. That stable per-commit
> tag is what the release step retags into the version tag and what the action
> writes to the GitOps repo (see [GitOps tag](#gitops-tag)), so it must continue
> to exist. It does not match the `^<prefix>-[0-9]+-[0-9a-f]+$` filter below, so
> Flux ignores it.

### GitOps tag

The tag the action **builds and pushes** is the timestamped one (so Flux image
automation can sort it). The tag the action **writes to the external GitOps repo**
(`gitops-dev`/`gitops-stage`/`gitops-prod` files and the deployment annotations) is
always the **non-timestamped** tag — the stable `<prefix>-<short-sha>` alias for
branch builds, and the plain tag for `v*`/custom builds (which never carry a
timestamp).

This is deliberate and not configurable. When the action runs across separate
invocations — e.g. one step builds the image and a later step pushes and updates
GitOps — each invocation recomputes a *fresh* timestamp, so the timestamped tag
differs between them. The `<prefix>-<short-sha>` alias is deterministic, so the
GitOps reference stays consistent and always points at an image that was actually
pushed.

With the timestamp enabled, use one `ImagePolicy` per environment, filtering by prefix:

```yaml
# dev (and likewise main-/master- for stage)
spec:
  imageRepositoryRef: { name: my-service }
  filterTags:
    pattern: '^dev-(?P<ts>[0-9]+)-[0-9a-f]+$'
    extract: '$ts'
  policy:
    numerical: { order: asc }
---
# prod — CalVer tags parse as SemVer (no zero-padding!)
spec:
  imageRepositoryRef: { name: my-service }
  policy:
    semver: { range: '>=0.0.0' }
```

> **Note:** the prod `semver` policy only works if CalVer parts are never
> zero-padded (`2025.5.3`, not `2025.05.03`) — SemVer forbids leading zeros.
> Track the immutable `*-<timestamp>-<sha>` tags, not the floating `dev`/`main`
> tags, so deployments keep their provenance.

## Contributing

Please read [CONTRIBUTING.md](CONTRIBUTING.md) for details on our code of conduct, and the process for submitting pull
requests to us.

## License

This project is licensed under the Apache-2.0 License - see the [LICENSE.md](LICENSE) file for details.

<table>
  <tr>
    <td>
      <img src="docs/assets/images/staffbase.png" alt="Staffbase GmbH" width="96" />
    </td>
    <td>
      <b>Staffbase GmbH</b>
      <br />Staffbase is an internal communications platform built to revolutionize the way you work and unite your company. Staffbase is hiring: <a href="https://jobs.staffbase.com" target="_blank" rel="noreferrer">jobs.staffbase.com</a>
      <br /><a href="https://github.com/Staffbase" target="_blank" rel="noreferrer">GitHub</a> | <a href="https://staffbase.com/" target="_blank" rel="noreferrer">Website</a> | <a href="https://jobs.staffbase.com" target="_blank" rel="noreferrer">Jobs</a>
    </td>
  </tr>
</table>

## Releasing new versions

Go to the release overview page and publish the draft release with a new version number. Make sure to update the
floating version commit.

PRs that break existing callers get the `major` label and an entry under [Upgrading](#upgrading). Before publishing
a major release, add a link to that entry at the top of the release notes.
