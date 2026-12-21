#!/usr/bin/env bash
# Build personal dev-layer images on top of the Ascend 910B (CANN) images,
# baking in your git identity / (optionally) a fork remote / editable installs
# so `docker run` drops you into a ready-to-hack checkout. Dockerfile defaults
# are generic (no identity baked in unless you set these) so the repo stays
# safe for anyone to build. For a one-time, no-typing setup see "Personal Dev
# Setup" in ../README.md and https://github.com/georgebisbas/pypto-tooling/blob/main/personal_setup.md
# Run on the NPU host, after the base images exist (see build-npu-images.sh).
#
# Usage:
#   ./scripts/build-npu-dev-images.sh [--a5] [pypto|simpler|all]
#
# --a5  Build the dev layers on top of the A5 (Ascend 950) base images instead
#       of the default a2a3/910B ones. Implies PYPTO_BASE_IMAGE=pypto3-hw-native-sys:a5,
#       SIMPLER_BASE_IMAGE=simpler-a5 and BUILD_TARGETS=build_package_a5, and
#       tags the results pypto3-dev:a5 / simpler-dev:a5 so an A5 dev layer no
#       longer has to masquerade under a :cann9 tag. Build the A5 bases first
#       with ./scripts/build-npu-images.sh --a5. Any env override below still
#       wins over the --a5 defaults.
#
# Env overrides (only applied if non-empty; otherwise Dockerfile defaults
# apply). Auto-loaded from scripts/dev-identity.env if that file exists (copy
# scripts/dev-identity.env.example to create it — gitignored, one-time setup):
#   GIT_USER_NAME          git identity baked into both images   (default: generic placeholder)
#   GIT_USER_EMAIL         git identity baked into both images   (default: generic placeholder)
#   PYPTO_FORK_REMOTE_NAME fork remote name for the pypto image  (default: none — no fork configured)
#   PYPTO_FORK_REMOTE_URL  fork remote URL for the pypto image   (default: none — no fork configured)
#   SIMPLER_FORK_REMOTE_NAME fork remote name for the simpler image (default: none — no fork configured)
#   SIMPLER_FORK_REMOTE_URL  fork remote URL for the simpler image  (default: none — no fork configured)
#   PYPTO_BASE_IMAGE       base image tag for pypto, default pypto3-hw-native-sys:cann9
#                          (use pypto3-hw-native-sys:a5 for an A5 dev image,
#                          built from Dockerfile.hw-native-sys.a5.cann9.0)
#   SIMPLER_BASE_IMAGE     base image tag for simpler, default simpler-cann9
#                          (use simpler-a5 for an A5 dev image, built from
#                          Dockerfile.simpler.a5.cann9.0)
#   BUILD_TARGETS          simpler build.targets for the simpler dev layer (default
#                          build_package_a2a3;build_package_sim). Prefer --a5 over
#                          setting this by hand for an A5 dev image: the flag also
#                          moves the base images and the output tag.
#   INSTALL_CLAUDE         1 (default) bakes the Claude Code CLI in; 0 skips it (its
#                          download is the slowest step of these builds)
#   CLAUDE_VERSION         Claude Code CLI version/channel (default: stable)
#
# Images:
#   pypto3-dev:cann9   <- Dockerfile.hw-native-sys.dev.cann9.0  (FROM ${PYPTO_BASE_IMAGE})
#   simpler-dev:cann9  <- Dockerfile.simpler.dev.cann9.0        (FROM ${SIMPLER_BASE_IMAGE})
# With --a5:
#   pypto3-dev:a5      <- Dockerfile.hw-native-sys.dev.cann9.0  (FROM pypto3-hw-native-sys:a5)
#   simpler-dev:a5     <- Dockerfile.simpler.dev.cann9.0        (FROM simpler-a5)

set -euo pipefail

# BuildKit is required for the Dockerfiles' --mount=type=cache pip/apt caches.
export DOCKER_BUILDKIT=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLING_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
A5=0
TARGET=""
# Scan every argument instead of stopping at the first non-flag token, so
# `--a5` is recognized regardless of whether it comes before or after the
# positional target (e.g. both `--a5 pypto` and `pypto --a5` work). At most
# one positional target is accepted; a second one is a usage error.
while [[ $# -gt 0 ]]; do
  case "${1}" in
    --a5) A5=1; shift ;;
    -h|--help)
      echo "Usage: $0 [--a5] [pypto|simpler|all]"
      exit 0
      ;;
    -*)
      echo "Usage: $0 [--a5] [pypto|simpler|all]" >&2
      exit 2
      ;;
    *)
      if [[ -n "${TARGET}" ]]; then
        echo "Usage: $0 [--a5] [pypto|simpler|all]" >&2
        exit 2
      fi
      TARGET="${1}"
      shift
      ;;
  esac
done
TARGET="${TARGET:-all}"

# Personal, gitignored, one-time setup: create scripts/dev-identity.env (see
# scripts/dev-identity.env.example) so GIT_USER_NAME/GIT_USER_EMAIL/fork
# settings below are picked up automatically without exporting them by hand.
if [[ -f "${SCRIPT_DIR}/dev-identity.env" ]]; then
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/dev-identity.env"
fi

# A5 defaults — env overrides (including scripts/dev-identity.env, sourced
# just above) still win, since := only assigns when unset/empty.
if [[ "${A5}" -eq 1 ]]; then
  : "${PYPTO_BASE_IMAGE:=pypto3-hw-native-sys:a5}"
  : "${SIMPLER_BASE_IMAGE:=simpler-a5}"
  : "${BUILD_TARGETS:=build_package_a5}"
  PYPTO_DEV_TAG="pypto3-dev:a5"
  SIMPLER_DEV_TAG="simpler-dev:a5"
