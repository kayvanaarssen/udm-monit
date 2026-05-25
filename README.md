# udm-monit

Installs [monit](https://mmonit.com/monit/) on a Ubiquiti Dream Machine and keeps it alive across firmware updates and reboots.

After a firmware update the monit binary disappears, but `/etc/monit/` persists. This script caches the binary there and registers a systemd boot unit that reinstalls monit automatically every time the machine starts.

## One-line install

SSH into your UDM, enter the UniFi OS shell, then run:

```sh
unifi-os shell
bash <(curl -fsSL https://raw.githubusercontent.com/kayvanaarssen/udm-monit/main/setup.sh)
```

## What it does

1. Installs monit via `apt`
2. Caches the binary to `/etc/monit/bin/monit` (persists across firmware updates)
3. Caches the `.deb` to `/data/monit/monit.deb` (offline reinstall fallback)
4. Writes `/etc/monit/reinstall.sh` — an idempotent boot script (persists)
5. Installs a systemd unit `monit-udm-boot.service` that runs `reinstall.sh` on every boot
6. Writes `/data/on_boot.d/10-monit.sh` if [on-boot-script](https://github.com/unifi-utilities/unifios-utilities/tree/main/on-boot-script) is installed

## Persistent files

| Path | Survives firmware update |
|------|--------------------------|
| `/etc/monit/bin/monit` | ✅ |
| `/etc/monit/reinstall.sh` | ✅ |
| `/etc/monit/monit-udm-boot.service` | ✅ |
| `/data/monit/monit.deb` | ✅ |
| `/data/on_boot.d/10-monit.sh` | ✅ |
| `/etc/systemd/system/monit-udm-boot.service` | ❌ wiped — rebuilt on next boot |

## Recovery flow after a firmware update

```
Boot
 │
 ├─ reinstall.sh runs (via systemd unit or on_boot.d)
 │
 ├─ monit binary missing?
 │   ├─ Reinstall from /data/monit/monit.deb   (no internet needed)
 │   ├─ Fall back to: apt install monit
 │   └─ Last resort: copy /etc/monit/bin/monit  to /usr/bin/monit
 │
 ├─ Systemd unit wiped? → restore from /etc/monit/monit-udm-boot.service
 │
 └─ Start monit.service
```

Logs: `/var/log/monit-reinstall.log`

## Manual reinstall

To reinstall immediately without rebooting:

```sh
bash /etc/monit/reinstall.sh
```

## monit configuration

Your existing `/etc/monit/monitrc` and `/etc/monit/conf.d/` configs are untouched. Add your service checks there as usual.
