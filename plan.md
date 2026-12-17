# Plan: Caddy custom (xcaddy + Coraza WAF + MaxMind) como paquete `.deb` con repo apt propio

**Objetivo:** build propio de Caddy con whitelist/bloqueo por país y ASN desde el Caddyfile, empaquetado como `.deb` y publicado en un repo apt alojado en el mismo repo GitHub. El servidor se actualiza con apt (`unattended-upgrades`), validando la config con el binario nuevo **antes** de instalarlo.

## Decisiones

| Tema | Decisión |
|---|---|
| Arquitectura | linux/amd64, Ubuntu |
| Repo | público, un solo repo: build + paquete + repo apt |
| Plugins | `github.com/porech/caddy-maxmind-geolocation` y `github.com/corazawaf/coraza-caddy/v2`, versiones fijadas |
| Versiones de entrada | Renovate abre PR; el merge dispara el build |
| Distribución | repo apt firmado con GPG, publicado en GitHub Pages |
| Actualización | apt + `unattended-upgrades` (reemplaza a `caddyctl update`) |
| Versión del paquete | `<versión de caddy>-<build>`, ej. `2.10.2-7` |

---

## 1. Versionado del paquete (build automático)

El número principal es siempre la versión de Caddy y el número de build es la revisión Debian:

```
caddy 2.10.2 → 2.10.2-1, 2.10.2-2, 2.10.2-3 ...
caddy 2.11.0 → 2.11.0-1      (el build se reinicia a 1)
```

- Cada build incrementa el número, también si el cambio fue solo del plugin o un `workflow_dispatch` manual.
- dpkg ordena correctamente `2.10.2-9 < 2.10.2-10 < 2.11.0-1`.
- Fuente de verdad: los **tags de git** `v<caddy>-<n>`. El workflow calcula el siguiente:

```bash
CADDY="${CADDY_VERSION#v}"
git fetch --tags --force
LAST=$(git tag -l "v${CADDY}-*" | sed "s/^v${CADDY}-//" | grep -E '^[0-9]+$' | sort -n | tail -n1)
BUILD_N=$(( ${LAST:-0} + 1 ))
DEB_VERSION="${CADDY}-${BUILD_N}"
```

- El tag se crea y se pushea **antes** de publicar. Si algo falla después, queda un hueco en la numeración (inofensivo) pero nunca se reutiliza un número, que haría fallar a `reprepro` por checksums distintos.
- `concurrency: { group: release, cancel-in-progress: false }` serializa los builds para evitar colisiones.
- Renovate: ignorar prereleases de Caddy (`-beta`, `-rc`), porque el `-` rompería la lógica de revisión.

## 2. Estructura del repo

```
.github/workflows/build.yml
renovate.json
CADDY_VERSION                  # lo actualiza Renovate
MAXMIND_PLUGIN_VERSION         # lo actualiza Renovate
CORAZA_PLUGIN_VERSION          # lo actualiza Renovate
packaging/
  nfpm.yaml
  caddy.service
  caddy.sysusers
  scripts/
    postinstall.sh
    preremove.sh
  etc/
    apt.conf.d/52caddy-waf-unattended
    apt.conf.d/60caddy-waf-validate
  lib/validate-upgrade         # hook de validación pre-instalación
  examples/Caddyfile.example
apt/
  conf/distributions           # config de reprepro
```

## 3. Renovate

```
# CADDY_VERSION
# renovate: datasource=github-releases depName=caddyserver/caddy
v2.X.Y
```

```
# MAXMIND_PLUGIN_VERSION
# renovate: datasource=go depName=github.com/porech/caddy-maxmind-geolocation
vX.Y.Z
```

```
# CORAZA_PLUGIN_VERSION
# renovate: datasource=go depName=github.com/corazawaf/coraza-caddy/v2
vX.Y.Z
```

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": ["config:recommended", "helpers:pinGitHubActionDigests"],
  "recreateWhen": "never",
  "customManagers": [
    {
      "customType": "regex",
      "managerFilePatterns": ["/^CADDY_VERSION$/", "/^MAXMIND_PLUGIN_VERSION$/", "/^CORAZA_PLUGIN_VERSION$/"],
      "matchStrings": [
        "# renovate: datasource=(?<datasource>[a-z-]+) depName=(?<depName>\\S+)\\n(?<currentValue>\\S+)"
      ]
    }
  ]
}
```

> **Pendiente de verificar:** que el plugin tenga tags semver.
> `git ls-remote --tags https://github.com/porech/caddy-maxmind-geolocation`
> - Con tags: se fija `vX.Y.Z`.
> - Sin tags: pseudo-version `v0.0.0-<fecha>-<sha12>`; confirmar que Renovate genere el PR esperado.
> - Revisar el diff del plugin en cada PR: corre dentro del proxy con acceso a todo el tráfico.

