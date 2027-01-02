#!/usr/bin/env bash
set -Eeuo pipefail

if [[ $# -ne 4 ]]; then
  echo "Usage: $0 <nginx_version> <openssl_version> <openssh_tag> <build_target>" >&2
  exit 2
fi

NGINX_VERSION=$1
OPENSSL_VERSION=$2
OPENSSH_TAG=$3
BUILD_TARGET=$4

if [[ ! $NGINX_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([A-Za-z0-9.-]*)?$ ]]; then
  echo "Invalid nginx version: $NGINX_VERSION" >&2
  exit 2
fi
if [[ ! $OPENSSL_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([A-Za-z0-9.-]*)?$ ]]; then
  echo "Invalid OpenSSL version: $OPENSSL_VERSION" >&2
  exit 2
fi
if [[ ! $OPENSSH_TAG =~ ^V_[0-9]+_[0-9]+_P[0-9]+$ ]]; then
  echo "Invalid OpenSSH source tag: $OPENSSH_TAG" >&2
  exit 2
fi
if [[ ! $BUILD_TARGET =~ ^[a-z0-9.-]+$ ]]; then
  echo "Invalid build target: $BUILD_TARGET" >&2
  exit 2
fi
OPENSSH_VERSION=$(sed -E 's/^V_([0-9]+)_([0-9]+)_P([0-9]+)$/\1.\2p\3/' <<<"$OPENSSH_TAG")

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK_DIR=$(mktemp -d)
trap 'rm -rf -- "$WORK_DIR"' EXIT

SSL="/opt/openssl-${OPENSSL_VERSION}"
NGINX_TARBALL="${WORK_DIR}/nginx-${NGINX_VERSION}.tar.gz"
OPENSSL_TARBALL="${WORK_DIR}/openssl-${OPENSSL_VERSION}.tar.gz"
OPENSSH_TARBALL="${WORK_DIR}/openssh-${OPENSSH_VERSION}.tar.gz"
NGINX_SIGNATURE="${NGINX_TARBALL}.asc"
OPENSSL_SIGNATURE="${OPENSSL_TARBALL}.asc"
GNUPGHOME="${WORK_DIR}/gnupg"
mkdir -m 700 "$GNUPGHOME"
export GNUPGHOME

download() {
  curl --fail --location --retry 3 --retry-all-errors --silent --show-error "$1" --output "$2"
}

verify_signature() {
  local signature=$1
  local archive=$2
  local trusted_fprs=("${@:3}")
  local status_file="${WORK_DIR}/gpg-status"

  gpg --batch --status-fd 1 --verify "$signature" "$archive" >"$status_file" 2>&1 || true
  local valid_fpr
  valid_fpr=$(awk '/^\[GNUPG:\] VALIDSIG / { print $3; exit }' "$status_file")

  if [[ -z "$valid_fpr" ]]; then
    echo "Signature verification did not produce VALIDSIG" >&2
    cat "$status_file" >&2
    return 1
  fi

  for fpr in "${trusted_fprs[@]}"; do
    if [[ "$valid_fpr" == "$fpr" ]]; then
      echo "Verified signature by trusted fingerprint: ${valid_fpr}"
      return 0
    fi
  done

  echo "Signature was valid, but signer ${valid_fpr} is not in the trusted fingerprint list" >&2
  cat "$status_file" >&2
  return 1
}

import_missing_trusted_keys() {
  local keyring_file=$1
  shift
  local trusted_fprs=("$@")
  local have_fprs

  gpg --batch --import "$keyring_file" >/dev/null 2>&1 || true
  have_fprs=$(gpg --batch --no-tty --list-keys --with-colons 2>/dev/null |
    awk -F: '$1 == "fpr" { print $10 }')

  for fpr in "${trusted_fprs[@]}"; do
    if ! grep -Fxq "$fpr" <<<"$have_fprs"; then
      echo "Trying to fetch missing nginx signing key: ${fpr}"
      gpg --batch --no-tty --keyserver hkps://keys.openpgp.org \
        --recv-keys "$fpr" >/dev/null 2>&1 || \
      gpg --batch --no-tty --keyserver hkps://keyserver.ubuntu.com \
        --recv-keys "$fpr" >/dev/null 2>&1 || true
    fi
  done

  have_fprs=$(gpg --batch --no-tty --list-keys --with-colons 2>/dev/null |
    awk -F: '$1 == "fpr" { print $10 }')
  local missing=()
  for fpr in "${trusted_fprs[@]}"; do
    if ! grep -Fxq "$fpr" <<<"$have_fprs"; then
      missing+=("$fpr")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "Missing trusted nginx signing keys: ${missing[*]}" >&2
    return 1
  fi
}

NGINX_TRUSTED_FINGERPRINTS=(
  "8540A6F18833A80E9C1653A42FD21310B49F6B46"
  "573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62"
  "9E9BE90EACBCDE69FE9B204CBCDCD8A38D88A2B3"
  "43387825DDB1BB97EC36BA5D007C8D7C15D87369"
)

echo "Downloading and verifying nginx ${NGINX_VERSION}"
download "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz" "$NGINX_TARBALL"
download "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz.asc" "$NGINX_SIGNATURE"
download "https://nginx.org/keys/nginx_signing.key" "${WORK_DIR}/nginx_signing.key"

import_missing_trusted_keys "${WORK_DIR}/nginx_signing.key" "${NGINX_TRUSTED_FINGERPRINTS[@]}"
verify_signature "$NGINX_SIGNATURE" "$NGINX_TARBALL" "${NGINX_TRUSTED_FINGERPRINTS[@]}"

OPENSSL_TRUSTED_FINGERPRINTS=(
  "B146647E45A7B33947AB226B2A2C87D161692D40"
  "C46ED3F2CBEFDA1FDAADA44264ED7B1DCCE71CB2"
)

echo "Downloading and verifying OpenSSL ${OPENSSL_VERSION}"
OPENSSL_RELEASE_URL="https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz"
OPENSSL_SOURCE_URL="https://www.openssl.org/source/openssl-${OPENSSL_VERSION}.tar.gz"

if ! download "$OPENSSL_RELEASE_URL" "$OPENSSL_TARBALL"; then
  echo "GitHub release archive unavailable; falling back to openssl.org/source"
  download "$OPENSSL_SOURCE_URL" "$OPENSSL_TARBALL"
fi
if ! download "${OPENSSL_RELEASE_URL}.asc" "$OPENSSL_SIGNATURE"; then
  echo "GitHub release signature unavailable; falling back to openssl.org/source"
  download "${OPENSSL_SOURCE_URL}.asc" "$OPENSSL_SIGNATURE"
fi

OPENSSL_KEYS_URLS=(
  "https://www.openssl.org/source/pubkeys.asc"
  "https://www.openssl.org/community/otc/openssl-keys.asc"
  "https://raw.githubusercontent.com/openssl/openssl/master/OPENSSL-KEYS.asc"
)

OPENSSL_KEYS_DOWNLOADED=0
for url in "${OPENSSL_KEYS_URLS[@]}"; do
  if curl -fsSL --retry 2 "$url" -o "${WORK_DIR}/openssl-keys.asc" 2>/dev/null; then
    gpg --batch --import "${WORK_DIR}/openssl-keys.asc" >/dev/null 2>&1 || true
    OPENSSL_KEYS_DOWNLOADED=1
    break
  fi
done

if [[ "$OPENSSL_KEYS_DOWNLOADED" != "1" ]]; then
  echo "Could not download the official OpenSSL keyring; trying keyserver"
fi

AVAILABLE_FPRS=$(gpg --batch --no-tty --list-keys --with-colons 2>/dev/null |
  awk -F: '$1 == "fpr" { print $10 }')

for fpr in "${OPENSSL_TRUSTED_FINGERPRINTS[@]}"; do
  if ! grep -Fxq "$fpr" <<<"$AVAILABLE_FPRS"; then
    echo "Fetching missing OpenSSL key ${fpr} from keyserver"
    gpg --batch --no-tty --keyserver hkps://keys.openpgp.org \
      --recv-keys "$fpr" >/dev/null 2>&1 || \
    gpg --batch --no-tty --keyserver hkps://keyserver.ubuntu.com \
      --recv-keys "$fpr" >/dev/null 2>&1 || true
  fi
done

AVAILABLE_FPRS=$(gpg --batch --no-tty --list-keys --with-colons 2>/dev/null |
  awk -F: '$1 == "fpr" { print $10 }')

for fpr in "${OPENSSL_TRUSTED_FINGERPRINTS[@]}"; do
  if ! grep -Fxq "$fpr" <<<"$AVAILABLE_FPRS"; then
    echo "Missing trusted OpenSSL signing key: ${fpr}" >&2
    echo "Available fingerprints:" >&2
    printf '  %s\n' $AVAILABLE_FPRS >&2
    exit 1
  fi
done

verify_signature "$OPENSSL_SIGNATURE" "$OPENSSL_TARBALL" "${OPENSSL_TRUSTED_FINGERPRINTS[@]}"

NGINX_TARBALL_SHA256=$(sha256sum "$NGINX_TARBALL" | awk '{ print $1 }')
OPENSSL_TARBALL_SHA256=$(sha256sum "$OPENSSL_TARBALL" | awk '{ print $1 }')
echo "Downloading OpenSSH portable ${OPENSSH_VERSION}"
download "https://github.com/openssh/openssh-portable/archive/refs/tags/${OPENSSH_TAG}.tar.gz" "$OPENSSH_TARBALL"
OPENSSH_TARBALL_SHA256=$(sha256sum "$OPENSSH_TARBALL" | awk '{ print $1 }')

tar -xzf "$OPENSSL_TARBALL" -C "$WORK_DIR"
tar -xzf "$NGINX_TARBALL" -C "$WORK_DIR"
tar -xzf "$OPENSSH_TARBALL" -C "$WORK_DIR"

echo "Building OpenSSL ${OPENSSL_VERSION}"
cd "${WORK_DIR}/openssl-${OPENSSL_VERSION}"
./config --prefix="$SSL" --openssldir=/etc/ssl --libdir=lib64 shared
make -j"$(nproc)"
make test
make install_sw

OPENSSL_VERSION_OUTPUT=$(
  PATH="${SSL}/bin:$PATH" LD_LIBRARY_PATH="${SSL}/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    "${SSL}/bin/openssl" version
)
if [[ "$OPENSSL_VERSION_OUTPUT" != "OpenSSL ${OPENSSL_VERSION} "* ]]; then
  echo "Unexpected installed OpenSSL version: ${OPENSSL_VERSION_OUTPUT}" >&2
  exit 1
fi

for library in libssl.so.4 libcrypto.so.4; do
  if [[ ! -e "${SSL}/lib64/${library}" ]]; then
    echo "Expected OpenSSL library not found: ${SSL}/lib64/${library}" >&2
    exit 1
  fi
  soname=$(readelf -d "${SSL}/lib64/${library}" | sed -n 's/.*SONAME.*\[\(.*\)\].*/\1/p')
  if [[ "$soname" != "$library" ]]; then
    echo "Unexpected SONAME for ${library}: ${soname:-missing}" >&2
    exit 1
  fi
done

echo "Building nginx ${NGINX_VERSION}"
cd "${WORK_DIR}/nginx-${NGINX_VERSION}"
configure_args=(
  --prefix=/etc/nginx
  --sbin-path=/usr/sbin/nginx
  --modules-path=/usr/lib/nginx/modules
  --conf-path=/etc/nginx/nginx.conf
  --error-log-path=/var/log/nginx/error.log
  --http-log-path=/var/log/nginx/access.log
  --pid-path=/run/nginx.pid
  --lock-path=/run/nginx.lock
  --http-client-body-temp-path=/var/cache/nginx/client_temp
  --http-proxy-temp-path=/var/cache/nginx/proxy_temp
  --http-fastcgi-temp-path=/var/cache/nginx/fastcgi_temp
  --http-uwsgi-temp-path=/var/cache/nginx/uwsgi_temp
  --http-scgi-temp-path=/var/cache/nginx/scgi_temp
  --user=nginx
  --group=nginx
  --with-compat
  --with-file-aio
  --with-threads
  --with-http_addition_module
  --with-http_auth_request_module
  --with-http_dav_module
  --with-http_flv_module
  --with-http_gunzip_module
  --with-http_gzip_static_module
  --with-http_mp4_module
  --with-http_random_index_module
  --with-http_realip_module
  --with-http_secure_link_module
  --with-http_slice_module
  --with-http_ssl_module
  --with-http_stub_status_module
  --with-http_sub_module
  --with-http_v2_module
  --with-http_v3_module
  --with-mail
  --with-mail_ssl_module
  --with-stream
  --with-stream_realip_module
  --with-stream_ssl_module
  --with-stream_ssl_preread_module
  "--with-cc-opt=-O2 -g -fstack-protector-strong -Wformat -Wno-error -fPIC -I${SSL}/include"
  "--with-ld-opt=-L${SSL}/lib64 -Wl,-rpath,${SSL}/lib64 -Wl,-z,relro -Wl,-z,now"
)
./configure "${configure_args[@]}"
make -j"$(nproc)"

LDD_OUTPUT=$(ldd objs/nginx)
printf '%s\n' "$LDD_OUTPUT"
if grep -Fq "not found" <<<"$LDD_OUTPUT"; then
  echo "nginx has unresolved shared-library dependencies" >&2
  exit 1
fi
for library in libssl.so.4 libcrypto.so.4; do
  if ! grep -Fq "${SSL}/lib64/${library}" <<<"$LDD_OUTPUT"; then
    echo "nginx is not linked to ${SSL}/lib64/${library}" >&2
    exit 1
  fi
done

NGINX_BUILD_INFO=$(objs/nginx -V 2>&1)
printf '%s\n' "$NGINX_BUILD_INFO"
if ! grep -Fq "built with OpenSSL ${OPENSSL_VERSION}" <<<"$NGINX_BUILD_INFO"; then
  echo "nginx build information does not report OpenSSL ${OPENSSL_VERSION}" >&2
  exit 1
fi
NGINX_BINARY_PATH="$PWD/objs/nginx"

echo "Building OpenSSH portable ${OPENSSH_VERSION}"
OPENSSH_SOURCE_DIR=$(find "$WORK_DIR" -maxdepth 1 -type d -name 'openssh-portable-*' -print -quit)
if [[ -z "$OPENSSH_SOURCE_DIR" ]]; then
  echo "Could not locate extracted OpenSSH source" >&2
  exit 1
fi
cd "$OPENSSH_SOURCE_DIR"
LDFLAGS="-Wl,-rpath,${SSL}/lib64" ./configure \
  --prefix=/usr \
  --sysconfdir=/etc/ssh \
  --with-ssl-dir="$SSL" \
  --with-zlib
make -j"$(nproc)"
OPENSSH_INSTALL_DIR="${WORK_DIR}/openssh-install"
make install DESTDIR="$OPENSSH_INSTALL_DIR"
OPENSSH_CLIENT="${OPENSSH_INSTALL_DIR}/usr/bin/ssh"
if [[ ! -x "$OPENSSH_CLIENT" ]]; then
  echo "OpenSSH client was not installed at the expected path" >&2
  exit 1
fi
OPENSSH_VERSION_OUTPUT=$("$OPENSSH_CLIENT" -V 2>&1)
printf '%s\n' "$OPENSSH_VERSION_OUTPUT"
if ! grep -Fq "OpenSSH_${OPENSSH_VERSION}" <<<"$OPENSSH_VERSION_OUTPUT"; then
  echo "Unexpected OpenSSH version: ${OPENSSH_VERSION_OUTPUT}" >&2
  exit 1
fi

DIST_DIR="${ROOT}/dist/${BUILD_TARGET}"
PACKAGE_NAME="nginx-build-${NGINX_VERSION}-openssl-${OPENSSL_VERSION}-openssh-${OPENSSH_VERSION}-${BUILD_TARGET}"
PACKAGE_DIR="${DIST_DIR}/${PACKAGE_NAME}"
mkdir -p "$DIST_DIR"
rm -rf -- "$PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR"
cp -a "$SSL" "${PACKAGE_DIR}/openssl-${OPENSSL_VERSION}"
install -m 755 "$NGINX_BINARY_PATH" "${PACKAGE_DIR}/nginx"
cp -a "$OPENSSH_INSTALL_DIR/usr" "${PACKAGE_DIR}/openssh"
NGINX_BINARY_SHA256=$(sha256sum "${PACKAGE_DIR}/nginx" | awk '{ print $1 }')
OPENSSH_BINARY_SHA256=$(sha256sum "$OPENSSH_CLIENT" | awk '{ print $1 }')
BUILD_COMMIT=${GITHUB_SHA:-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)}
BUILD_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)

