# clamav customizations (checks/CUSTOMIZATIONS.md "clamav"). Runs on fastpi, reads tower over ssh tower-direct (never wakes it).
T() { ${TOWER_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct} "$@" < /dev/null 2>&1; }
if want clamav; then
  check clamav.health '^healthy$' "$(T 'docker inspect -f "{{.State.Health.Status}}" clamav')"
  check clamav.fixed-ip '^172\.25\.0\.2$' "$(T 'docker inspect -f "{{range .NetworkSettings.Networks}}{{.IPAMConfig.IPv4Address}}{{end}}" clamav')"
  check clamav.scan-roots '^SCAN_ROOTS=/scan/nextcloud /scan/appdata HOST=tower$' "$(T 'docker inspect -f "{{range .Config.Env}}{{println .}}{{end}}" clamav' | grep -E '^(SCAN_ROOTS|HOST)=' | sort -r | xargs)"
  # the host is mounted read-only for scan.sh's checks; scans run in find mode, never SCAN_BTRFS (needs CAP_SYS_ADMIN)
  check clamav.host-ro '^/host ro nobtrfs$' "$(T 'docker inspect -f "{{range .Mounts}}{{if eq .Destination \"/host\"}}/host {{if .RW}}rw{{else}}ro{{end}}{{end}}{{end}} {{range .Config.Env}}{{if eq . \"SCAN_BTRFS=1\"}}btrfs{{end}}{{end}}" clamav' | sed 's/ $/ nobtrfs/')"
  check clamav.signatures '^daily main$' "$(T 'docker exec clamav sh -c "ls /var/lib/clamav"' | grep -oE '^(daily|main)\.c[lv]d' | sed 's/\..*//' | sort -u | xargs)"
  check clamav.limits '^nnp mem=3221225472$' "$(T 'docker inspect -f "{{range .HostConfig.SecurityOpt}}{{if eq . \"no-new-privileges:true\"}}nnp{{end}}{{end}} mem={{.HostConfig.Memory}}" clamav')"
fi