## 4. Workflow (`build.yml`)

**Triggers:** `push` a `main` con `paths` (`CADDY_VERSION`, `MAXMIND_PLUGIN_VERSION`, `CORAZA_PLUGIN_VERSION`, `packaging/**`, `apt/**`, el workflow) y `workflow_dispatch`. Sin `schedule`.

**Permisos:** `contents: write`, `id-token: write`, `attestations: write`.

**Pasos**
1. Checkout con `fetch-depth: 0` (necesita los tags). `setup-go`, instalar `xcaddy` y `nfpm` con versiones fijadas.
2. Calcular `BUILD_N` y `DEB_VERSION` (sección 1); crear y pushear el tag `v<caddy>-<n>`.
3. Build:
   ```bash
   CGO_ENABLED=0 GOOS=linux GOARCH=amd64 xcaddy build "$CADDY_VERSION" \
     --with "github.com/porech/caddy-maxmind-geolocation@$PLUGIN_VERSION" \
     --with "github.com/corazawaf/coraza-caddy/v2@$CORAZA_PLUGIN_VERSION" \
     --output build/caddy
   ```
4. Sanity check: confirmar `http.matchers.maxmind_geolocation` y `http.handlers.coraza_waf` en `build/caddy list-modules`.
5. Empaquetar: `nfpm package -p deb -f packaging/nfpm.yaml` con `version: ${CADDY_UPSTREAM}` y `release: ${BUILD_N}`.
6. Atestación de procedencia (`actions/attest-build-provenance`) sobre el `.deb`.
7. Publicar el repo apt (sección 6).
8. Crear el GitHub Release con el `.deb` adjunto (respaldo de versiones que `reprepro` ya haya descartado).

## 5. Paquete `caddy-waf`

`packaging/nfpm.yaml` (esencial):

```yaml
name: caddy-waf
arch: amd64
version: ${CADDY_UPSTREAM}      # 2.10.2
release: ${BUILD_N}             # → Version: 2.10.2-7
maintainer: <nombre> <mail>
description: Caddy web server (custom build with Coraza WAF and MaxMind geolocation)
provides: [caddy]
conflicts: [caddy, caddy-geo]
replaces: [caddy, caddy-geo]
contents:
  - src: build/caddy
    dst: /usr/bin/caddy
  - src: packaging/caddy.service
    dst: /lib/systemd/system/caddy.service
  - src: packaging/caddy.sysusers
    dst: /usr/lib/sysusers.d/caddy.conf
  - src: packaging/lib/validate-upgrade
    dst: /usr/lib/caddy-waf/validate-upgrade
    file_info: { mode: 0755 }
  - src: packaging/etc/apt.conf.d/60caddy-waf-validate
    dst: /etc/apt/apt.conf.d/60caddy-waf-validate
    type: config|noreplace
  - src: packaging/etc/apt.conf.d/52caddy-waf-unattended
    dst: /etc/apt/apt.conf.d/52caddy-waf-unattended
    type: config|noreplace
  - src: packaging/examples/Caddyfile.example
    dst: /usr/share/doc/caddy-waf/Caddyfile.example
scripts:
  postinstall: packaging/scripts/postinstall.sh
  preremove: packaging/scripts/preremove.sh
```

- **No se empaqueta `/etc/caddy/Caddyfile`:** evita que un upgrade o la migración pisen tu config real. Solo hay un ejemplo en `/usr/share/doc`.
- `Conflicts/Replaces/Provides: caddy`: reemplaza el paquete `caddy` de Ubuntu y apt no lo vuelve a instalar. Antes de migrar, comparar `dpkg -L caddy` con el contenido del paquete propio para cubrir todos los archivos (units, etc.).

`caddy.sysusers`:
```
u caddy - "Caddy web server" /var/lib/caddy /usr/sbin/nologin
```

