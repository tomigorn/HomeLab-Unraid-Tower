# Customizations on tower

What each stack changes beyond the plain image, and the check that proves it survived an update (`checks/post-update.d/<stack>.sh`). Same format as fastpi's `Docker/CUSTOMIZATIONS.md`.

| Run | Where |
|---|---|
| All checks | `bin/tower-post-update-check.sh all` (fastpi, never wakes tower) |
| One stack + policy gate | `bin/tower-post-update-check.sh nextcloud` |
| Container rules only | `python3 checks/scripts/tower_policy.py` (exceptions: `checks/policy-exceptions.toml`) |

## nextcloud
| Id | Customization | Why |
|---|---|---|
| `nextcloud.health` | healthchecks on all three containers | the updater's verify needs a real health state |
| `nextcloud.fixed-ips` | 172.20.0.2 db, .3 nextcloud, .4 redis on a fixed subnet | template rule `ipv4_address` |
| `nextcloud.secrets-as-files` | passwords as `*_FILE` from `/mnt/data/system/secrets/nextcloud` | env values show in `docker inspect` and through the Cup socket proxy |
| `nextcloud.secrets-persistent` | secret files on the pool (system subvolume: no snapshot, no backup copy), dir 700 root, `postgres_password` 400 uid 70, `admin_password` 400 root | Docker restarts the containers at boot before any `up.sh`: files in RAM were gone and nextcloud failed to start (2026-12-17) |
| `nextcloud.datadir-0770` | datadir is `data/` below the share, 0770 33:33 | Unraid resets share roots to 0777 at every array start |
| `nextcloud.direct-mounts` | `/mnt/data/...`, not `/mnt/user` | shfs cost ~40 ms per request |
| `nextcloud.status` | installed, not in maintenance, no DB upgrade pending | a one-way upgrade must never be half done |
| `nextcloud.sso-login` | `/login` → user_oidc | login only through the SSO |
| `nextcloud.token-auth-enforced` | `token_auth_enforced` on (`configure.sh`), local `admin` disabled | WebDAV/OCS take app passwords only: a login password (admin's above all) never authenticates there (D13) |
| `nextcloud.sso-host-pin` | `sso.holy-grail.ch` pinned to fastpi | LAN would resolve it through Cloudflare |
| `nextcloud.overwrite` | `overwriteprotocol` https, public CLI URL | links and redirects behind Traefik |
| `nextcloud.redis-cache` | Redis for locking and cache | file locking under concurrent access |
| `nextcloud.redis-hardening` | redis as 65180, read-only, cap_drop ALL, no-new-privileges, 256 MB | template container rules |
| `nextcloud.limits` | no-new-privileges, memory 3 GB / 1 GB | template container rules |

## cup-agent
| Id | Customization | Why |
|---|---|---|
| `cup-agent.running`, `cup-agent.health` | all three up, proxies healthy | fastpi's Cup shows tower's images |
| `cup-agent.fixed-ips` | 172.22.0.2 agent, 172.21.0.3 proxy, .2 bridge | template rule `ipv4_address` |
| `cup-agent.api` | `:8000/api/v3/json` lists images | what fastpi's Cup reads |
| `cup-agent.firewall` | DOCKER-USER drops :8000 from anyone but fastpi | Cup has no auth |
| `cup-agent.proxy-read-only` | `POST=0`, socket mounted `:ro` | no create/start/exec through the proxy |
| `cup-agent.internal-net` | `cup_socket` is internal | the proxy has no way out |
| `cup-agent.hardening` | agent and bridge read-only, cap_drop ALL, no-new-privileges | template container rules |

## clamav
| Id | Customization | Why |
|---|---|---|
| `clamav.health` | freshclam healthcheck | signatures stay current |
| `clamav.fixed-ip` | own network `clamav`, 172.25.0.2 | the default bridge takes no fixed IP |
| `clamav.scan-roots` | scans `/scan/nextcloud /scan/appdata`, host label tower | fastpi's scan.sh, tower's paths |
| `clamav.host-ro` | `/` as `/host:ro`, find mode (no `SCAN_BTRFS`) | find-new needs CAP_SYS_ADMIN |
| `clamav.signatures` | `daily` + `main` present | a scan without signatures finds nothing |
| `clamav.limits` | no-new-privileges, 3 GB | template container rules |
