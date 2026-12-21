# nextcloud customizations (checks/CUSTOMIZATIONS.md "nextcloud"). Runs on fastpi, reads tower over ssh tower-direct (never wakes it).
T() { ${TOWER_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct} "$@" < /dev/null 2>&1; }
if want nextcloud nextcloud-db nextcloud-redis; then
  check nextcloud.health '^healthy healthy healthy$' "$(T 'docker inspect -f "{{.State.Health.Status}}" nextcloud nextcloud-db nextcloud-redis | xargs')"
  check nextcloud.fixed-ips '^172\.20\.0\.3 172\.20\.0\.2 172\.20\.0\.4$' "$(T 'docker inspect -f "{{range .NetworkSettings.Networks}}{{.IPAMConfig.IPv4Address}}{{end}}" nextcloud nextcloud-db nextcloud-redis | xargs')"
  # passwords only as *_FILE: docker inspect and the Cup socket proxy never see a value
  check nextcloud.secrets-as-files '^files=3 plain=0$' "$(e=$(T 'docker inspect -f "{{range .Config.Env}}{{println .}}{{end}}" nextcloud nextcloud-db'); echo "files=$(grep -c '^[A-Z_]*PASSWORD_FILE=/run/secrets/' <<<"$e") plain=$(grep -c '^[A-Z_]*PASSWORD=' <<<"$e")")"
  # the secret files sit on the pool (Docker's autostart at boot needs them, RAM is empty then), one owner each, folder root-only
  check nextcloud.secrets-persistent '^700 0:0 400 0:0 400 70:70 src=/mnt/data/system/secrets/nextcloud$' "$(T 'stat -c "%a %u:%g" /mnt/data/system/secrets/nextcloud /mnt/data/system/secrets/nextcloud/admin_password /mnt/data/system/secrets/nextcloud/postgres_password' | xargs) src=$(T 'docker inspect -f "{{range .Mounts}}{{if eq .Destination \"/run/secrets/postgres_password\"}}{{.Source}}{{end}}{{end}}" nextcloud-db' | xargs dirname)"
  # the datadir is a subfolder kept at 0770 www-data: Unraid resets share roots to 0777 at every array start (up.sh)
  check nextcloud.datadir-0770 '^770 33:33$' "$(T 'stat -c "%a %u:%g" /mnt/data/nextcloud/data')"
  # pool paths, not /mnt/user (shfs cost ~40 ms per request)
  check nextcloud.direct-mounts '^/mnt/data/appdata/nextcloud /mnt/data/nextcloud/data$' "$(T 'docker inspect -f "{{range .Mounts}}{{if eq .Type \"bind\"}}{{.Source}} {{end}}{{end}}" nextcloud' | tr ' ' '\n' | grep -v '^/mnt/data/system/secrets/' | grep . | xargs)"
  check nextcloud.status '^"installed":true,"maintenance":false,"needsDbUpgrade":false$' "$(curl -s -m 10 http://192.168.1.101:8080/status.php | grep -o '"installed":[a-z]*,"maintenance":[a-z]*,"needsDbUpgrade":[a-z]*')"
  # login goes to the SSO (user_oidc), never a local password form
  check nextcloud.sso-login '^302 https://cloud\.holy-grail\.ch/apps/user_oidc/login/' "$(curl -s -m 10 -o /dev/null -w '%{http_code} %{redirect_url}' https://cloud.holy-grail.ch/login)"
  # WebDAV/OCS take app passwords only (Login Flow v2), never a login password; local admin stays disabled (D13)
  check nextcloud.token-auth-enforced '^true enabled: false$' "$(T 'docker exec -u www-data nextcloud php occ config:system:get token_auth_enforced; docker exec -u www-data nextcloud php occ user:info admin | grep -o "enabled: [a-z]*"' | xargs)"
  check nextcloud.sso-host-pin '^192\.168\.1\.2 sso\.holy-grail\.ch$' "$(T 'docker exec nextcloud grep -m1 sso.holy-grail.ch /etc/hosts' | xargs)"
  check nextcloud.overwrite '^https https://cloud\.holy-grail\.ch$' "$(T 'docker exec -u www-data nextcloud php occ config:system:get overwriteprotocol; docker exec -u www-data nextcloud php occ config:system:get overwrite.cli.url' | xargs)"
  check nextcloud.redis-cache '^\\OC\\Memcache\\Redis PONG$' "$(T 'docker exec -u www-data nextcloud php occ config:system:get memcache.locking; docker exec nextcloud-redis redis-cli ping' | paste -sd' ')"
  check nextcloud.redis-hardening '^65180:65180 ro=true caps=\[ALL\] nnp mem=268435456$' "$(T 'docker inspect -f "{{.Config.User}} ro={{.HostConfig.ReadonlyRootfs}} caps={{.HostConfig.CapDrop}} {{range .HostConfig.SecurityOpt}}{{if eq . \"no-new-privileges:true\"}}nnp{{end}}{{end}} mem={{.HostConfig.Memory}}" nextcloud-redis')"
  check nextcloud.limits '^nnp mem=3221225472 nnp mem=1073741824$' "$(T 'docker inspect -f "{{range .HostConfig.SecurityOpt}}{{if eq . \"no-new-privileges:true\"}}nnp{{end}}{{end}} mem={{.HostConfig.Memory}}" nextcloud nextcloud-db' | xargs)"
fi
