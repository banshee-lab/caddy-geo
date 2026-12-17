# Repository Guidelines

## Project Structure & Module Organization

This repository builds and publishes a custom `caddy-waf` Debian package; it has no application source tree or test suite. `.github/workflows/build.yml` builds the Caddy binary, packages it, attests provenance, and publishes the signed apt repository. `CADDY_VERSION`, `MAXMIND_PLUGIN_VERSION`, and `CORAZA_PLUGIN_VERSION` are Renovate-managed inputs. `packaging/` contains nfpm metadata, the systemd unit and sysusers entry, package lifecycle scripts, apt configuration, the upgrade validation hook, and an example Caddyfile. `apt/conf/distributions` configures reprepro. `plan.md` records operational and migration decisions.

## Build, Test, and Development Commands

The release workflow is the authoritative end-to-end build. To build locally, install Go, `xcaddy`, and `nfpm`, then run:

```sh
CADDY_TAG="$(awk '!/^#/ && NF {print; exit}' CADDY_VERSION)"
PLUGIN_VERSION="$(awk '!/^#/ && NF {print; exit}' MAXMIND_PLUGIN_VERSION)"
CORAZA_PLUGIN_VERSION="$(awk '!/^#/ && NF {print; exit}' CORAZA_PLUGIN_VERSION)"
mkdir -p build
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 xcaddy build "$CADDY_TAG" \
  --with "github.com/porech/caddy-maxmind-geolocation@$PLUGIN_VERSION" \
  --with "github.com/corazawaf/coraza-caddy/v2@$CORAZA_PLUGIN_VERSION" \
  --output build/caddy
CADDY_UPSTREAM="${CADDY_TAG#v}" BUILD_N=1 GITHUB_REPOSITORY=OWNER/REPO \
  nfpm package --packager deb --config packaging/nfpm.yaml --target build/
```

Use an actual repository slug for `OWNER/REPO`. Check shell syntax with `bash -n packaging/scripts/*.sh packaging/lib/validate-upgrade`. Exercise package installation, apt signing, and upgrade validation only in a disposable Ubuntu VM.

## Coding Style & Naming Conventions

Use two spaces for YAML indentation, four spaces in shell scripts, and tabs in the Caddyfile example. Keep package paths and names consistent with `caddy-waf`. Version inputs must remain a `v`-prefixed stable semver tag; release tags use `v<Caddy-version>-<build-number>`. Keep GitHub Actions references compatible with Renovate’s digest-pinning configuration.

## Testing Guidelines

There is no automated test framework in this repository. For script changes, run the syntax check above. For packaging or hook changes, build the `.deb` and verify behavior in an Ubuntu VM before merging; never validate an upgrade hook against a production host.

## Commit & Pull Request Guidelines

The Git history currently contains only the initial commit, so no commit convention is established. Use a short imperative subject, such as `Fix apt signing configuration`. PRs should explain operational impact, list relevant checks, and include VM results for changes to package lifecycle, signing, or upgrade validation. Plugin version bumps require review of the plugin changes because the module handles request traffic.

## Security & Configuration

Never commit private signing keys, passphrases, or MaxMind credentials. Keep signing material in GitHub Actions secrets. Review changes to release permissions, apt signing, provenance, and the pre-install validation hook with particular care.
