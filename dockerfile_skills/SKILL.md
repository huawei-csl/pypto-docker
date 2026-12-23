---
name: pypto-dockerfile-construction
description: >-
  Create, refresh, build and troubleshoot pypto-docker images for PyPTO,
  Simpler, pypto-lib, pto-kernels and pytorch-hccl-tests. Use for CI pin
  drift, image dependencies, CANN and simulation builds, and queue-safe
  runtime diagnostics.
---

# Maintain PyPTO Docker images

Work from the pypto-docker root. Read [AGENTS.md](../AGENTS.md) and the
target Dockerfile's `AGENT SUMMARY` first. For a branch switch or native
extension rebuild inside an existing container, use the
[container rebuild skill](../build_skills/SKILL.md).

**No card is needed to build, simulate or run a header's `VERIFY BUILD`.**
On an NPU host, read [TASK_QUEUE.md](../TASK_QUEUE.md) before mounting
devices. Every card operation, including diagnostics, needs a queue grant.

## Check for updates

For a status request, report drift and validation gaps. When asked to update,
change the actual defaults and their examples together for the requested
images. The checker covers the whole repo. Report unrelated drift separately.

```bash
grep -A12 'AGENT SUMMARY' Dockerfile.*
grep -H -E '^ARG ([A-Z_]+_COMMIT|PTOAS_[A-Z0-9_]+|CANN_VERSION)=' Dockerfile.*
./scripts/dockerfile-sync-check.sh
```

The [checker](../scripts/dockerfile-sync-check.sh) uses fresh temporary clones
of five upstreams. It reads PyPTO recursively to obtain the pinned runtime.

| Upstream | Dockerfile argument |
|---|---|
| `hw-native-sys/pypto` | `PYPTO_COMMIT` |
| `hw-native-sys/simpler` | `SIMPLER_COMMIT` on standalone images |
| `hw-native-sys/pypto-lib` | `PYPTO_LIB_COMMIT` |
| `georgebisbas/pytorch-hccl-tests` | `PT_HCCL_COMMIT` for the benchmark fork |
| `huawei-csl/pto-kernels` | `PTO_KERNELS_COMMIT` |

Read the output as well as the exit status. `DRIFT` identifies a difference.
Investigate any `SKIP`. A failed clone leaves the comparison incomplete.
A stale local tracking branch or a reused checkout under `/tmp` cannot
establish freshness. Record the upstream revisions used for the refresh.

1. Read the files below **at the revision being pinned**. Check the active
   `ARG` lines, including any repeated after `FROM`. Use full commit hashes,
   exact versions and wheel digests. Preserve intentionally derived defaults.
2. Update the matching summary, header defaults, build examples and
   [README](../README.md). The checker scans every full SHA there, including
   historical links. Distinguish those from build examples and preserve the
   evidence for older results.
   Check test paths, flags and selectors in Dockerfiles, scripts and the
   queue guide against the same source tree.
3. Re-run the checker and `git diff --check`. Build each changed Dockerfile
   before committing and verify the image. A clean pin check alone cannot
   establish build or runtime compatibility.

## Match pins to the image

### PyPTO on A2/A3, A5 and simulation

Update `ARG PYPTO_COMMIT` in the relevant `Dockerfile.hw-native-sys.*` bases.
Check the parent gitlink with `git rev-parse HEAD:runtime` from the PyPTO
root. Initialize the submodule at that commit and install `./runtime` before
PyPTO. Keep the standalone Simpler pin independent.

| Source in the PyPTO checkout | What to update |
|---|---|
| `runtime/pto_isa.pin` | All three PyPTO bases default to empty `ARG PTO_ISA_COMMIT=` and derive the revision at build time. Refresh explicit examples. |
| `toolchain/versions.env` | Set `PTOAS_VERSION` in each affected base, even if upstream reverted to an older release. Match the digest arguments below. |
| `build-constraints.txt` | Mirror every exact build and test pin, including nanobind, pytest and pytest-forked. |
| `.github/actions/setup-ci-job/action.yml` | Match `TORCH_PIN`. Check separately which CI jobs need optional torch-npu, adapter and SHMEM components. |
| `.github/workflows/ci-full.yml` and `tests/ci/suites.py` | Check platform selectors, test locations, optional dependencies and job flags before updating header commands. |
| `.gitmodules` | Check the libbacktrace and msgpack-c fallback URLs, branch and expected files. Verify that `runtime/pyproject.toml` exists even after a submodule retry. |

