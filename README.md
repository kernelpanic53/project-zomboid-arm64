# Project Zomboid ARM64

ARM64 Kubernetes/Docker image for the Project Zomboid dedicated server.


- Debian ARM64 runtime
- x86_64 SteamCMD under Box64 to install/update Steam AppID `380870`
- official Linux x86_64 Project Zomboid server files
- Box64 to run the x86_64 server/JRE on ARM64
- persistent game-install and server-config volumes
- non-root runtime user
- Helm chart with MetalLB/LoadBalancer-friendly UDP/TCP services

## Build

```bash
docker buildx build \
  --platform linux/arm64 \
  -t ghcr.io/kernelpanic53/project-zomboid-arm64:latest \
  --push .
```

## Kubernetes

Create a secret outside Helm values/history:

```bash
kubectl create namespace zomboid
kubectl -n zomboid create secret generic zomboid-secret \
  --from-literal=admin-password='CHANGE-ME' \
  --from-literal=rcon-password='CHANGE-ME-RCON' \
  --from-literal=server-password='CHANGE-ME-SERVER'

helm upgrade --install zomboid ./charts/project-zomboid-arm64 \
  -n zomboid \
  --set secret.existingName=zomboid-secret
```

The chart runs with a read-only root filesystem and uses ephemeral writable `/home/pz` and `/tmp` volumes. The chart defaults to a LoadBalancer Service and exposes UDP 16261, 16262,
8766, 8767 plus TCP 27015. For a home Kubernetes cluster, MetalLB is a good
fit.

## Important ARM64 limitation

Project Zomboid's Linux dedicated server is x86_64. This is therefore an
ARM64 compatibility image, not a native ARM64 server. Box64 is required.

Initial installation/update is done by SteamCMD at container startup into a
persistent PVC. Set `UPDATE_ON_START=true` to pick up a new Project
Zomboid build without rebuilding the image. Steam networking is enabled by
default; set `server.noSteam=true` for direct-connect mode.

## Security maintenance

The image upgrades Debian packages at build time. A weekly ARM64 rebuild pulls a fresh base image, refreshes Debian packages, scans the exact image it will publish, and blocks publication for fixable High/Critical Debian OS findings. Full OS and library scan reports are retained as workflow artifacts for 30 days. See [SECURITY.md](SECURITY.md) for scope and limits.


## Performance testing

This repository includes a native linux/amd64 build for comparison on an x86 VM and
retains the ARM64 build with the pinned Box64 0.4.4. The AMD64 run does not
exercise Box64. Buildx can cross-build ARM64 with existing QEMU/binfmt support,
but nested emulation on x86 is not a useful Raspberry Pi performance benchmark.

On your Ubuntu 24.04 VM, with Docker/Buildx, Helm, Python 3 and ShellCheck installed:

```bash
bash scripts/benchmark.sh
```

The script builds and validates the native image, renders Helm, performs an
initial game download, and compares default, C1 and interpreter Java startup
with fresh config volumes and the same installed depot. It waits for RCON to
listen (a startup proxy, not an end-to-end client test), saves timing, logs and
container state in /tmp, and deletes only the named benchmark containers and
volumes. It stops at the first unsuccessful sample. No ports are published and
Steam networking defaults to off for this test; set BENCH_NO_STEAM=false for a
separate Steam registration test. Ensure adequate VM disk and memory.

For a 4K-page ARM64 node, run the same script natively. Use
BENCH_MODES="interpreter c1" for an initial conservative comparison, then
BENCH_JAVA_RUNTIME=zulu for a separate Java patch comparison. A C1/JIT crash is
a useful result; inspect the captured logs before making it a default.

The new default skips SteamCMD after a complete install, and validation is
opt-in. To update deliberately use UPDATE_ON_START=true; add
STEAMCMD_VALIDATE=true for full verification. STEAMCMD_DYNAREC=1 is a separate
experiment, because SteamCMD networking has previously failed with dynarec.
Do not change several Box64 memory-model flags simultaneously. Keep the
conservative emulator flags fixed until the JVM comparison is complete.

The initial heap is now 1G and the max heap remains 4G by default. The chart
has an experimental values-performance.yaml overlay for C1, 4 visible CPUs
and a 6Gi container memory limit. Change the image tag to the experimental
image you built, and test with separate PVCs; the default ARM node selector
is unchanged. Box64 0.4.4 and PZ previously failed on a 16KiB kernel. The
entrypoint now fails early on non-4KiB ARM64 hosts unless explicitly overridden
with PZ_ALLOW_NON_4K_PAGES=true. A 4KiB host is not a guarantee of game stability.

### Repeat starts and Steam check

Install Python 3 with PyYAML (Ubuntu package `python3-yaml`) alongside the
tools above. Run from the repository root on the test host:

```bash
BENCH_RESTARTS=true BENCH_STEAM_TEST=true bash scripts/benchmark.sh
```

The opt-in restart cases reuse the cache directory across a fresh world and
then reuse both directories. AMD64 runs have no Box64 cache. A reused volume
does not prove a cache hit or a successful world save. Check server logs.
Each case saves CPU and memory samples during startup and, where available,
the cgroup memory peak in bytes at readiness. The last case enables Steam
with the initial JVM mode (override with BENCH_STEAM_MODE). RCON readiness
alone does not prove Steam registration or client connectivity. Inspect steam.log.
AMD64 defaults to JVM-managed compilation outside the chart. ARM64 retains
interpreter mode. C1 remains an opt-in experiment.
