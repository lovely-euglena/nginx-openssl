# nginx + OpenSSL build

This repository checks upstream releases daily and builds nginx and OpenSSL from freshly downloaded source archives in an `ubuntu:26.04` container. It tracks the latest nginx mainline release (odd minor version) and latest stable OpenSSL 4.x release. Both archives must pass GPG signature verification before compilation. Each build starts from scratch without a build cache.

The OpenSSL archive and detached signature are fetched from the GitHub release first. If either is unavailable, the build falls back to the corresponding file under `openssl.org/source`; signature verification remains mandatory. No SSH deployment or repository secrets are used. Release publishing uses the workflow's built-in `GITHUB_TOKEN` with `contents: write`.

## Automatic updates and releases

The **Check upstream and build release** workflow runs daily at 03:17 UTC on `main`. It can also be started manually from **Actions → Check upstream and build release → Run workflow** on `main` to check immediately. If the latest version pair already has a published release, the workflow skips compilation. A new pair triggers fresh source downloads, signature verification, compilation and tests. On success, the workflow appends the build manifest to [`build_log.md`](build_log.md), commits and pushes that record to `main`, creates the version tag on that commit, and publishes the package and its SHA256 sidecar to the [Releases page](https://github.com/lovely-euglena/nginx-openssl/releases).

Download `nginx-build-<nginx-version>-openssl-<openssl-version>.tar.gz` and its `.sha256` file from the Release. Verify the archive, extract it, and verify the contents:

```sh
sha256sum --check nginx-build-<nginx-version>-openssl-<openssl-version>.tar.gz.sha256
tar -xzf nginx-build-<nginx-version>-openssl-<openssl-version>.tar.gz
cd nginx-build-<nginx-version>-openssl-<openssl-version>
sha256sum --check SHA256SUMS
```

## Manually deploy on Ubuntu 26.04 x86_64

Run these commands as an administrator on the target server. Replace version placeholders with the values from the downloaded artifact.

1. Download the `.tar.gz` Release asset, verify its `.sha256` sidecar, extract it, and enter the package directory.
2. Back up the current binary and configuration, and record the old OpenSSL installation directory. Do not remove any old `/opt/openssl-*` directory yet:

   ```sh
   sudo cp -a /usr/sbin/nginx "/usr/sbin/nginx.backup.$(date +%Y%m%d%H%M%S)"
   sudo cp -a /etc/nginx "/etc/nginx.backup.$(date +%Y%m%d%H%M%S)"
   ls -ld /opt/openssl-*
   ```

3. Install the matching OpenSSL tree under `/opt`. Keep the tree owned by root, with the installation directory accessible (mode `755`); preserve the installed file modes:

   ```sh
   sudo install -d -o root -g root -m 755 /opt/openssl-<openssl-version>
   sudo cp -a openssl-<openssl-version>/. /opt/openssl-<openssl-version>/
   sudo chown -R root:root /opt/openssl-<openssl-version>
   sudo chmod 755 /opt/openssl-<openssl-version>
   ```

4. Test the new binary against the current configuration before installing it. Then install it and restart nginx (do not use `reload`):

   ```sh
   sudo ./nginx -t
   sudo install -m 755 -o root -g root nginx /usr/sbin/nginx
   sudo systemctl restart nginx
   ```

5. Verify the linked libraries, service, origin response, and post-quantum group negotiation:

   ```sh
   ldd /usr/sbin/nginx | grep -E 'lib(ssl|crypto)\.so'
   systemctl is-active nginx
   curl -sk -H 'Host: git.ygwill.top' https://127.0.0.1:36842/ -o /dev/null -w '%{http_code}\n'
   /opt/openssl-<openssl-version>/bin/openssl s_client \
     -connect 127.0.0.1:36842 -servername git.ygwill.top \
     -groups X25519MLKEM768 </dev/null 2>&1 | grep -E 'Negotiated TLS1.3 group|X25519MLKEM768'
   ```

   Confirm that `ldd` points to `/opt/openssl-<openssl-version>/lib64`, the service is `active`, the HTTP status is `200`, and the TLS group is `X25519MLKEM768`.

6. To roll back, reinstall the saved nginx binary and restart the service. Keep the previous `/opt/openssl-*` directory in place until the new build has been verified:

   ```sh
   sudo install -m 755 -o root -g root /usr/sbin/nginx.backup.<timestamp> /usr/sbin/nginx
   sudo systemctl restart nginx
   ```