cat >"${PACKAGE_DIR}/MANIFEST" <<EOF
build_target: ${BUILD_TARGET}
nginx_version: ${NGINX_VERSION}
openssl_version: ${OPENSSL_VERSION}
openssh_version: ${OPENSSH_VERSION}
nginx_source_tarball_sha256: ${NGINX_TARBALL_SHA256}
openssl_source_tarball_sha256: ${OPENSSL_TARBALL_SHA256}
openssh_source_tarball_sha256: ${OPENSSH_TARBALL_SHA256}
nginx_binary_sha256: ${NGINX_BINARY_SHA256}
openssh_binary_sha256: ${OPENSSH_BINARY_SHA256}
build_commit: ${BUILD_COMMIT}
build_time_utc: ${BUILD_TIME}

nginx_configure_arguments:
./configure \\
  --prefix=/etc/nginx \\
  --sbin-path=/usr/sbin/nginx \\
  --modules-path=/usr/lib/nginx/modules \\
  --conf-path=/etc/nginx/nginx.conf \\
  --error-log-path=/var/log/nginx/error.log \\
  --http-log-path=/var/log/nginx/access.log \\
  --pid-path=/run/nginx.pid \\
  --lock-path=/run/nginx.lock \\
  --http-client-body-temp-path=/var/cache/nginx/client_temp \\
  --http-proxy-temp-path=/var/cache/nginx/proxy_temp \\
  --http-fastcgi-temp-path=/var/cache/nginx/fastcgi_temp \\
  --http-uwsgi-temp-path=/var/cache/nginx/uwsgi_temp \\
  --http-scgi-temp-path=/var/cache/nginx/scgi_temp \\
  --user=nginx --group=nginx \\
  --with-compat --with-file-aio --with-threads \\
  --with-http_addition_module --with-http_auth_request_module \\
  --with-http_dav_module --with-http_flv_module --with-http_gunzip_module \\
  --with-http_gzip_static_module --with-http_mp4_module \\
  --with-http_random_index_module --with-http_realip_module \\
  --with-http_secure_link_module --with-http_slice_module \\
  --with-http_ssl_module --with-http_stub_status_module --with-http_sub_module \\
  --with-http_v2_module --with-http_v3_module \\
  --with-mail --with-mail_ssl_module \\
  --with-stream --with-stream_realip_module --with-stream_ssl_module \\
  --with-stream_ssl_preread_module \\
  --with-cc-opt="-O2 -g -fstack-protector-strong -Wformat -Wno-error -fPIC -I\$SSL/include" \\
  --with-ld-opt="-L\$SSL/lib64 -Wl,-rpath,\$SSL/lib64 -Wl,-z,relro -Wl,-z,now"

\$SSL=/opt/openssl-${OPENSSL_VERSION}
EOF

(
  cd "$PACKAGE_DIR"
  {
    find "openssl-${OPENSSL_VERSION}" -type f -print0
    find openssh -type f -print0
    printf '%s\0' nginx MANIFEST
  } | sort -z | xargs -0 sha256sum
) >"${PACKAGE_DIR}/SHA256SUMS"

echo "Created ${PACKAGE_DIR}"
