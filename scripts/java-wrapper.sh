#!/bin/sh
set -eu

SERVER_DIR="${PZ_SERVER_DIR:-/opt/zomboid}"
if [ "${JAVA_RUNTIME:-bundled}" = "zulu" ]; then
    JAVA_BIN="/opt/zulu-jre/bin/java"
else
    JAVA_BIN="${SERVER_DIR}/jre64/bin/java"
fi

if [ ! -x "$JAVA_BIN" ]; then
    echo "ERROR: selected Java runtime not found at $JAVA_BIN" >&2
    exit 1
fi

export LD_LIBRARY_PATH="${SERVER_DIR}/linux64:${SERVER_DIR}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

case "$(uname -m)" in
    aarch64|arm64) exec /usr/local/bin/box64 "$JAVA_BIN" "$@" ;;
    x86_64|amd64) exec "$JAVA_BIN" "$@" ;;
    *) echo "Unsupported architecture" >&2; exit 1 ;;
esac
