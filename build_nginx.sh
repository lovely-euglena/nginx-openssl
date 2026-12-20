#!/usr/bin/env bash
set -Eeuo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <nginx_version> <openssl_version>" >&2
  exit 2
fi

NGINX_VERSION=$1
OPENSSL_VERSION=$2

if [[ ! $NGINX_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([A-Za-z0-9.-]*)?$ ]]; then
  echo "Invalid nginx version: $NGINX_VERSION" >&2
  exit 2
fi
if [[ ! $OPENSSL_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([A-Za-z0-9.-]*)?$ ]]; then
  echo "Invalid OpenSSL version: $OPENSSL_VERSION" >&2
  exit 2
fi

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK_DIR=$(mktemp -d)
trap 'rm -rf -- "$WORK_DIR"' EXIT

SSL="/opt/openssl-${OPENSSL_VERSION}"
NGINX_TARBALL="${WORK_DIR}/nginx-${NGINX_VERSION}.tar.gz"
OPENSSL_TARBALL="${WORK_DIR}/openssl-${OPENSSL_VERSION}.tar.gz"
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
  local fingerprint=$3
  local status_file="${WORK_DIR}/gpg-status"

  gpg --batch --status-fd 1 --verify "$signature" "$archive" >"$status_file"
  if ! grep -Fq "[GNUPG:] VALIDSIG ${fingerprint}" "$status_file"; then
    echo "Signature was valid, but not from the pinned key ${fingerprint}" >&2
    cat "$status_file" >&2
    return 1
  fi
}

echo "Downloading and verifying nginx ${NGINX_VERSION}"
download "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz" "$NGINX_TARBALL"
download "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz.asc" "$NGINX_SIGNATURE"
download "https://nginx.org/keys/nginx_signing.key" "${WORK_DIR}/nginx_signing.key"

if ! gpg --batch --show-keys --with-colons "${WORK_DIR}/nginx_signing.key" |
  awk -F: '$1 == "fpr" { print $10 }' |
  grep -Fxq "D6786CE303D9A9022998DC6CC8464D549AF75C0A"; then
  echo "The nginx key file does not contain the pinned signing-key fingerprint" >&2
  exit 1
fi
gpg --batch --import "${WORK_DIR}/nginx_signing.key"
verify_signature "$NGINX_SIGNATURE" "$NGINX_TARBALL" \
  "D6786CE303D9A9022998DC6CC8464D549AF75C0A"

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
download "https://www.openssl.org/source/openssl-keys.asc" "${WORK_DIR}/openssl-keys.asc"

OPENSSL_SIGNING_FINGERPRINT="C46ED3F2CBEFDA1FDAADA44264ED7B1DCCE71CB2"
if ! gpg --batch --show-keys --with-colons "${WORK_DIR}/openssl-keys.asc" |
  awk -F: '$1 == "fpr" { print $10 }' |
  grep -Fxq "$OPENSSL_SIGNING_FINGERPRINT"; then
  echo "The official OpenSSL keyring does not contain the pinned release-signing key" >&2
  exit 1
fi
gpg --batch --import "${WORK_DIR}/openssl-keys.asc"
verify_signature "$OPENSSL_SIGNATURE" "$OPENSSL_TARBALL" "$OPENSSL_SIGNING_FINGERPRINT"

NGINX_TARBALL_SHA256=$(sha256sum "$NGINX_TARBALL" | awk '{ print $1 }')
OPENSSL_TARBALL_SHA256=$(sha256sum "$OPENSSL_TARBALL" | awk '{ print $1 }')

tar -xzf "$OPENSSL_TARBALL" -C "$WORK_DIR"
tar -xzf "$NGINX_TARBALL" -C "$WORK_DIR"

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

DIST_DIR="${ROOT}/dist"
PACKAGE_NAME="nginx-build-${NGINX_VERSION}-openssl-${OPENSSL_VERSION}"
PACKAGE_DIR="${DIST_DIR}/${PACKAGE_NAME}"
mkdir -p "$DIST_DIR"
rm -rf -- "$PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR"
cp -a "$SSL" "${PACKAGE_DIR}/openssl-${OPENSSL_VERSION}"
install -m 755 objs/nginx "${PACKAGE_DIR}/nginx"
NGINX_BINARY_SHA256=$(sha256sum "${PACKAGE_DIR}/nginx" | awk '{ print $1 }')
BUILD_COMMIT=${GITHUB_SHA:-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)}
BUILD_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)

cat >"${PACKAGE_DIR}/MANIFEST" <<EOF
nginx_version: ${NGINX_VERSION}
openssl_version: ${OPENSSL_VERSION}
nginx_source_tarball_sha256: ${NGINX_TARBALL_SHA256}
openssl_source_tarball_sha256: ${OPENSSL_TARBALL_SHA256}
nginx_binary_sha256: ${NGINX_BINARY_SHA256}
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
  find "openssl-${OPENSSL_VERSION}" \( -type f -o -type l \) -print0
  printf '%s\0' nginx MANIFEST
) | sort -z | xargs -0 sha256sum >"${PACKAGE_DIR}/SHA256SUMS"

echo "Created ${PACKAGE_DIR}"
