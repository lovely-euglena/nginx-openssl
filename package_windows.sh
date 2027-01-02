#!/usr/bin/env bash
set -Eeuo pipefail

if [[ $# -ne 6 ]]; then
  echo "Usage: $0 <nginx_version> <openssl_version> <openssh_tag> <win32_openssh_tag> <build_target> <build_commit>" >&2
  exit 2
fi

NGINX_VERSION=$1
OPENSSL_VERSION=$2
OPENSSH_TAG=$3
WIN32_OPENSSH_TAG=$4
BUILD_TARGET=$5
BUILD_COMMIT=$6
OPENSSH_VERSION=$(sed -E 's/^V_([0-9]+)_([0-9]+)_P([0-9]+)$/\1.\2p\3/' <<<"$OPENSSH_TAG")
WIN32_OPENSSH_VERSION=${WIN32_OPENSSH_TAG#v}
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
DIST_DIR="${ROOT}/dist/${BUILD_TARGET}"
PACKAGE_NAME="nginx-build-${NGINX_VERSION}-openssl-${OPENSSL_VERSION}-openssh-${OPENSSH_VERSION}-${BUILD_TARGET}"
PACKAGE_DIR="${DIST_DIR}/${PACKAGE_NAME}"
SOURCE_DIR="${DIST_DIR}/.sources"
NATIVE_DIR="${DIST_DIR}/native"

for required_path in \
  "${NATIVE_DIR}/nginx.exe" \
  "${NATIVE_DIR}/openssl-${OPENSSL_VERSION}" \
  "${DIST_DIR}/portable-openssh/usr/bin/ssh.exe" \
  "${DIST_DIR}/portable-openssl-${OPENSSL_VERSION}" \
  "${DIST_DIR}/cygwin-runtime/bin" \
  "${DIST_DIR}/microsoft-openssh/ssh.exe" \
  "${SOURCE_DIR}/source-hashes.env" \
  "${SOURCE_DIR}/windows-dependencies.env"; do
  if [[ ! -e "$required_path" ]]; then
    echo "Required build output is missing: $required_path" >&2
    exit 1
  fi
done

source "${SOURCE_DIR}/source-hashes.env"
source "${SOURCE_DIR}/windows-dependencies.env"
rm -rf "$PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR/openssh" "$PACKAGE_DIR/microsoft-openssh" "$PACKAGE_DIR/cygwin-runtime"
cp -a "${NATIVE_DIR}/nginx.exe" "$PACKAGE_DIR/nginx.exe"
cp -a "${NATIVE_DIR}/openssl-${OPENSSL_VERSION}" "$PACKAGE_DIR/"
cp -a "${DIST_DIR}/portable-openssl-${OPENSSL_VERSION}" "$PACKAGE_DIR/"
cp -a "${DIST_DIR}/portable-openssh/." "$PACKAGE_DIR/openssh/"
cp -a "${DIST_DIR}/microsoft-openssh/." "$PACKAGE_DIR/microsoft-openssh/"
cp -a "${DIST_DIR}/cygwin-runtime/bin" "$PACKAGE_DIR/cygwin-runtime/"

NGINX_BINARY_SHA256=$(sha256sum "$PACKAGE_DIR/nginx.exe" | awk '{ print $1 }')
OPENSSL_BINARY_SHA256=$(sha256sum "$PACKAGE_DIR/openssl-${OPENSSL_VERSION}/bin/openssl.exe" | awk '{ print $1 }')
OPENSSH_BINARY_SHA256=$(sha256sum "$PACKAGE_DIR/openssh/usr/bin/ssh.exe" | awk '{ print $1 }')
cat >"${PACKAGE_DIR}/MANIFEST" <<EOF
build_target: ${BUILD_TARGET}
nginx_version: ${NGINX_VERSION}
openssl_version: ${OPENSSL_VERSION}
openssh_portable_version: ${OPENSSH_VERSION}
win32_openssh_version: ${WIN32_OPENSSH_VERSION}
nginx_source_tarball_sha256: ${nginx_source_tarball_sha256}
openssl_source_tarball_sha256: ${openssl_source_tarball_sha256}
openssh_source_tarball_sha256: ${openssh_source_tarball_sha256}
windows_pcre_directory: ${PCRE_DIR}
windows_zlib_directory: ${ZLIB_DIR}
windows_openssl_directory: ${OPENSSL_DIR}
windows_pcre_source_tarball_sha256: ${PCRE_TARBALL_SHA256}
windows_zlib_source_tarball_sha256: ${ZLIB_TARBALL_SHA256}
nginx_binary_sha256: ${NGINX_BINARY_SHA256}
openssl_binary_sha256: ${OPENSSL_BINARY_SHA256}
openssh_binary_sha256: ${OPENSSH_BINARY_SHA256}
build_commit: ${BUILD_COMMIT}
build_time_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

(
  cd "$PACKAGE_DIR"
  find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS
)
ARCHIVE="${PACKAGE_NAME}.tar.gz"
tar -C "$DIST_DIR" -czf "${DIST_DIR}/${ARCHIVE}" "$PACKAGE_NAME"
(cd "$DIST_DIR" && sha256sum "$ARCHIVE" > "${ARCHIVE}.sha256")
