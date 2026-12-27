#!/usr/bin/env bats

load 'test_helper/setup'

SCRIPT="${BATS_TEST_DIRNAME}/../scripts/resolve-build-config.sh"

setup() {
  setup_common
  export RUNNER_ARCH="X64"
  export INPUT_DOCKER_REGISTRY="registry.example.com"
  export INPUT_DOCKER_IMAGE="private/my-service"
  export INPUT_DOCKER_BUILD_PLATFORMS="linux/amd64"
  export INPUT_TAG_LIST="registry.example.com/private/my-service:dev-abcdef12"
  export INPUT_PUSH="true"
}

# Pin the ISO week by putting a fake `date` first on PATH.
stub_week() {
  mkdir -p "${TEST_TEMP_DIR}/bin"
  printf '#!/usr/bin/env bash\necho "%s"\n' "$1" > "${TEST_TEMP_DIR}/bin/date"
  chmod +x "${TEST_TEMP_DIR}/bin/date"
  export PATH="${TEST_TEMP_DIR}/bin:${PATH}"
}

teardown() {
  teardown_common
}

# --- default (single-arch) mode ---

@test "default mode pushes zstd-compressed layers at level 9" {
  run "$SCRIPT"
  assert_success
  assert_output_value "platforms" "linux/amd64"
  assert_output_value "tags" "registry.example.com/private/my-service:dev-abcdef12"
  assert_output_value "build_outputs" "type=image,push=true,compression=zstd,compression-level=9,force-compression=true,oci-mediatypes=true"
  assert_output_value "cache_suffix" ""
  assert_output_value "cache_from" "type=gha"
  assert_output_value "cache_to" "type=gha,mode=max"
}

@test "default mode without push exports nothing, so layers are not re-compressed" {
  export INPUT_PUSH="false"
  run "$SCRIPT"
  assert_success
  assert_output_value "build_outputs" ""
}

@test "gzip compression re-compresses zstd layers, so older clients can pull" {
  export INPUT_DOCKER_BUILD_COMPRESSION="gzip"
  run "$SCRIPT"
  assert_success
  assert_output_value "build_outputs" "type=image,push=true,compression=gzip,force-compression=true"
}

@test "gzip compression forces gzip on the push-by-digest output in build mode" {
  export INPUT_DOCKER_BUILD_COMPRESSION="gzip"
  export INPUT_MULTIARCH_MODE="build"
  run "$SCRIPT"
  assert_success
  assert_output_value "build_outputs" "type=image,name=registry.example.com/private/my-service,push-by-digest=true,name-canonical=true,push=true,compression=gzip,force-compression=true"
}

@test "zstd compression level is configurable" {
  export INPUT_DOCKER_BUILD_COMPRESSION_LEVEL="19"
  run "$SCRIPT"
  assert_success
  assert_output_value "build_outputs" "type=image,push=true,compression=zstd,compression-level=19,force-compression=true,oci-mediatypes=true"
}

@test "invalid compression settings fail" {
  for level in 23 -1 abc; do
    export INPUT_DOCKER_BUILD_COMPRESSION_LEVEL="$level"
    run "$SCRIPT"
    assert_failure
    assert_output --partial "docker-build-compression-level must be a number from 0 to 22"
  done

  unset INPUT_DOCKER_BUILD_COMPRESSION_LEVEL
  export INPUT_DOCKER_BUILD_COMPRESSION="lz4"
  run "$SCRIPT"
  assert_failure
  assert_output --partial "docker-build-compression must be 'zstd' or 'gzip'"
}

@test "custom docker-build-outputs skip the unused compression settings" {
  export INPUT_DOCKER_BUILD_OUTPUTS="type=registry,push=true"
  export INPUT_DOCKER_BUILD_COMPRESSION="lz4"
  export INPUT_DOCKER_BUILD_COMPRESSION_LEVEL="23"
  run "$SCRIPT"
  assert_success
  assert_output_value "build_outputs" "type=registry,push=true"
}

@test "default mode keeps custom docker-build-outputs" {
  export INPUT_DOCKER_BUILD_OUTPUTS="type=registry,push=true"
  run "$SCRIPT"
  assert_success
  assert_output_value "build_outputs" "type=registry,push=true"
}

@test "default mode keeps a multi-platform request (verify-architecture rejects it later)" {
  export INPUT_DOCKER_BUILD_PLATFORMS="linux/amd64,linux/arm64"
  run "$SCRIPT"
  assert_success
  assert_output_value "platforms" "linux/amd64,linux/arm64"
}

# --- build mode ---

@test "build mode on X64 builds amd64 and pushes by digest" {
  export INPUT_MULTIARCH_MODE="build"
  run "$SCRIPT"
  assert_success
  assert_output_value "arch" "amd64"
  assert_output_value "platforms" "linux/amd64"
  assert_output_value "tags" ""
  assert_output_value "build_outputs" "type=image,name=registry.example.com/private/my-service,push-by-digest=true,name-canonical=true,push=true,compression=zstd,compression-level=9,force-compression=true,oci-mediatypes=true"
  assert_output_value "cache_suffix" ",scope=amd64"
  assert_output_value "cache_from" "type=gha,scope=amd64"
  assert_output_value "cache_to" "type=gha,mode=max,scope=amd64"
}

