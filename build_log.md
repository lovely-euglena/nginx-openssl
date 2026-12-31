# Build Log
## nginx-1.31.11-openssl-4.1.1

nginx_version: 1.31.11
openssl_version: 4.1.1
nginx_source_tarball_sha256: 70a9423c0adb82c6092ce2aed7b724c0fb5a50ca15749b1be36f5d76eb19915e
openssl_source_tarball_sha256: cb6a1080edd2f71fd0cf785d57df479fe67998aa166151f407cb50e50db8fc62
nginx_binary_sha256: 71a1e5462cfa99792676fd5a3736360d1df8d272c86247a032f8edde9a9395f7
build_commit: ac005b7043e8bed5d8f00dc53bd3f8e6e064d887
build_time_utc: 2026-12-31T11:42:17Z

nginx_configure_arguments:
./configure \
  --prefix=/etc/nginx \
  --sbin-path=/usr/sbin/nginx \
  --modules-path=/usr/lib/nginx/modules \
  --conf-path=/etc/nginx/nginx.conf \
  --error-log-path=/var/log/nginx/error.log \
  --http-log-path=/var/log/nginx/access.log \
  --pid-path=/run/nginx.pid \
  --lock-path=/run/nginx.lock \
  --http-client-body-temp-path=/var/cache/nginx/client_temp \
  --http-proxy-temp-path=/var/cache/nginx/proxy_temp \
  --http-fastcgi-temp-path=/var/cache/nginx/fastcgi_temp \
  --http-uwsgi-temp-path=/var/cache/nginx/uwsgi_temp \
  --http-scgi-temp-path=/var/cache/nginx/scgi_temp \
  --user=nginx --group=nginx \
  --with-compat --with-file-aio --with-threads \
  --with-http_addition_module --with-http_auth_request_module \
  --with-http_dav_module --with-http_flv_module --with-http_gunzip_module \
  --with-http_gzip_static_module --with-http_mp4_module \
  --with-http_random_index_module --with-http_realip_module \
  --with-http_secure_link_module --with-http_slice_module \
  --with-http_ssl_module --with-http_stub_status_module --with-http_sub_module \
  --with-http_v2_module --with-http_v3_module \
  --with-mail --with-mail_ssl_module \
  --with-stream --with-stream_realip_module --with-stream_ssl_module \
  --with-stream_ssl_preread_module \
  --with-cc-opt="-O2 -g -fstack-protector-strong -Wformat -Wno-error -fPIC -I$SSL/include" \
  --with-ld-opt="-L$SSL/lib64 -Wl,-rpath,$SSL/lib64 -Wl,-z,relro -Wl,-z,now"

$SSL=/opt/openssl-4.1.1