else
  PYPTO_DEV_TAG="pypto3-dev:cann9"
  SIMPLER_DEV_TAG="simpler-dev:cann9"
fi

if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_RED=$'\033[31m'
  C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'
else
  C_RESET= C_BOLD= C_RED= C_GREEN= C_YELLOW= C_BLUE=
fi

ok()    { echo "${C_GREEN}$*${C_RESET}"; }
warn()  { echo "${C_YELLOW}$*${C_RESET}"; }
err()   { echo "${C_RED}ERROR:${C_RESET} $*" >&2; }
header(){ echo "${C_BOLD}${C_BLUE}=== $* ===${C_RESET}"; }

case "${TARGET}" in
  pypto|simpler|all) ;;
  *)
    echo "Usage: $0 [--a5] [pypto|simpler|all]" >&2
    exit 2
    ;;
esac

command -v docker >/dev/null 2>&1 || { err "docker not found on PATH"; exit 1; }

cd "${TOOLING_DIR}"

image_exists() { docker image inspect "$1" >/dev/null 2>&1; }

build_image() {
  local name="$1" dockerfile="$2" tag="$3" base_image="$4"
  shift 4
  local build_args=("$@")

  if ! image_exists "${base_image}"; then
    local base_hint="./scripts/build-npu-images.sh ${name}"
    [[ "${A5}" -eq 1 ]] && base_hint="./scripts/build-npu-images.sh --a5 ${name}"
    err "base image '${base_image}' not found locally — build it first with ${base_hint}"
    return 1
  fi

  header "${name} dev (${tag}, base=${base_image})"
  ((${#build_args[@]})) && printf 'build-arg:  %s\n' "${build_args[@]}"

  if docker build --build-arg "BASE_IMAGE=${base_image}" "${build_args[@]}" -t "${tag}" -f "${dockerfile}" .; then
    ok "built ${tag}"
  else
    err "build failed: ${tag}"
    return 1
  fi
}

FAILED=0

# Shared by both dev layers.
common_args=()
[[ -n "${INSTALL_CLAUDE:-}" ]] && common_args+=(--build-arg "INSTALL_CLAUDE=${INSTALL_CLAUDE}")
[[ -n "${CLAUDE_VERSION:-}" ]] && common_args+=(--build-arg "CLAUDE_VERSION=${CLAUDE_VERSION}")

if [[ "${TARGET}" == "pypto" || "${TARGET}" == "all" ]]; then
  args=()
  [[ -n "${GIT_USER_NAME:-}" ]] && args+=(--build-arg "GIT_USER_NAME=${GIT_USER_NAME}")
  [[ -n "${GIT_USER_EMAIL:-}" ]] && args+=(--build-arg "GIT_USER_EMAIL=${GIT_USER_EMAIL}")
  [[ -n "${PYPTO_FORK_REMOTE_NAME:-}" ]] && args+=(--build-arg "FORK_REMOTE_NAME=${PYPTO_FORK_REMOTE_NAME}")
  [[ -n "${PYPTO_FORK_REMOTE_URL:-}" ]] && args+=(--build-arg "FORK_REMOTE_URL=${PYPTO_FORK_REMOTE_URL}")
  build_image "pypto" "Dockerfile.hw-native-sys.dev.cann9.0" "${PYPTO_DEV_TAG}" "${PYPTO_BASE_IMAGE:-pypto3-hw-native-sys:cann9}" "${args[@]}" ${common_args[@]+"${common_args[@]}"} || FAILED=1
  echo
fi

if [[ "${TARGET}" == "simpler" || "${TARGET}" == "all" ]]; then
  args=()
  [[ -n "${GIT_USER_NAME:-}" ]] && args+=(--build-arg "GIT_USER_NAME=${GIT_USER_NAME}")
  [[ -n "${GIT_USER_EMAIL:-}" ]] && args+=(--build-arg "GIT_USER_EMAIL=${GIT_USER_EMAIL}")
  [[ -n "${SIMPLER_FORK_REMOTE_NAME:-}" ]] && args+=(--build-arg "FORK_REMOTE_NAME=${SIMPLER_FORK_REMOTE_NAME}")
  [[ -n "${SIMPLER_FORK_REMOTE_URL:-}" ]] && args+=(--build-arg "FORK_REMOTE_URL=${SIMPLER_FORK_REMOTE_URL}")
  [[ -n "${BUILD_TARGETS:-}" ]] && args+=(--build-arg "BUILD_TARGETS=${BUILD_TARGETS}")
  build_image "simpler" "Dockerfile.simpler.dev.cann9.0" "${SIMPLER_DEV_TAG}" "${SIMPLER_BASE_IMAGE:-simpler-cann9}" "${args[@]}" ${common_args[@]+"${common_args[@]}"} || FAILED=1
  echo
fi

if [[ "${FAILED}" -ne 0 ]]; then
  echo "${C_RED}${C_BOLD}Done with errors.${C_RESET}"
  exit 1
fi
echo "${C_GREEN}${C_BOLD}Done. Dev image(s) built.${C_RESET}"
echo "Run e.g. (same flags as the base cann9 images, see their RUN sections):"
echo "  docker run --rm -it --privileged --ipc=host -v /usr/local/bin/npu-smi:/usr/local/bin/npu-smi:ro -v /usr/local/Ascend/driver:/usr/local/Ascend/driver:ro -v /dev:/dev ${PYPTO_DEV_TAG}"
echo "  docker run --rm -it --privileged --ipc=host -v /usr/local/bin/npu-smi:/usr/local/bin/npu-smi:ro -v /usr/local/Ascend/driver:/usr/local/Ascend/driver:ro -v /dev:/dev ${SIMPLER_DEV_TAG}"