**PTOAS wheel checks**

- Both CANN bases set **both** `ARG PTOAS_SHA256_X86_64` and
  `ARG PTOAS_SHA256_AARCH64`. Match each to the identically named value in
  `versions.env`. Select by `uname -m` and verify the downloaded wheel before
  installing. Preserve both digests when overriding the release via the wrapper.
- The x86_64 simulator sets `ARG PTOAS_WHEEL_SHA256` from
  `PTOAS_SHA256_X86_64`. Derive the cp310 manylinux wheel filename from
  `PTOAS_VERSION`. The release tarball has a different digest and ABI.
- The simulator uses Python 3.10 directly. CANN uses 3.12 for PyPTO and a
  dedicated 3.10 venv for PTOAS. Append the venv's `bin` to `PATH` so its
  Python cannot shadow the build interpreter. Keep the wrapper that clears
  `PYTHONPATH` for the assembler process. On A5, bare `ptoas` can resolve to
  CANN's bundled copy. Verify with `"$PTOAS_ROOT/bin/ptoas" --version`.
  Keep the bundled copy available to CANN's own tools.

The pre-cloned PTO-ISA tree supports external kernel builds. Simpler resolves
its own pin and may need network access on first use to populate its cache.
Setting `PTO_ISA_ROOT` alone cannot repair a runtime revision mismatch.

In the PyPTO simulator, smoke-test both platforms from `/opt/pypto`. The
standalone Simpler L3 helper covers only `a2a3sim`. Check that each platform
selects a case. Remove the `-k` filter for the full cross-core file.

```bash
python -m pytest -q tests/st/runtime/cross_core/test_cross_core.py \
  --forked --platform=a2a3sim -k test_tpush_tpop_v2c_updown &&
python -m pytest -q tests/st/runtime/cross_core/test_cross_core.py \
  --forked --platform=a5sim -k test_tpush_tpop_v2c_updown
```

### Standalone Simpler

Update `ARG SIMPLER_COMMIT` in each affected `Dockerfile.simpler.*` base.
Read `pto_isa.pin` from **that Simpler commit**. The two hardware files store
the exact value in `ARG PTO_ISA_COMMIT`. Only the standalone simulator leaves
it empty and derives it from the checkout. Refresh each affected build example.

| Target | Simpler build targets |
|---|---|
| A2/A3 with host tests | `build_package_a2a3;build_package_sim` |
| A5 / URMA | `build_package_a5` |
| Both simulators | `build_package_sim` |

- Mirror Simpler's own nanobind range and CMake floor from `pyproject.toml`.
  Install the test extra. These images work independently of PyPTO and PTOAS.
- Compare `.github/actions/setup-venv/action.yml` with the install steps.
  Install the wheels in `tools/ci/direct-mpi-requirements.txt` before compiling.
  Pass the matching `mpicxx` to `cmake.define.MPI_CXX_COMPILER`. Keep the
  launcher's libraries visible to mpi4py and the native extension.
- Compare [the L3 helper](../scripts/run-simpler-l3-sim.sh) with
  `.github/workflows/_st-sim-a2a3.yml`. Check every example directory. Run
  `python -m pytest` from the Simpler root so `tests.st.worker` is importable.
  Check the collection summary and per-case results for errors even on exit 0.

Verify the standalone simulator without any devices. The three-process check
also works in each standalone CANN image.

```bash
docker run --rm simpler-hw-native-sys:sim \
  mpirun -launcher fork -n 3 python tools/ci/verify_direct_mpi.py
docker run --rm --shm-size=8g simpler-hw-native-sys:sim \
  /opt/pypto-tooling/scripts/run-simpler-l3-sim.sh all
```

### pypto-lib layers

Build the matching `pypto3-hw-native-sys` base first. For each requested
layer (`:sim`, `:cann9` or `:a5`), update `ARG PYPTO_LIB_COMMIT`, its
header examples and the README. `PYPTO_COMMIT` belongs to the base. Check
`ARG BASE_IMAGE` and the actual installed PyPTO revision when tags are reused.

