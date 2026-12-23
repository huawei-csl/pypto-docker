---
name: pypto-container-rebuild
description: >-
  Rebuild PyPTO's native pypto_core extension or its pinned Simpler runtime in
  existing CANN and simulation containers. Use after a checkout, pull or C++
  edit, or to diagnose stale imports, runtime pin mismatches and CMake failures.
---

# Rebuild PyPTO inside a container

Use [Dockerfile maintenance](../dockerfile_skills/SKILL.md) for image changes.
The checks below run without cards. On every NPU host, read
[TASK_QUEUE.md](../TASK_QUEUE.md) before mounting devices. Submit all device
work, including diagnostics, through `task-submit --device auto`.

## Identify the active checkout

Work in the PyPTO root inside the container. Use the mounted checkout if it
differs from the image default. A mount over `/opt/pypto` replaces its source
tree but leaves the image's installed Python packages in place.

```bash
cd "${PYPTO_DIR:-/opt/pypto}"
python -c 'import sys; print(sys.executable, sys.version)'
python -m pip --version
git status --short
git diff --cached -- runtime
git submodule status --recursive
git rev-parse HEAD:runtime
```

Use the image's Python for both pip and pytest. Current CANN images use 3.12
and the simulator uses 3.10. On CANN, `$PTOAS_ROOT/bin/python` belongs to the
assembler's separate 3.10 environment. Leave its `bin` directory at the end of
`PATH`. Never reuse a host-built extension across Python ABIs or architectures.

| What changed | Action |
|---|---|
| Only tests | Run the affected tests. |
| Python sources | Check `pypto.__file__`. An editable install for this tree picks up edits in a new process. Refresh a regular image install once with the editable command below. |
| Native sources, headers, bindings, CMake inputs or Python ABI | Reinstall PyPTO. Reuse a compatible build directory. |
| Simpler revision or local runtime sources | Rebuild the runtime first. Reinstall PyPTO too if its native inputs changed. |

## Align submodules and build tools

After switching branches, compare `git rev-parse HEAD:runtime` with
`git -C runtime rev-parse HEAD` once the submodule is initialized. Check
`git -C runtime status --short` and the parent index for local work. Preserve
intentional overrides, staged gitlink changes and uncommitted edits. For a
clean checkout that should follow the parent commit, run from the PyPTO root

```bash
git submodule sync --recursive
git submodule update --init --recursive
git submodule status --recursive
```

A leading `-` indicates an uninitialized submodule, `+` a different commit and
`U` a conflict. Resolve conflicts first. Keep the runtime at the parent gitlink
for reproducible builds. The standalone Simpler image can have a different pin.
Check `runtime/pto_isa.pin` and `toolchain/versions.env` if the branch changed
the ISA or assembler inputs. Refresh the base image if its toolchain is stale.

The images already include build tools. If a tool is missing or the branch
changed its pins, install the checkout's exact set **before** building with
`--no-build-isolation`. This includes nanobind and the paired pytest plugins.

```bash
python -m pip install -r build-constraints.txt
```

## Rebuild the runtime when needed

Choose the target for the active **PyPTO** image. The A2/A3 image needs the
simulator for host tests. Selecting A5 on a 910B base can fail on missing
HCCL APIs. Neither platform needs external RDMA headers.

| PyPTO image | Run the matching assignment in the current shell |
|---|---|
| `pypto3-hw-native-sys:cann9` (A2/A3) | `targets='build_package_a2a3;build_package_sim'` |
| `pypto3-hw-native-sys:a5` | `targets='build_package_a5'` |
| `pypto3-hw-native-sys:sim` | `targets='build_package_sim'` |

Then run the install from the PyPTO root.

```bash
python -m pip install --no-build-isolation \
  --config-settings="build.targets=${targets:?Select the target for this image}" ./runtime
```

For a standalone `/opt/simpler` checkout, use the rebuild instructions in its
own Dockerfile. Those images also install Simpler's pinned Direct MPI wheels
and run `tools/ci/verify_direct_mpi.py`. Keep those dependencies separate from
the PyPTO runtime submodule.

## Reinstall PyPTO incrementally

From the PyPTO root in a provisioned image, run

```bash
python -m pip install -v --no-build-isolation --no-deps -e .
```

This runs scikit-build-core, reuses compatible Ninja outputs and refreshes the
installed extension. A first build can take minutes. An editable install still
needs this step after C++ changes. Use `--no-deps` only when dependencies are
already installed. If they changed, reconcile them with the image pins and
the checkout's `pyproject.toml` first.

## Verify in a fresh process

Run from the checkout root. The check works with both regular and editable
installs. Confirm the interpreter, native ABI, exported type, checked-out
runtime, parent gitlink and installed runtime stamp.

```bash
python - <<'PY' && python -m pytest -q tests/ut/core/test_dtype.py
from pathlib import Path
import sys
import sysconfig
import pypto
import pypto.pypto_core as core
from pypto.runtime.runtime_pin import check_runtime_pin

print(sys.executable, pypto.__file__, core.__file__)
assert core.__file__.endswith(sysconfig.get_config_var("EXT_SUFFIX"))
assert pypto.DataType is core.DataType
status = check_runtime_pin(checkout_root=Path.cwd())
print(status)
assert status.matches, "Installed Simpler must match the runtime checkout"
assert status.expected == status.pinned, "Runtime differs from the parent gitlink"
from simpler.task_interface import DataType
PY
```

The second runtime assertion checks a parent-pinned build. For a deliberate
runtime override, compare `status.expected` to the intended commit instead
and record the divergence. Keep the installed-versus-checkout check.

For an editable install, `pypto.__file__` should resolve under this checkout's
`python/pypto`. The native `.so` can legitimately live in `site-packages` or
`dist-packages`. Avoid forcing source or build paths onto `PYTHONPATH`. A
matching commit stamp cannot detect local edits, so rebuild after modifying
runtime code. A missing stamp or unavailable Git metadata leaves the revision
unverified, even when the `pypto-runtime-pin` CLI exits successfully.

Run the tests for the changed bindings too. In the simulator, run
`python examples/basics/01_hello_world.py` from the PyPTO root and check for
`OK`. Simpler may need network access to fetch its pinned PTO-ISA checkout
on first use. See the [simulation guide](../README.md#runtime-notes-local-simulation).
For hardware, use the [queued allreduce examples](../TASK_QUEUE.md) with
the requested card count and `$TASK_DEVICE`. Keep any HCCL preload inside the
submitted job.

## Troubleshoot without discarding the checkout

- **Missing CMake cache** — Run the editable install to configure the project.
  A standalone `cmake --build` needs an existing configuration.
- **Mixed generators, old mount path or ABI** — Inspect `CMAKE_GENERATOR`,
  `CMAKE_HOME_DIRECTORY` and `Python_EXECUTABLE` in `build/CMakeCache.txt`
  or `runtime/build/{wheel_tag}/CMakeCache.txt`. For a conflicting cache, add
  `--config-settings=build-dir=build-container` to the affected pip install.
  Choose an unused directory per project and ABI, then reuse that setting.
- **Missing nanobind or scikit-build-core** — Verify the interpreter and
  restore `build-constraints.txt`. For manual CMake configuration, obtain the
  package path with `python -m nanobind --cmake_dir` and use Ninja.
- **Stale or missing DataType** — Check the install log and the loaded paths.
  After a branch switch, recheck the runtime before diagnosing code generation.
  Restart any Python process that already loaded the old extension.
