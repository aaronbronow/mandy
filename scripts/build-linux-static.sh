#!/usr/bin/env bash
set -euo pipefail

ALLOW_FALLBACK=0
for arg in "$@"; do
  case "$arg" in
    --allow-fallback) ALLOW_FALLBACK=1 ;;
    -h|--help)
      echo "Usage: $0 [--allow-fallback]"
      echo "Build a static Linux GraalVM native-image binary for Mandy."
      exit 0
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

VERSION="$(tr -d '[:space:]' < VERSION)"
UBER_JAR="target/mandy-${VERSION}-standalone.jar"

make jar

COMMON_ARGS=(
  -jar "$UBER_JAR"
  mandy
  --no-fallback
  --initialize-at-build-time
  -H:+UnlockExperimentalVMOptions
  "-H:IncludeResources=(base|posix_discovery|ubuntu_discovery)\\.ys|VERSION"
  -H:+ReportExceptionStackTraces
)

if command -v musl-gcc >/dev/null 2>&1; then
  echo "Building static musl native binary..."
  if native-image "${COMMON_ARGS[@]}" --static --libc=musl; then
    file mandy || true
    exit 0
  fi
  if [ "$ALLOW_FALLBACK" -eq 0 ]; then
    echo "Error: static musl build failed (pass --allow-fallback to try --static-nolibc / dynamic)" >&2
    exit 1
  fi
  echo "Warning: --static --libc=musl failed; falling back to --static-nolibc..." >&2
fi

if [ "$ALLOW_FALLBACK" -eq 1 ]; then
  if native-image "${COMMON_ARGS[@]}" --static-nolibc; then
    file mandy || true
    exit 0
  fi
  echo "Warning: --static-nolibc failed; falling back to standard dynamic native-image..." >&2
  native-image "${COMMON_ARGS[@]}"
  file mandy || true
else
  echo "Error: musl-gcc not found. Install musl-tools (and static zlib) or pass --allow-fallback." >&2
  exit 1
fi