- Simulation inherits the toolchain and adds the checkout to `PYTHONPATH`.
- Both CANN layers also install safetensors and transformers, prepare
  pre-commit hooks and preserve the base Python paths. A5 overrides Torch
  with the exact CPU wheel from the A5 device matrix in pypto-lib's
  `.github/workflows/ci.yml`. Leave the base and A2/A3 Torch pins independent.
- Check the example and model paths in the checkout. Run the simulation
  smoke test and the golden suite separately. For generated C++ cache failures,
  compare the compiler flags and filenames in PyPTO's `device_runner.py` with
  `golden/runner.py`. See [the replay issue](../README.md#pypto-lib-simulation-dockerfilepypto-libsimubuntu2204).
  Report any failures with both revisions.

```bash
docker run --rm --shm-size=8g pypto-lib-hw-native-sys:sim \
  python examples/beginner/hello_world.py -p a2a3 --sim
docker run --rm --shm-size=8g pypto-lib-hw-native-sys:sim \
  python -m pytest -q tests/golden
```

### pto-kernels and HCCL benchmarks

- For [pto-kernels](../Dockerfile.pto-kernels.cann9.0), follow the pinned
  project's `.gitlab-ci.yml` for `CANN_VERSION`. Keep the CPU Torch index
  for wheel builds. Append `devlib` to the library path during the build so
  stub libraries do not take precedence. The CA simulator runs without cards.
- For [pytorch-hccl-tests](../Dockerfile.pytorch-hccl-tests.cann9.0), check
  `PT_HCCL_REPO_URL`, `PT_HCCL_COMMIT`, `MPICH_VERSION` and the architecture's
  install target. The Makefile installs a regular copy. Preserve the image's
  cleanup, editable reinstall and assertion that imports resolve under
  `PT_HCCL_DIR`. The benchmark uses torch-npu's HCCL bindings without a preload.
  Request as many cards as ranks. Pass `WORLD_SIZE` as a make argument for
  older Makefiles that override environment values. See
  [benchmark troubleshooting](issue_pytorch_hccl_tests.md).

## Build in dependency order

Preserve the existing image before replacing a shared tag, for example
`docker tag pypto3-hw-native-sys:cann9 pypto3-hw-native-sys:cann9-prev-$(date +%Y%m%d)`.
Keep earlier backups if rebuilding twice in one day. Check inherited build
variables for unintended overrides.

| Image family | Build from the repo root |
|---|---|
| A2/A3 base images | `./scripts/build-npu-images.sh all` builds PyPTO, Simpler and pto-kernels. For one image replace `all` with `pypto`, `simpler` or `pto-kernels`. |
| A5 base images | `./scripts/build-npu-images.sh --a5 all` builds PyPTO and Simpler. Use `--a5 pypto` or `--a5 simpler` to select one. |
| Simulation bases | `./scripts/build-sim-images.sh all` builds PyPTO and Simpler. Replace `all` with `pypto` or `simpler` to select one. |
| pypto-lib | Build the corresponding PyPTO base first, then use the layer's `BUILD` command. The CANN layers use stdin, the simulation layer uses repo context. |
| HCCL benchmarks | Use the benchmark Dockerfile's `BUILD` command. This standalone image has no wrapper target. |
| Personal development | After building the matching bases, use `./scripts/build-npu-dev-images.sh all` or `./scripts/build-npu-dev-images.sh --a5 all`. Use the ignored `scripts/dev-identity.env` for identity and fork settings. |
| Experimental overlays | Read the `*.sim.local*` headers for the required checkout or staging directory. |

See [build commands](../README.md#build-commands) for tags and variants.
After building, use the file's `VERIFY BUILD` command without device mounts.
Check the actual git revisions and native imports in a fresh container.
Rebuild dependent layers if the base changed. Record which platforms were
built, simulated or tested on hardware.

## Construction rules

- Keep `IMAGE`, `WHAT`, `BASE`, `BUILD`, `NEEDS NPU`, `PINS`, `VERIFY BUILD`,
  `COST` and `DOCS` accurate in the opening summary. Keep header commands in
  their direct form with the queue warning and a link to the queue guide.
- Use `ARG` before `FROM` for base selection and redeclare it inside the
  stage when needed. Derive paths from `INSTALL_PREFIX` and `CANN_VERSION`.
  Split dependent `ENV` assignments across instructions. Preserve the base
  Python paths in layered images.
- Stdin builds cannot `COPY` files from the repo. The Simpler simulator copies
  the L3 helper from the repo context. Preserve BuildKit cache mounts and
  avoid storing credentials in build arguments or image layers.
- Use a checkout that can fetch the exact commit. For PTO-ISA, the primary
  `hw-native-sys/pto-isa` and the GitCode fallback must resolve the same SHA.
  Keep retries bounded and fail if required checkouts are missing.
- Keep external HCCP, rdma-core and libibverbs header staging out of all
  images. A5 gets RDMA/HNS1825 headers from its pinned PTO-ISA tree.
- Keep CANN paths in image environment variables. Remove startup hooks that
  source `set_env.sh`. Use `${CANN_HOME}/arch-linux` for architecture-specific
  libraries. Avoid image-wide device visibility or HCCL preload settings.

## Device work and diagnostics

Use [the queue guide](../TASK_QUEUE.md) for the complete launch procedure on
`hng-atlas01/02/03` and `aisrv05`. Mount only `/usr/local/Ascend/driver` from
the host's Ascend tree. Join the queue volume, use
[attach-taskqueue.sh](../scripts/attach-taskqueue.sh) and confirm the join
with `task-submit --list`. Multi-card and HCCL jobs require `--pid=host`.

Submit every device command, including `npu-smi`, device pytest and torchrun,
through `task-submit --device auto`. Request `--device-num N` for multiple
cards. Use a single-quoted `--run` payload so `$TASK_DEVICE` expands inside
the job. Never choose physical IDs or nest submissions. For PyPTO or Simpler
jobs requiring HCCL, prefix the test command **inside** that payload with
`LD_PRELOAD=${CANN_HOME}/arch-linux/lib64/libhccl.so`. A preload in the
client shell can kill the queue client with exit 137.

Treat device commands printed by build scripts as unqueued examples. For
the [A5 URMA smoke test](../TASK_QUEUE.md#a5-urma-smoke-test), precompile
both cases, request two cards and omit the HCCL preload. On `aisrv05` use
`--ptoas none` to keep the pinned assembler. Only the board precheck uses
the granted physical IDs. Pass the logical IDs to pytest.

## Troubleshooting

| Symptom | First checks |
|---|---|
| Missing `ChipBufferSpec`, `DataType` or stale bindings | Follow the [rebuild skill](../build_skills/SKILL.md) to compare the parent gitlink, runtime checkout and installed native stamp. Preserve local changes. Restore the pinned submodule before reinstalling the matching targets. |
| `import pypto` resolves to CANN's unrelated distribution | Inspect `pypto.__file__` and `pypto.pypto_core.__file__`. Check the image install and `/opt/python-site/site` symlink. The CANN entrypoint can prepend its paths again. |
| Missing `scikit_build_core` or PTOAS requests `Python.h` | Check `sys.executable`, the cp310 wrapper and `PTOAS_ROOT`. Installing development headers can mask a shadowed assembler. |
| Assembler checksum mismatch or unknown operation | Compare the exact release, wheel architecture and digest to the pinned `versions.env`. Check the binary selected at runtime before changing a pin. |
| A5 build lacks `HCOMM_CCU_RES_TYPE_CASC_CNT` | Check the 950 base and `--a5` defaults. The A5 runtime requires the CANN 9.3 line. |
| `aclInit` or HCCL initialization failure | Verify the queue grant, driver mount, PID namespace, job-scoped preload and network interface. Check for fork after ACL initialization. For `507899` see [driver and CANN compatibility](issue_0.md). |
| URMA domain allocation fails with code -4 | Inspect `$ASCEND_PROCESS_LOG_PATH/debug/plog` for missing UB links. Check topology through the queue. A PCIe-only pair lacks the required fabric. See [A5 guidance](../TASK_QUEUE.md#a5-urma-smoke-test). |
| VS Code hangs on attach | Check shell startup and inherited preloads. See the [attach incident](issue_vscode_summary.md). |
| `WORKDIR: command not found` or failed `COPY` | Check for a dangling continuation on the previous `RUN` and confirm the build context. |
| Missing `tensor.h` or unexpected GCC | Check `SIMPLER_ROOT` against the intended source tree. Check `gcc-15 -dumpversion` and the build log for compiler fallback warnings. |
