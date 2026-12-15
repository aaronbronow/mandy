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
ZLIB_VERSION="${ZLIB_VERSION:-1.3.1}"

UNAME_M="$(uname -m)"
case "$UNAME_M" in
  x86_64) MUSL_ARCH="x86_64" ;;
  aarch64|arm64) MUSL_ARCH="aarch64" ;;
  *) MUSL_ARCH="$UNAME_M" ;;
esac

make jar

COMMON_ARGS=(
  -jar "$UBER_JAR"
  mandy
  --no-fallback
  --initialize-at-build-time
  -H:+UnlockExperimentalVMOptions
  "-H:IncludeResources=(base|posix_discovery|ubuntu_discovery)\\.ys|VERSION|shims/.*"
  -H:+ReportExceptionStackTraces
)

setup_musl_toolchain() {
  local musl_cc="${MUSL_ARCH}-linux-musl-gcc"
  local zlib_prefix="$REPO_ROOT/.cache/musl-zlib-${MUSL_ARCH}"
  local musl_bin="$REPO_ROOT/.cache/musl-bin"

  if command -v "$musl_cc" >/dev/null 2>&1 && [ -f "${zlib_prefix}/lib/libz.a" ]; then
    return 0
  fi

  if [ ! -f "${zlib_prefix}/lib/libz.a" ]; then
    echo "Building static musl zlib-${ZLIB_VERSION} for ${MUSL_ARCH}..."
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    local tar_path="${tmp_dir}/zlib-${ZLIB_VERSION}.tar.gz"
    if ! curl -fsSL "https://zlib.net/zlib-${ZLIB_VERSION}.tar.gz" -o "$tar_path"; then
      curl -fsSL "https://github.com/madler/zlib/releases/download/v${ZLIB_VERSION}/zlib-${ZLIB_VERSION}.tar.gz" -o "$tar_path"
    fi
    tar -xzf "$tar_path" -C "$tmp_dir"
    (
      cd "${tmp_dir}/zlib-${ZLIB_VERSION}"
      CC=musl-gcc ./configure --static --prefix="$zlib_prefix" >/dev/null
      make -j"$(nproc 2>/dev/null || echo 2)" >/dev/null
      make install >/dev/null
    )
    rm -rf "$tmp_dir"
  fi

  mkdir -p "$musl_bin"
  cat > "${musl_bin}/${musl_cc}" <<EOF
#!/usr/bin/env bash
exec musl-gcc -I"${zlib_prefix}/include" -L"${zlib_prefix}/lib" "\$@"
EOF
  chmod +x "${musl_bin}/${musl_cc}"
  export PATH="${musl_bin}:${PATH}"
}

if command -v musl-gcc >/dev/null 2>&1; then
  setup_musl_toolchain
  echo "Building static musl native binary..."
  if native-image "${COMMON_ARGS[@]}" --static --libc=musl; then
    file mandy || true
    ldd mandy 2>&1 || true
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
    ldd mandy 2>&1 || true
    exit 0
  fi
  echo "Warning: --static-nolibc failed; falling back to standard dynamic native-image..." >&2
  native-image "${COMMON_ARGS[@]}"
  file mandy || true
  ldd mandy 2>&1 || true
else
  echo "Error: musl-gcc not found. Install musl-tools (and static zlib) or pass --allow-fallback." >&2
  exit 1
fi
