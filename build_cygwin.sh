#!/usr/bin/env bash
set -Eeuo pipefail

if [[ $# -ne 5 ]]; then
  echo "Usage: $0 <nginx_version> <openssl_version> <openssh_tag> <win32_openssh_tag> <build_target>" >&2
  exit 2
fi

NGINX_VERSION=$1
OPENSSL_VERSION=$2
OPENSSH_TAG=$3
WIN32_OPENSSH_TAG=$4
BUILD_TARGET=$5

if [[ ! $NGINX_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([A-Za-z0-9.-]*)?$ ||
      ! $OPENSSL_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([A-Za-z0-9.-]*)?$ ||
      ! $OPENSSH_TAG =~ ^V_[0-9]+_[0-9]+_P[0-9]+$ ||
      ! $WIN32_OPENSSH_TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ||
      ! $BUILD_TARGET =~ ^windows-(10|11)$ ]]; then
  echo "Invalid build versions or target" >&2
  exit 2
fi

OPENSSH_VERSION=$(sed -E 's/^V_([0-9]+)_([0-9]+)_P([0-9]+)$/\1.\2p\3/' <<<"$OPENSSH_TAG")
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK_DIR=$(mktemp -d)
trap 'rm -rf -- "$WORK_DIR"' EXIT
DIST_DIR="${ROOT}/dist/${BUILD_TARGET}"
SOURCE_DIR="${DIST_DIR}/.sources"
PORTABLE_OPENSSL="${DIST_DIR}/portable-openssl-${OPENSSL_VERSION}"
OPENSSH_TARBALL="${WORK_DIR}/openssh-${OPENSSH_VERSION}.tar.gz"
NGINX_TARBALL="${WORK_DIR}/nginx-${NGINX_VERSION}.tar.gz"
OPENSSL_TARBALL="${WORK_DIR}/openssl-${OPENSSL_VERSION}.tar.gz"
mkdir -p "$WORK_DIR/gnupg" "$DIST_DIR"
rm -rf "$SOURCE_DIR" "${DIST_DIR}/portable-openssh" "${DIST_DIR}/cygwin-runtime"
mkdir -p "$SOURCE_DIR"
chmod 700 "$WORK_DIR/gnupg"
export GNUPGHOME="$WORK_DIR/gnupg"

download() {
  curl --fail --location --retry 3 --retry-all-errors --silent --show-error "$1" --output "$2"
}

verify_signature() {
  local signature=$1 archive=$2; shift 2
  local status_file="${WORK_DIR}/gpg-status"
  gpg --batch --status-fd 1 --verify "$signature" "$archive" >"$status_file" 2>&1 || true
  local valid_fpr
  valid_fpr=$(awk '/^\[GNUPG:\] VALIDSIG / { print $3; exit }' "$status_file")
  for fpr in "$@"; do
    if [[ "$valid_fpr" == "$fpr" ]]; then
      echo "Verified source signature from ${fpr}"
      return 0
    fi
  done
  echo "Source signature is missing or untrusted for ${archive}" >&2
  cat "$status_file" >&2
  return 1
}

NGINX_TRUSTED_FINGERPRINTS=(
  "8540A6F18833A80E9C1653A42FD21310B49F6B46"
  "573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62"
  "9E9BE90EACBCDE69FE9B204CBCDCD8A38D88A2B3"
  "43387825DDB1BB97EC36BA5D007C8D7C15D87369"
)
OPENSSL_TRUSTED_FINGERPRINTS=(
  "B146647E45A7B33947AB226B2A2C87D161692D40"
  "C46ED3F2CBEFDA1FDAADA44264ED7B1DCCE71CB2"
)

download "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz" "$NGINX_TARBALL"
download "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz.asc" "${NGINX_TARBALL}.asc"
download "https://nginx.org/keys/nginx_signing.key" "${WORK_DIR}/nginx_signing.key"
gpg --batch --import "${WORK_DIR}/nginx_signing.key" >/dev/null 2>&1
verify_signature "${NGINX_TARBALL}.asc" "$NGINX_TARBALL" "${NGINX_TRUSTED_FINGERPRINTS[@]}"

OPENSSL_RELEASE_URL="https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz"
OPENSSL_SOURCE_URL="https://www.openssl.org/source/openssl-${OPENSSL_VERSION}.tar.gz"
if ! download "$OPENSSL_RELEASE_URL" "$OPENSSL_TARBALL"; then
  download "$OPENSSL_SOURCE_URL" "$OPENSSL_TARBALL"
fi
if ! download "${OPENSSL_RELEASE_URL}.asc" "${OPENSSL_TARBALL}.asc"; then
  download "${OPENSSL_SOURCE_URL}.asc" "${OPENSSL_TARBALL}.asc"
fi
for url in \
  "https://www.openssl.org/source/pubkeys.asc" \
  "https://www.openssl.org/community/otc/openssl-keys.asc" \
  "https://raw.githubusercontent.com/openssl/openssl/master/OPENSSL-KEYS.asc"; do
  if curl -fsSL --retry 2 "$url" -o "${WORK_DIR}/openssl-keys.asc" 2>/dev/null; then
    gpg --batch --import "${WORK_DIR}/openssl-keys.asc" >/dev/null 2>&1 || true
    break
  fi
done
verify_signature "${OPENSSL_TARBALL}.asc" "$OPENSSL_TARBALL" "${OPENSSL_TRUSTED_FINGERPRINTS[@]}"

download "https://github.com/openssh/openssh-portable/archive/refs/tags/${OPENSSH_TAG}.tar.gz" "$OPENSSH_TARBALL"
NGINX_TARBALL_SHA256=$(sha256sum "$NGINX_TARBALL" | awk '{ print $1 }')
OPENSSL_TARBALL_SHA256=$(sha256sum "$OPENSSL_TARBALL" | awk '{ print $1 }')
OPENSSH_TARBALL_SHA256=$(sha256sum "$OPENSSH_TARBALL" | awk '{ print $1 }')
tar -xzf "$NGINX_TARBALL" -C "$SOURCE_DIR"
tar -xzf "$OPENSSL_TARBALL" -C "$SOURCE_DIR"
tar -xzf "$OPENSSH_TARBALL" -C "$SOURCE_DIR"

NGINX_SOURCE="${SOURCE_DIR}/nginx-${NGINX_VERSION}"
OPENSSH_SOURCE=$(find "$SOURCE_DIR" -maxdepth 1 -type d -name 'openssh-portable-*' -print -quit)
if [[ ! -d "$NGINX_SOURCE" || -z "$OPENSSH_SOURCE" ]]; then
  echo "Could not locate extracted nginx or OpenSSH sources" >&2
  exit 1
fi

cd "$NGINX_SOURCE"
print_var() {
  make -f misc/GNUmakefile --eval="print_$1: ; @echo \$($1)" "print_$1"
}
OPENSSL_DIR="openssl-${OPENSSL_VERSION}"
PCRE_DIR=$(print_var PCRE)
ZLIB_DIR=$(print_var ZLIB)
OBJS_DIR=$(print_var OBJS)
for dependency in "$OPENSSL_DIR" "$PCRE_DIR" "$ZLIB_DIR" "$OBJS_DIR"; do
  if [[ -z "$dependency" ]]; then
    echo "Could not resolve nginx Windows dependency directories" >&2
    exit 1
  fi
done
DEPENDENCY_DIR="${NGINX_SOURCE}/${OBJS_DIR}/lib"
mkdir -p "$DEPENDENCY_DIR"
tar -xzf "$OPENSSL_TARBALL" -C "$DEPENDENCY_DIR"
download "https://github.com/PCRE2Project/pcre2/releases/download/${PCRE_DIR}/${PCRE_DIR}.tar.gz" "${WORK_DIR}/${PCRE_DIR}.tar.gz"
download "https://github.com/madler/zlib/releases/download/v${ZLIB_DIR#zlib-}/${ZLIB_DIR}.tar.gz" "${WORK_DIR}/${ZLIB_DIR}.tar.gz"
PCRE_TARBALL_SHA256=$(sha256sum "${WORK_DIR}/${PCRE_DIR}.tar.gz" | awk '{ print $1 }')
ZLIB_TARBALL_SHA256=$(sha256sum "${WORK_DIR}/${ZLIB_DIR}.tar.gz" | awk '{ print $1 }')
tar -xzf "${WORK_DIR}/${PCRE_DIR}.tar.gz" -C "$DEPENDENCY_DIR"
tar -xzf "${WORK_DIR}/${ZLIB_DIR}.tar.gz" -C "$DEPENDENCY_DIR"
printf 'OPENSSL_DIR=%s\nPCRE_DIR=%s\nZLIB_DIR=%s\nOBJS_DIR=%s\nPCRE_TARBALL_SHA256=%s\nZLIB_TARBALL_SHA256=%s\n' \
  "$OPENSSL_DIR" "$PCRE_DIR" "$ZLIB_DIR" "$OBJS_DIR" "$PCRE_TARBALL_SHA256" "$ZLIB_TARBALL_SHA256" \
  > "${SOURCE_DIR}/windows-dependencies.env"
printf 'nginx_source_tarball_sha256=%s\nopenssl_source_tarball_sha256=%s\nopenssh_source_tarball_sha256=%s\n' \
  "$NGINX_TARBALL_SHA256" "$OPENSSL_TARBALL_SHA256" "$OPENSSH_TARBALL_SHA256" \
  > "${SOURCE_DIR}/source-hashes.env"

echo "Building Cygwin OpenSSL ${OPENSSL_VERSION} for Portable OpenSSH"
CYGWIN_OPENSSL_SOURCE="${WORK_DIR}/openssl-cygwin-${OPENSSL_VERSION}"
cp -a "${SOURCE_DIR}/openssl-${OPENSSL_VERSION}" "$CYGWIN_OPENSSL_SOURCE"
mkdir -p "$PORTABLE_OPENSSL"
cd "$CYGWIN_OPENSSL_SOURCE"
./Configure Cygwin-x86_64 --prefix="$PORTABLE_OPENSSL" --libdir=lib shared
make -j"$(nproc)"
make test
make install_sw
PATH="${PORTABLE_OPENSSL}/bin:${PORTABLE_OPENSSL}/lib:$PATH" \
  "${PORTABLE_OPENSSL}/bin/openssl.exe" version | grep -F "OpenSSL ${OPENSSL_VERSION} "

echo "Building Portable OpenSSH ${OPENSSH_VERSION} for Cygwin"
cd "$OPENSSH_SOURCE"
PATH="${PORTABLE_OPENSSL}/bin:${PORTABLE_OPENSSL}/lib:$PATH" \
  LDFLAGS="-L${PORTABLE_OPENSSL}/lib" ./configure \
    --prefix=/usr \
    --sysconfdir=/etc/ssh \
    --with-ssl-dir="$PORTABLE_OPENSSL" \
    --with-zlib
PATH="${PORTABLE_OPENSSL}/bin:${PORTABLE_OPENSSL}/lib:$PATH" make -j"$(nproc)"
OPENSSH_INSTALL_DIR="${WORK_DIR}/openssh-install"
PATH="${PORTABLE_OPENSSL}/bin:${PORTABLE_OPENSSL}/lib:$PATH" make install DESTDIR="$OPENSSH_INSTALL_DIR"
if [[ ! -x "${OPENSSH_INSTALL_DIR}/usr/bin/ssh.exe" ]]; then
  echo "Cygwin OpenSSH client was not installed" >&2
  exit 1
fi
PATH="${PORTABLE_OPENSSL}/bin:${PORTABLE_OPENSSL}/lib:$PATH" \
  "${OPENSSH_INSTALL_DIR}/usr/bin/ssh.exe" -V 2>&1 | grep -F "OpenSSH_${OPENSSH_VERSION}"

rm -rf "${DIST_DIR}/portable-openssh" "${DIST_DIR}/cygwin-runtime"
mkdir -p "${DIST_DIR}/portable-openssh" "${DIST_DIR}/cygwin-runtime/bin"
cp -a "${OPENSSH_INSTALL_DIR}/usr/." "${DIST_DIR}/portable-openssh/"
find /usr/bin -maxdepth 1 -type f -iname '*.dll' -exec cp -p '{}' "${DIST_DIR}/cygwin-runtime/bin/" \;