`caddy.service` (basada en la unit oficial):
```ini
[Unit]
Description=Caddy (custom build)
After=network-online.target
Wants=network-online.target

[Service]
Type=notify
User=caddy
Group=caddy
ExecStart=/usr/bin/caddy run --environ --config /etc/caddy/Caddyfile
ExecReload=/usr/bin/caddy reload --config /etc/caddy/Caddyfile --force
TimeoutStopSec=5s
LimitNOFILE=1048576
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
AmbientCapabilities=CAP_NET_BIND_SERVICE
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

`postinstall.sh`:
- `systemd-sysusers /usr/lib/sysusers.d/caddy.conf`
- `install -d -o caddy -g caddy /var/lib/caddy`
- `systemctl daemon-reload`, `systemctl enable caddy`
- Si Caddy estaba activo (upgrade): `systemctl restart caddy`. En la primera instalación **no** arranca el servicio, porque todavía puede no haber Caddyfile.

## 6. Repo apt en GitHub Pages

`apt/conf/distributions`:
```
Origin: <user>
Label: caddy-waf
Codename: stable
Architectures: amd64
Components: main
SignWith: <KEYID>
```

El workflow conserva las últimas tres versiones con `reprepro list` y `reprepro remove`; la versión de reprepro del runner no admite un campo `Limit` en `conf/distributions`.

**Publicación (paso del workflow)**
1. Checkout de la rama `gh-pages` (contiene `pool/`, `dists/` y `db/` de `reprepro`).
2. Importar la clave GPG desde el secret `APT_GPG_PRIVATE_KEY` (+ passphrase si la tiene).
3. `reprepro -b . includedeb stable build/caddy-waf_*.deb`
4. Exportar la clave pública a `key.asc`; agregar `.nojekyll`.
5. Commit **huérfano y force-push** a `gh-pages`, para que el historial no acumule un binario de ~40 MB por build.

**Settings del repo:** Pages → rama `gh-pages`, raíz. URL del repo apt: `https://<user>.github.io/<repo>`.

**Clave GPG:** dedicada para este repo, con vencimiento (p. ej. 2 años) y recordatorio de rotación. La privada solo en secrets de Actions. Validar la huella de `key.asc` por otro canal al primer uso.

## 7. Servidor: alta del repo

```bash
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL https://<user>.github.io/<repo>/key.asc -o /etc/apt/keyrings/caddy-waf.asc

sudo tee /etc/apt/sources.list.d/caddy-waf.sources <<'EOF'
Types: deb
URIs: https://<user>.github.io/<repo>
Suites: stable
Components: main
Signed-By: /etc/apt/keyrings/caddy-waf.asc
EOF

sudo apt update
```

## 8. Actualización automática

**`unattended-upgrades`** (`52caddy-waf-unattended`, viene en el paquete):
```
Unattended-Upgrade::Origins-Pattern { "o=<user>,n=stable"; };
Unattended-Upgrade::Automatic-Reboot "false";
```
El cadencia la marcan `apt-daily.timer` y `apt-daily-upgrade.timer` (diaria por defecto). Para algo más frecuente, hacer un override de ambos timers.

**Validación previa (`60caddy-waf-validate` + `validate-upgrade`)**
```
DPkg::Pre-Install-Pkgs { "/usr/lib/caddy-waf/validate-upgrade"; };
DPkg::Tools::Options::/usr/lib/caddy-waf/validate-upgrade::Version "3";
```
El hook recibe por stdin la lista de paquetes a instalar. Si encuentra `caddy-waf` con un `.deb` nuevo:
1. Extrae el binario a un directorio temporal bajo `/usr/lib/caddy-waf`:
   `dpkg-deb --fsys-tarfile <deb> | tar -xO ./usr/bin/caddy > $TMP/caddy`.
   No usar `/run`: suele estar montado con `noexec`, por lo que `systemd-run` no
   puede iniciar el binario extraído.
   Al desplegar este cambio, la actualización inicial requiere corregir también
   el hook ya instalado en el host: APT ejecuta la versión antigua antes de
   instalar el paquete nuevo.
2. Valida en sandbox:
   ```bash
   systemd-run --wait --pipe --collect \
     -p User=caddy -p ProtectSystem=strict -p ProtectHome=yes -p PrivateTmp=yes \
     -p ReadOnlyPaths=/etc/caddy -p ReadOnlyPaths=/var/lib/GeoIP \
     -p ReadWritePaths=/var/log/caddy \
     $TMP/caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
   ```
   (agregar `-p EnvironmentFile=...` si el Caddyfile usa variables de entorno).
3. Si falla, sale con código ≠ 0 y apt aborta la transacción antes de tocar el binario instalado. Limpia el temporal en cualquier caso.

> **Hay que probarlo en una VM:** confirmar que `unattended-upgrades` respeta el abort del hook y deja el sistema intacto.
> **Limitación:** el hook lo trae el paquete, así que la primera instalación no se valida. Ese paso se hace a mano durante la migración.

