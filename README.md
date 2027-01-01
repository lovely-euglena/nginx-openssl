# nginx + OpenSSL + OpenSSH builds

This repository checks upstream releases daily and builds nginx, OpenSSL, and Portable OpenSSH for Ubuntu 22.04, 24.04, and 26.04, plus Windows 10 and 11 targets. Windows builds use GitHub-hosted Windows Server runners with Cygwin for the portable Unix builds, and also compile Microsoft's native Win32-OpenSSH from its maintained source repository. Windows 10 uses the Windows Server 2022 runner; Windows 11 uses Windows Server 2025. These are compatibility-target builds, not runners running desktop Windows 10/11.

The workflow tracks nginx mainline (odd minor versions), stable OpenSSL 4.x, and stable Portable OpenSSH tags. nginx and OpenSSL source archives must pass GPG signature verification before compilation. Builds start from scratch without a build cache. No SSH deployment or repository secrets are used; release publishing uses the workflow's built-in `GITHUB_TOKEN` with `contents: write`.

The OpenSSL archive and detached signature are fetched from the GitHub release first. If either is unavailable, the build falls back to the corresponding file under `openssl.org/source`; signature verification remains mandatory.

## Automatic updates and releases

The **Check upstream and build release** workflow runs daily at 03:17 UTC on `main`. It can also be started manually from **Actions → Check upstream and build release → Run workflow** on `main`. If the latest version set already has a published release, compilation is skipped. Otherwise, the workflow builds five platform packages, records the build in [`build_log.md`](build_log.md), creates a version tag, and publishes the packages and their SHA256 sidecars to the [Releases page](https://github.com/lovely-euglena/nginx-openssl/releases).

Each release includes one `nginx-build-...-<target>.tar.gz` package and matching `.sha256` file for each target (`ubuntu-22.04`, `ubuntu-24.04`, `ubuntu-26.04`, `windows-10`, and `windows-11`). Verify and inspect a package with:

```sh
ASSET='nginx-build-<nginx>-openssl-<openssl>-openssh-<openssh>-ubuntu-24.04.tar.gz'
sha256sum --check "$ASSET.sha256"
tar -xzf "$ASSET"
cd "${ASSET%.tar.gz}"
sha256sum --check SHA256SUMS
```

Linux packages contain nginx, the matching OpenSSL installation tree, and Portable OpenSSH under `openssh/usr/`. Windows packages contain native MSVC builds of nginx and OpenSSL, Cygwin-built Portable OpenSSH with its OpenSSL build and runtime DLLs, and Microsoft's native OpenSSH under `microsoft-openssh/`.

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

## Windows packages

Windows packages contain native MSVC-built nginx and OpenSSL, Cygwin-built Portable OpenSSH, and Microsoft's native OpenSSH tools. The Portable OpenSSH executables need the bundled `cygwin-runtime/bin` and `portable-openssl-<version>` library directories on `PATH`; they are not native Windows builds. Microsoft's OpenSSH binaries are in `microsoft-openssh/` for manual installation or use.
