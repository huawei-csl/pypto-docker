# AGENTS.md — working in pypto-docker

Dockerfiles and build scripts for the PyPTO stack (pypto, simpler, pto-isa, ptoas,
pypto-lib, pto-kernels, pytorch-hccl-tests) on Ascend 910B (CANN) and in simulation.
Repo: `github.com/huawei-csl/pypto-docker` (moved from `georgebisbas/pypto-docker`,
which is archived).

## Start here

Every `Dockerfile.*` opens with an **AGENT SUMMARY** block with the same keys:
`IMAGE`, `WHAT`, `BASE`, `BUILD`, `NEEDS NPU`, `PINS`, `VERIFY BUILD`, `COST`, `DOCS`.
Read that block first; the detailed BUILD / RUN / COMMANDS sections follow it.
`grep -A12 'AGENT SUMMARY' Dockerfile.*` gives the whole catalogue at once.

| Need | Dockerfile | Image | NPU? |
|---|---|---|---|
| pypto on real cards (A2/A3) | `Dockerfile.hw-native-sys.cann9.0` | `pypto3-hw-native-sys:cann9` | run |
| pypto on A5 (950 / URMA) | `Dockerfile.hw-native-sys.a5.cann9.0` | `pypto3-hw-native-sys:a5` | run |
| simpler only, real cards (A2/A3) | `Dockerfile.simpler.cann9.0` | `simpler-cann9` | run |
| simpler only, A5 (950 / URMA) | `Dockerfile.simpler.a5.cann9.0` | `simpler-a5` | run |
| pto-kernels (sim + real) | `Dockerfile.pto-kernels.cann9.0` | `pto-kernels:cann9` | real runs only |
| pypto-lib models, real cards (A2/A3) | `Dockerfile.pypto-lib.cann9.0` | `pypto-lib-hw-native-sys:cann9` | run |
| pypto-lib models, A5 | `Dockerfile.pypto-lib.a5.cann9.0` | `pypto-lib-hw-native-sys:a5` | run |
| HCCL benchmarks | `Dockerfile.pytorch-hccl-tests.cann9.0` | `pytorch-hccl-tests:cann9` | run |
| personal dev layers | `Dockerfile.{hw-native-sys,simpler}.dev.cann9.0` | `pypto3-dev:cann9`, `simpler-dev:cann9` | run |
| pypto / simpler / pypto-lib simulation | `Dockerfile.*.sim.ubuntu22.04` | `*:sim` | never |
| experimental local overlays | `Dockerfile.hw-native-sys.sim.local*` | personal | never |

## Rules

1. **NPU hosts use the queue.** On `hng-atlas01/02/03` every command that touches a
   card goes through `task-submit --device auto … --run '…'`. Never pick a card by
   hand, never run device pytest/torchrun directly. Read [TASK_QUEUE.md](TASK_QUEUE.md)
   before running anything with `/dev` mounted. Builds and `VERIFY BUILD` checks
   (no device flags) touch no card and need no queue.
2. **Build with the scripts**, not ad-hoc commands:
   `scripts/build-npu-images.sh [--a5] [pypto|simpler|pto-kernels|all]`,
   `scripts/build-sim-images.sh [pypto|simpler|all]`,
   `scripts/build-npu-dev-images.sh [pypto|simpler|all]`.
   Layered images (`pypto-lib`, `*.dev`) need their base image built first.
3. **Shared tags.** On shared hosts, tags like `pypto3-hw-native-sys:cann9` are used by
   other people's containers. Before rebuilding, keep the old image:
   `docker tag <tag> <tag>-prev-YYYYMMDD`.
4. **Pins are exact.** Bump `*_COMMIT` / `*_VERSION` ARGs, update the matching header
   comments, then run `scripts/dockerfile-sync-check.sh` (checks every pin against
   upstream CI). Never relax a pin to `>=`.
5. **No secrets in images.** Never pass tokens via `--build-arg` (they land in the
   image history); use `-e` at `docker run`. Personal git identity goes in
   `scripts/dev-identity.env` (gitignored), never in a committed file.
6. **Don't mount `/usr/local/Ascend`** from the host (shadows the image's CANN);
   mount only `/usr/local/Ascend/driver`. Multi-card / HCCL runs need `--pid=host`.
   Never set `LD_PRELOAD` image-wide or before `task-submit`; scope it to the job
   command (see TASK_QUEUE.md pitfall P1).
7. **A2/A3 RDMA build headers.** Since simpler PR #3467 the A2/A3 onboard runtime
   compiles RDMA by default and needs HCCP (`hccp.h`/`hccp_common.h`) + libibverbs
   headers. The A2/A3 CANN images (`Dockerfile.{hw-native-sys,simpler}.cann9.0`)
   mirror pypto CI: run `prepare_a2a3_rdma.sh`, stage pinned rdma-core v44.0 headers
   (`RDMA_CORE_REVISION`/`RDMA_CORE_SHA256`) into `build/ci-rdma`, preserve it during
   cleanup, and do not apt-install `libibverbs-dev`. A5 files (`*.a5.cann9.0`) use
   pinned PTO-ISA RDMA headers and need none of this. Keep the pins in sync with
   `scripts/dockerfile-sync-check.sh`.

## Where things are

- [README.md](README.md): full build/run guide and runtime notes.
- [TASK_QUEUE.md](TASK_QUEUE.md): queue-joined containers, verified commands, pitfalls.
- [dockerfile_skills/SKILL.md](dockerfile_skills/SKILL.md): maintenance checklists
  (pin bumps, CI alignment, troubleshooting tree).
- [build_skills/SKILL.md](build_skills/SKILL.md): build-side notes.
- `scripts/`: build scripts, `attach-taskqueue.sh`, `queue-smoke.sh`, `dockerfile-sync-check.sh`.

## When you change a Dockerfile

Keep its AGENT SUMMARY block accurate (tag, base, pins, verify command, cost), keep the
RUN/COMMANDS blocks in their direct form (the queue wrapper is documented once, in
TASK_QUEUE.md), and build it once before committing. A2/A3 and A5 are separate
Dockerfiles (`*.cann9.0` vs `*.a5.cann9.0`); only the A2/A3 files carry the HCCP +
rdma-core staging. Keep in-container rebuild recipes sourcing `build/ci-rdma/env.sh`
plus `CMAKE_INCLUDE_PATH` where applicable.