@test "build mode on ARM64 builds arm64 regardless of docker-build-platforms" {
  export INPUT_MULTIARCH_MODE="build"
  export RUNNER_ARCH="ARM64"
  run "$SCRIPT"
  assert_success
  assert_output_value "arch" "arm64"
  assert_output_value "platforms" "linux/arm64"
}

@test "build mode without push keeps tags and does not push by digest" {
  export INPUT_MULTIARCH_MODE="build"
  export INPUT_PUSH="false"
  run "$SCRIPT"
  assert_success
  assert_output_value "platforms" "linux/amd64"
  assert_output_value "tags" "registry.example.com/private/my-service:dev-abcdef12"
  assert_output_value "build_outputs" ""
}

@test "build mode rejects custom docker-build-outputs" {
  export INPUT_MULTIARCH_MODE="build"
  export INPUT_DOCKER_BUILD_OUTPUTS="type=registry,push=true"
  run "$SCRIPT"
  assert_failure
  assert_output --partial "docker-build-outputs cannot be combined"
}

@test "build mode fails on an unsupported runner architecture" {
  export INPUT_MULTIARCH_MODE="build"
  export RUNNER_ARCH="ARM"
  run "$SCRIPT"
  assert_failure
  assert_output --partial "Unsupported runner architecture"
}

# --- merge mode / validation ---

@test "merge mode passes inputs through" {
  export INPUT_MULTIARCH_MODE="merge"
  run "$SCRIPT"
  assert_success
  assert_output_value "platforms" "linux/amd64"
}

@test "fails on an invalid multiarch mode" {
  export INPUT_MULTIARCH_MODE="yes"
  run "$SCRIPT"
  assert_failure
  assert_output --partial "Invalid multiarch-mode"
}

@test "no-cache omits external cache in single-arch and native multi-arch builds" {
  export INPUT_DOCKER_BUILD_NO_CACHE="true"
  for mode in "" build; do
    export INPUT_MULTIARCH_MODE="$mode"
    for arch in X64 ARM64; do
      export RUNNER_ARCH="$arch"
      # assert_output_value reads the first match, so start each run clean
      : > "$GITHUB_OUTPUT"
      run "$SCRIPT"
      assert_success
      assert_output_value "cache_from" ""
      assert_output_value "cache_to" ""
    done
  done
}

@test "explicit false retains external cache and invalid no-cache values fail" {
  export INPUT_DOCKER_BUILD_NO_CACHE="false"
  run "$SCRIPT"
  assert_success
  assert_output_value "cache_from" "type=gha"
  assert_output_value "cache_to" "type=gha,mode=max"

  export INPUT_DOCKER_BUILD_NO_CACHE="yes"
  run "$SCRIPT"
  assert_failure
  assert_output --partial "docker-build-no-cache must be 'true' or 'false'"
}

@test "weekly cache rotation adds the ISO week to the default cache scope" {
  export INPUT_DOCKER_BUILD_CACHE_ROTATION="weekly"
  stub_week "2026-W48"
  run "$SCRIPT"
  assert_success
  assert_output_value "cache_suffix" ",scope=buildkit-2026-W48"
  assert_output_value "cache_from" "type=gha,scope=buildkit-2026-W48"
  assert_output_value "cache_to" "type=gha,mode=max,scope=buildkit-2026-W48"
}

@test "weekly cache rotation keeps the per-architecture scope in build mode" {
  export INPUT_DOCKER_BUILD_CACHE_ROTATION="weekly"
  stub_week "2026-W48"
  export INPUT_MULTIARCH_MODE="build"
  run "$SCRIPT"
  assert_success
  assert_output_value "cache_from" "type=gha,scope=amd64-2026-W48"
  assert_output_value "cache_to" "type=gha,mode=max,scope=amd64-2026-W48"
}

@test "weekly cache rotation uses the current ISO week" {
  export INPUT_DOCKER_BUILD_CACHE_ROTATION="weekly"
  run "$SCRIPT"
  assert_success
  assert_output_value "cache_from" "type=gha,scope=buildkit-$(date -u +%G-W%V)"
}

@test "no-cache wins over cache rotation and invalid rotation values fail" {
  export INPUT_DOCKER_BUILD_CACHE_ROTATION="weekly"
  export INPUT_DOCKER_BUILD_NO_CACHE="true"
  run "$SCRIPT"
  assert_success
  assert_output_value "cache_from" ""
  assert_output_value "cache_to" ""

  export INPUT_DOCKER_BUILD_CACHE_ROTATION="daily"
  run "$SCRIPT"
  assert_failure
  assert_output --partial "docker-build-cache-rotation must be empty or 'weekly'"
}
