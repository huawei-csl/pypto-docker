---
name: pypto-container-rebuild
description: >-
  Rebuild PyPTO pypto_core after branch pull in hw-native-sys Docker (/opt/pypto
  or mounted workspace). Use for slow or failed pip install, cmake/nanobind/ninja
  errors, or broken pypto.pypto_core imports (e.g. DataType).
---

# PyPTO container rebuild (pypto_core)

Use this skill when working **inside a running Docker container** after `git pull`,
`git checkout`, or `git reset` on PyPTO — not when building the image itself (see
[dockerfile_skills/SKILL.md](../dockerfile_skills/SKILL.md)).

The images and `scripts/` live in this repo; this skill covers the in-container pypto
rebuild workflow.

The hw-native-sys images pre-install PyPTO via `pip install --no-build-isolation`
at image build time. That install does **not** leave a reusable `build/CMakeCache.txt`
for arbitrary SHAs you check out later.

---

## When to rebuild

| Change | Rebuild? |
|--------|----------|
| `src/`, `include/`, `python/bindings/` (C++ / codegen) | **Yes** |
| Branch pull / `git reset` on codegen fixes | **Yes** |
| Python-only (`python/pypto/`, tests) | Optional if `.so` unchanged |
| Simpler runtime only (`runtime/`) | Rebuild runtime only (below) |

---

## Working directories

| Image | `cd` to |
|-------|---------|
| `Dockerfile.hw-native-sys.cann9.0` (A2/A3 standalone) | `/opt/pypto` |
| `Dockerfile.hw-native-sys.a5.cann9.0` (A5 standalone) | `/opt/pypto` |

Use the **same** `python` / `pip` for configure and install (`which python3 pip`).

---

## Preferred path (after branch pull or C++ edit)

Aligns with image build in [Dockerfile.hw-native-sys.cann9.0](../Dockerfile.hw-native-sys.cann9.0):

```bash
cd /opt/pypto   # or /workspace/hw-native-sys/pypto

rm -rf build

pip install -e . --no-deps --no-build-isolation -v

python -c "import pypto.pypto_core as m; print(m.__file__, hasattr(m, 'DataType'))"
```

Expect a real `.so` path and `True` for `DataType`. If `__file__` is missing or
`unknown location`, the build failed or Python is loading a broken stub.

---

## Why `pip install -e ".[dev]"` feels forever

- PyPTO is a **large C++ extension** (scikit-build-core + CMake + Ninja, `RelWithDebInfo`).
- `[dev]` pulls extras (pytest, pyright, ruff, **clang-tidy**) — already in the image.
- First configure + compile can take many minutes on ARM / few cores.

For iteration in a pre-built image, prefer:

```bash
pip install -e . --no-deps --no-build-isolation -v
```

Use `".[dev]"` only when you need to (re)install dev tools on a bare machine.

---

## Incremental rebuild (after one successful pip install)

Once `build/CMakeCache.txt` exists with generator **Ninja**:

```bash
cmake --build build --target pypto_core -j"$(nproc)"
pip install -e . --no-deps --no-build-isolation
```

Quick pytest without refreshing site-packages (verify which `.so` loads):

```bash
export PYTHONPATH="$PWD/python:$PWD/build/python/bindings:$PYTHONPATH"
python -c "import pypto.pypto_core as m; print(m.__file__)"
pytest tests/st/distributed/test_l3_allreduce.py -v --platform=a2a3 --device=0,1 --forked
```

`__file__` should be under `build/python/bindings/`, not only `site-packages`.

---

## Manual CMake (optional)

Only if you must drive CMake yourself. **Always** use Ninja and nanobind’s CMake dir:

```bash
rm -rf build

cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -Dnanobind_DIR="$(python -c 'import nanobind; print(nanobind.cmake_dir())')"

cmake --build build --target pypto_core -j"$(nproc)"
pip install -e . --no-deps --no-build-isolation
```

If `import nanobind` fails:

```bash
pip install "nanobind>=2.0.0"
```

---

## Troubleshooting

| Symptom | Root cause | Fix |
|---------|------------|-----|
| `Error: not a CMake build directory (missing CMakeCache.txt)` | No configure yet after pull | Run preferred pip path above; do not `cmake --build` alone |
| `Could not find nanobind` (bare `cmake -B build`) | Manual cmake lacks scikit-build paths | Use pip path, or `-Dnanobind_DIR=...` (see above) |
| `ninja: error: Makefile:5: expected '=', got ':'` | **Makefile** cache + **Ninja** build (mixed generators) | `rm -rf build`, then pip install only |
| `gmake: Makefile: No such file or directory` | Incomplete / wrong generator cache | `rm -rf build`, then pip install |
| `ImportError: cannot import name 'DataType' from pypto.pypto_core` | Failed or partial install | `rm -rf build`, full pip reinstall, verify import |
| Stale codegen / missing passes after pull | Old `pypto_core.so` in site-packages | Rebuild; do not put `.../pypto/python` first on `PYTHONPATH` when testing the **image** install |

---

## Anti-patterns

- Running `cmake -B build` **without** `-G Ninja`, then `pip install -e` (pollutes `build/`).
- `cmake --build build` when `CMakeCache.txt` is missing.
- Full cold `pip install -e ".[dev]"` on every small C++ fix (use incremental path).
- Putting source `python/` ahead of site-packages when validating the **baked** image wheel.

---

## Simpler runtime only

If only `runtime/` (simpler submodule) changed:

```bash
cd /opt/pypto/runtime
# A2/A3 images: HCCP + rdma-core headers were staged at image build time.
# Source the generated env and include path before configuring (skip on A5/sim images).
. /opt/pypto/runtime/build/ci-rdma/env.sh
export CMAKE_INCLUDE_PATH="/opt/pypto/runtime/build/ci-rdma/include${CMAKE_INCLUDE_PATH:+:$CMAKE_INCLUDE_PATH}"
pip install --no-build-isolation \
  --config-settings "build.targets=build_package_a2a3;build_package_sim" .
```

Pass the targets explicitly (as the image build does): without them simpler builds its
default list, which includes the A5 onboard runtime and fails on CANN 9.0 ("A5 onboard build
requires CANN HCCL channel-config APIs"). On an A5 image (`Dockerfile.hw-native-sys.a5.cann9.0`)
use `build.targets=build_package_a5`; it needs no HCCP/rdma env (A5 RDMA uses pinned
PTO-ISA headers). On A2/A3 images never `rm -rf build/` — it deletes the staged
`build/ci-rdma` headers and `env.sh`. If you see `A2/A3 RDMA requires hccp.h and
hccp_common.h` or `infiniband/verbs.h`, source the env file as above (or re-run the
prepare script on a fresh checkout).

PyPTO’s distributed tests import `simpler.task_interface`; rebuild simpler **before**
re-running dist ST if runtime APIs changed.

---

## Related docs

| Topic | Location |
|-------|----------|
| Image build order | [dockerfile_skills/SKILL.md](../dockerfile_skills/SKILL.md) |
| Vec tile alignment / dist ST | [debugging_skills/SKILL.md](https://github.com/georgebisbas/pypto-tooling/blob/main/debugging_skills/SKILL.md) |
| 910B runbook | [bz910b-reproduce.md](https://github.com/georgebisbas/pypto-tooling/blob/main/bz910b-reproduce.md) |
| PyPTO upstream testing | `pypto/.claude/skills/testing/SKILL.md` |
