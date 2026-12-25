#!/usr/bin/env bash
# Run on shasha-bot (native x86_64) or a 4K ARM64 machine, never on production PVCs.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

arch="$(uname -m)"
case "$arch" in
    x86_64) platform=linux/amd64 ;;
    aarch64) platform=linux/arm64 ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac
image="${BENCH_IMAGE:-pz-perf:local}"
modes="${BENCH_MODES:-default c1 interpreter}"
runtime="${BENCH_JAVA_RUNTIME:-bundled}"
timeout="${BENCH_TIMEOUT_SECONDS:-3600}"
run_id="pz-perf-$(date +%s)-$$"
output="${BENCH_OUTPUT:-/tmp/$run_id}"
mkdir -p "$output"
data="$run_id-game"
active=""
cleanup() {
    if [[ -n "$active" ]]; then docker rm -f -v "$active" >/dev/null 2>&1 || true; fi
    docker volume rm "$data" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for tool in docker helm shellcheck; do command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }; done
for script in scripts/entrypoint.sh scripts/healthcheck.sh scripts/security-updates.sh scripts/benchmark.sh; do bash -n "$script"; done
sh -n scripts/java-wrapper.sh
shellcheck scripts/entrypoint.sh scripts/healthcheck.sh scripts/security-updates.sh scripts/java-wrapper.sh scripts/benchmark.sh
python3 -m py_compile scripts/*.py
helm lint charts/project-zomboid-arm64 -f charts/project-zomboid-arm64/values-performance.yaml --set-string secret.existingName=benchmark-placeholder
helm template benchmark charts/project-zomboid-arm64 -f charts/project-zomboid-arm64/values-performance.yaml --set-string secret.existingName=benchmark-placeholder > "$output/helm.yaml"
docker buildx build --platform "$platform" --load -t "$image" . 2>&1 | tee "$output/build.log"
docker image inspect "$image" --format '{{.Os}}/{{.Architecture}}' | tee "$output/architecture.txt"
[[ "$(cat "$output/architecture.txt")" == "$platform" ]]
docker run --rm --entrypoint /usr/local/bin/java -e JAVA_RUNTIME=zulu "$image" -version 2>&1 | tee "$output/zulu-java.log"
docker volume create "$data" >/dev/null
printf 'mode,seconds_to_rcon,status\n' > "$output/results.csv"
# First install is measured separately: later modes use the same game depot,
# but get a fresh world/config volume. This avoids penalizing only one mode for download.
run_case() {
    local label="$1" mode="$2" update="$3"
    local status=timeout elapsed=0 start
    active="$run_id-$label"
    start=$SECONDS
    docker run -d --name "$active" --cpus "${BENCH_CPUS:-4}" --memory "${BENCH_MEMORY:-6g}" \
        --read-only --cap-drop ALL --security-opt no-new-privileges \
        -v "$data:/opt/zomboid" -v /home/pz -v /tmp \
        -e SERVER_NAME=benchmark -e SERVER_PUBLIC=false \
        -e SERVER_ADMIN_PASSWORD=local-benchmark-only -e SERVER_RCON_PASSWORD=local-benchmark-only \
        -e NO_STEAM="${BENCH_NO_STEAM:-true}" -e UPDATE_ON_START="$update" \
        -e JAVA_RUNTIME="$runtime" -e JAVA_JIT_MODE="$mode" \
        -e MEMORY_XMS=1G -e MEMORY_XMX=4G "$image" >/dev/null
    while (( SECONDS - start < timeout )); do
        if [[ "$(docker inspect --format '{{.State.Running}}' "$active")" != true ]]; then
            status=exited; break
        fi
        if docker exec "$active" /usr/local/bin/healthcheck.sh ready >/dev/null 2>&1; then
            status=ready; break
        fi
        sleep 5
    done
    elapsed=$((SECONDS - start))
    docker logs "$active" > "$output/$label.log" 2>&1 || true
    docker inspect --format '{{json .State}}' "$active" > "$output/$label-state.json"
    docker stats --no-stream "$active" > "$output/$label-stats.txt" 2>&1 || true
    docker stop -t 120 "$active" >/dev/null 2>&1 || true
    docker logs "$active" > "$output/$label.log" 2>&1 || true
    docker rm -v "$active" >/dev/null
    active=""
    printf '%s,%s,%s\n' "$label" "$elapsed" "$status" | tee -a "$output/results.csv"
    [[ "$status" == ready ]]
}
# ARM interpreter is the conservative initial-install baseline; native amd64 has no translation.
initial=default
[[ "$arch" != aarch64 ]] || initial=interpreter
run_case install "$initial" true
read -r -a mode_list <<< "$modes"
for mode in "${mode_list[@]}"; do
    case "$mode" in default|c1|interpreter) ;; *) echo "Invalid mode $mode" >&2; exit 1 ;; esac
    # run_case is not used inside a condition, so unexpected command errors remain fatal;
    # a failed sample stops this run to preserve its diagnostics.
    run_case "$mode" "$mode" false
done
echo "Results: $output/results.csv (logs and state files in $output)"
