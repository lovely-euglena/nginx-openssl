# nginx + OpenSSL build

This repository builds nginx and OpenSSL from freshly downloaded source archives in an `ubuntu:26.04` container. Both archives must pass GPG signature verification before compilation. Every workflow run starts from scratch; no build cache is used. It does not deploy to a server and requires no repository secrets.

The OpenSSL archive and detached signature are fetched from the GitHub release first. If either is unavailable, the build falls back to the corresponding file under `openssl.org/source`; signature verification remains mandatory.

## Run a build

1. Open **Actions → Build nginx and OpenSSL → Run workflow**.
2. Enter both required versions, such as nginx `1.31.9` and OpenSSL `4.0.3`.
3. Wait for the workflow to finish successfully. The job summary includes the `MANIFEST`.
4. Download the artifact named `nginx-build-<nginx-version>-openssl-<openssl-version>` from the workflow run. Artifacts are retained for 90 days.

The downloaded artifact contains one top-level package directory with `nginx`, `openssl-<version>/`, `MANIFEST`, and `SHA256SUMS`. Extract it and enter that package directory, then verify the checksums:

```sh
cd nginx-build-<nginx-version>-openssl-<openssl-version>
sha256sum --check SHA256SUMS
```

## Manually deploy on Ubuntu 26.04 x86_64

Run these commands as an administrator on the target server. Replace version placeholders with the values from the downloaded artifact.

1. Download the artifact from the Actions run and extract it. Enter its top-level package directory.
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
