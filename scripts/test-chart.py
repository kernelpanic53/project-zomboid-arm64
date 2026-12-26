"""Validate rendered chart defaults and volume combinations without a cluster."""
from pathlib import Path
import subprocess

import yaml

chart = Path(__file__).resolve().parents[1] / "charts/project-zomboid-arm64"


def render(*args):
    output = subprocess.check_output([
        "helm", "template", "verify", str(chart),
        "--set-string", "secret.existingName=test-secret", *args
    ], text=True)
    sts = next(doc for doc in yaml.safe_load_all(output) if doc and doc["kind"] == "StatefulSet")
    spec = sts["spec"]
    pod = spec["template"]["spec"]
    claims = {x["metadata"]["name"] for x in spec.get("volumeClaimTemplates", [])}
    volumes = {x["name"]: x for x in pod["volumes"]}
    container = pod["containers"][0]
    assert not claims.intersection(volumes)
    assert {x["name"] for x in container["volumeMounts"]} == claims.union(volumes)
    assert pod["nodeSelector"] == {"kubernetes.io/arch": "arm64"}
    assert container["image"] == container["image"].strip()
    env = {x["name"]: x.get("value") for x in container["env"]}
    assert env["MEMORY_XMS"] == "1G" and env.get("MEMORY_XMX", env["MEMORY"]) == "4G"
    assert env["UPDATE_ON_START"] == env["STEAMCMD_VALIDATE"] == "false"
    assert env["BOX64_DYNAREC"] == env["BOX64_DYNACACHE"] == "1"
    assert container["resources"]["limits"]["memory"] == "6Gi"
    return pod, claims, volumes, env


if __name__ == "__main__":
    _, claims, _, env = render()
    assert claims == {"config-data", "server-data"} and env["JAVA_JIT_MODE"] == "interpreter"
    pod, claims, volumes, env = render(
        "-f", str(chart / "values-performance.yaml"),
        "--set", "persistence.server.existingClaim=installed,imagePullSecrets[0].name=registry"
    )
    assert env["JAVA_JIT_MODE"] == "c1" and env["JVM_EXTRA_ARGS"] == "-XX:ActiveProcessorCount=4"
    assert pod["imagePullSecrets"] == [{"name": "registry"}]
    assert claims == {"config-data"} and volumes["server-data"]["persistentVolumeClaim"]["claimName"] == "installed"
    _, claims, volumes, _ = render("--set", "persistence.config.enabled=false")
    assert claims == {"server-data"} and "emptyDir" in volumes["config-data"]
    _, claims, volumes, _ = render("--set", "persistence.server.enabled=false,persistence.config.existingClaim=saves")
    assert not claims and "emptyDir" in volumes["server-data"]
    assert volumes["config-data"]["persistentVolumeClaim"]["claimName"] == "saves"
    print("Helm profiles and storage checks passed")
