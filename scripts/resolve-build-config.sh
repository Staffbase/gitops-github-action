#!/usr/bin/env bash
# Resolves platforms, tags and buildx outputs for the Docker build step.
#
# With multiarch-mode unset the caller's platforms and tags pass through, and the
# image is pushed with zstd-compressed layers (or forced gzip with
# docker-build-compression=gzip) unless docker-build-outputs is set. With
# multiarch-mode="build" the runner's own architecture decides the platform (never emulation) and the image is pushed by
# digest only — the tags are applied later by merge-manifests.sh on the merge job.
#
# Required env vars: RUNNER_ARCH
# Optional env vars: INPUT_MULTIARCH_MODE, INPUT_DOCKER_BUILD_PLATFORMS,
#                    INPUT_DOCKER_BUILD_OUTPUTS, INPUT_TAG_LIST, INPUT_PUSH,
#                    INPUT_DOCKER_REGISTRY, INPUT_DOCKER_IMAGE,
#                    INPUT_DOCKER_BUILD_NO_CACHE, INPUT_DOCKER_BUILD_CACHE_ROTATION,
#                    INPUT_DOCKER_BUILD_COMPRESSION, INPUT_DOCKER_BUILD_COMPRESSION_LEVEL
#
# Outputs (via GITHUB_OUTPUT): arch, platforms, tags, build_outputs,
#                             cache_suffix, cache_from, cache_to

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

MODE="${INPUT_MULTIARCH_MODE:-}"
PLATFORMS="${INPUT_DOCKER_BUILD_PLATFORMS:-}"
TAGS="${INPUT_TAG_LIST:-}"
BUILD_OUTPUTS="${INPUT_DOCKER_BUILD_OUTPUTS:-}"

if [[ "$MODE" != "" && "$MODE" != "build" && "$MODE" != "merge" ]]; then
  log_error "Invalid multiarch-mode '${MODE}'. Expected '', 'build' or 'merge'."
  exit 1
fi

# zstd layers are smaller and decompress faster than buildx's gzip default.
# force-compression re-compresses layers that use another compression (base
# image layers, cached layers), otherwise the image keeps them: mostly gzip for
# zstd, and zstd layers that old clients cannot pull for gzip. Docker has no
# zstd media type, so zstd needs OCI types. COMPRESSION is appended verbatim to
# the image output. Custom docker-build-outputs ignore these settings.
COMPRESSION=""
if [[ -z "$BUILD_OUTPUTS" ]]; then
  case "${INPUT_DOCKER_BUILD_COMPRESSION:-zstd}" in
    zstd)
      LEVEL="${INPUT_DOCKER_BUILD_COMPRESSION_LEVEL:-9}"
      if [[ ! "$LEVEL" =~ ^[0-9]+$ ]] || (( 10#$LEVEL > 22 )); then
        log_error "docker-build-compression-level must be a number from 0 to 22."
        exit 1
      fi
      COMPRESSION=",compression=zstd,compression-level=${LEVEL},force-compression=true,oci-mediatypes=true"
      ;;
    gzip)
      COMPRESSION=",compression=gzip,force-compression=true"
      ;;
    *)
      log_error "docker-build-compression must be 'zstd' or 'gzip'."
      exit 1
      ;;
  esac
fi

ARCH=""
case "${RUNNER_ARCH:-}" in
  X64) ARCH="amd64" ;;
  ARM64) ARCH="arm64" ;;
esac

if [[ "$MODE" == "build" ]]; then
  if [[ -z "$ARCH" ]]; then
    log_error "Unsupported runner architecture '${RUNNER_ARCH:-}' for multiarch-mode 'build'. Expected X64 or ARM64."
    exit 1
  fi
  if [[ -n "$BUILD_OUTPUTS" ]]; then
    log_error "docker-build-outputs cannot be combined with multiarch-mode 'build' (the build pushes by digest)."
    exit 1
  fi
  require_env INPUT_DOCKER_REGISTRY
  require_env INPUT_DOCKER_IMAGE

  PLATFORMS="linux/${ARCH}"

  # Without a push (e.g. feature branches) there is nothing to merge later, so
  # keep the plain build and let the tags apply as usual.
  if [[ "${INPUT_PUSH:-}" == "true" ]]; then
    TAGS=""
    BUILD_OUTPUTS="type=image,name=${INPUT_DOCKER_REGISTRY}/${INPUT_DOCKER_IMAGE},push-by-digest=true,name-canonical=true,push=true${COMPRESSION}"
  fi
fi

# Only a push needs the compressed layers; a build-only run (feature branches)
# keeps buildx's default of exporting nothing.
if [[ -z "$BUILD_OUTPUTS" && "${INPUT_PUSH:-}" == "true" ]]; then
  BUILD_OUTPUTS="type=image,push=true${COMPRESSION}"
fi

echo "Build platforms: ${PLATFORMS}"

# CACHE_SUFFIX is appended verbatim to the type=gha cache refs. The parallel
# matrix jobs must not share one cache scope, or they keep overwriting each
# other's manifest. Empty outside build mode to keep the default scope.
#
# docker-build-cache-rotation=weekly adds the ISO week to the scope, so the
# first build of each week starts from an empty cache and re-runs layers such as
# apt/apk upgrades; later builds in that week reuse the fresh cache. Unlike
# no-cache, the refreshed cache is written back, so the next push on main does
# not read stale layers again.
CACHE_SCOPE=""
if [[ "$MODE" == "build" ]]; then
  CACHE_SCOPE="$ARCH"
fi

case "${INPUT_DOCKER_BUILD_CACHE_ROTATION:-}" in
  "") ;;
  weekly)
    WEEK="$(date -u +%G-W%V)"
    CACHE_SCOPE="${CACHE_SCOPE:-buildkit}-${WEEK}"
    ;;
  *)
    log_error "docker-build-cache-rotation must be empty or 'weekly'."
    exit 1
    ;;
esac

CACHE_SUFFIX=""
if [[ -n "$CACHE_SCOPE" ]]; then
  CACHE_SUFFIX=",scope=${CACHE_SCOPE}"
fi

CACHE_FROM=""
CACHE_TO=""
# Fresh scheduled rebuilds have no use for external cache transfers.
if [[ "${INPUT_DOCKER_BUILD_NO_CACHE:-false}" == "false" ]]; then
  CACHE_FROM="type=gha${CACHE_SUFFIX}"
  CACHE_TO="type=gha,mode=max${CACHE_SUFFIX}"
elif [[ "$INPUT_DOCKER_BUILD_NO_CACHE" != "true" ]]; then
  log_error "docker-build-no-cache must be 'true' or 'false'."
  exit 1
fi

set_output "arch" "$ARCH"
set_output "cache_suffix" "$CACHE_SUFFIX"
set_output "cache_from" "$CACHE_FROM"
set_output "cache_to" "$CACHE_TO"
set_output "platforms" "$PLATFORMS"
set_output "tags" "$TAGS"
set_output "build_outputs" "$BUILD_OUTPUTS"