**Pérdida respecto a `caddyctl`:** no hay rollback automático por health check post-restart, porque `postinst` no puede reinstalar la versión previa mientras dpkg tiene el lock. La protección principal es la validación previa. Rollback manual: `apt install caddy-waf=<versión>` (el repo conserva las últimas 3; las anteriores están como asset en los Releases).

**Alertas:** `Unattended-Upgrade::Mail` y un drop-in `OnFailure=` en `apt-daily-upgrade.service` hacia mail/ntfy.

## 9. Bases GeoIP

- `geoipupdate` con `/etc/GeoIP.conf`: `EditionIDs GeoLite2-Country GeoLite2-ASN`, `DatabaseDirectory /var/lib/GeoIP`. Requiere cuenta gratuita de MaxMind; la clave en `/etc/GeoIP.conf` con permisos `0600`.
- Timer semanal con `Persistent=true`, y `systemctl reload caddy` al terminar.
- Verificar si el plugin recarga la base por sí solo o solo al provisionar; ante la duda, recargar.

## 10. Caddyfile (esbozo)

```caddyfile
(app) {
	reverse_proxy 127.0.0.1:8080
}

example.com {
	@allow_country maxmind_geolocation {
		db_path /var/lib/GeoIP/GeoLite2-Country.mmdb
		allow_countries AR UY CL
	}
	@allow_asn maxmind_geolocation {
		db_path /var/lib/GeoIP/GeoLite2-ASN.mmdb
		allow_asn 12345
	}

	route {
		handle @allow_country {
			import app
		}
		handle @allow_asn {
			import app
		}
		handle {
			respond "Forbidden" 403
		}
	}
}
```

> Verificar los nombres exactos de las directivas (`allow_countries`, `allow_asn`, `deny_*`, `UNK`) contra el README del **tag pineado**. Dos handles separados dan semántica OR (país **o** ASN).
> Detrás de proxy o CDN, definir `trusted_proxies` en el bloque global para que el matcher vea la IP real.

## 11. Migración desde el `caddy` de Ubuntu

1. Backup: `/etc/caddy`, `/var/lib/caddy` y la unit actual. Anotar `dpkg -L caddy`.
2. Agregar el repo (sección 7).
3. `sudo apt install caddy-waf`. Por `Conflicts/Replaces`, apt quita `caddy` sin purgarlo, así que `/etc/caddy` y `/var/lib/caddy` quedan intactos.
4. **No hacer `apt purge caddy` después:** podría borrar `/etc/caddy` o el usuario. Si se quiere limpiar el estado residual (`rc`), hacerlo solo con el backup a mano.
5. Validar a mano la primera vez: `sudo -u caddy /usr/bin/caddy validate --config /etc/caddy/Caddyfile`.
6. `sudo systemctl enable --now caddy`; verificar `caddy list-modules | grep maxmind`, `systemctl status caddy` y una prueba desde una IP permitida y otra bloqueada.
7. Forzar una pasada: `sudo unattended-upgrade --dry-run -d`.

**Ventana de corte:** unos segundos entre quitar el paquete viejo y arrancar el nuevo. Hacerlo en horario de bajo tráfico.

## 12. Seguridad y operación

- Hoy la autenticidad la da la firma GPG del repo apt; la atestación de procedencia se puede verificar a mano contra el `.deb` del Release.
- `actions` fijadas por SHA (Renovate las mantiene).
- Si se compromete la clave de firma o el secret, hay que rotarlos y republicar el repo.
- Tras cada upgrade hay una interrupción breve de conexiones (`restart`).
- Pages tiene límites blandos (~1 GB, 100 MB por archivo). Con 3 versiones de ~40 MB hay margen.

## 13. Orden de implementación

1. Verificar tags de los plugins y definir `MAXMIND_PLUGIN_VERSION` y `CORAZA_PLUGIN_VERSION`.
2. Crear el repo con los archivos de versión, `renovate.json` y activar Renovate.
3. Generar la clave GPG y cargar el secret.
4. `nfpm.yaml`, unit, `sysusers` y scripts. Instalar el `.deb` a mano en una VM Ubuntu.
5. Workflow: build + tag + deb con `workflow_dispatch`, comprobando que dos builds seguidos dan `-1` y `-2`.
6. Publicación en `gh-pages` y prueba de `apt install` desde la VM.
7. Hook de validación: probar un Caddyfile incompatible y confirmar que apt aborta sin tocar el binario.
8. `unattended-upgrades` con un ciclo real y `geoipupdate`.
9. Migrar el servidor real.
10. Dejar correr Renovate → merge → build → upgrade automático y revisar logs.
