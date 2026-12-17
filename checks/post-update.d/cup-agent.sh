# cup-agent customizations (checks/CUSTOMIZATIONS.md "cup-agent"). Runs on fastpi, reads tower over ssh tower-direct (never wakes it).
T() { ${TOWER_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct} "$@" < /dev/null 2>&1; }
if want cup-agent cup-socket-proxy-ro cup-socket-proxy-unix; then
  check cup-agent.running '^running running running$' "$(T 'docker inspect -f "{{.State.Status}}" cup-agent cup-socket-proxy-ro cup-socket-proxy-unix | xargs')"
  check cup-agent.health '^healthy healthy$' "$(T 'docker inspect -f "{{.State.Health.Status}}" cup-socket-proxy-ro cup-socket-proxy-unix | xargs')"
  check cup-agent.fixed-ips '^172\.22\.0\.2 172\.21\.0\.3 172\.21\.0\.2$' "$(T 'docker inspect -f "{{range .NetworkSettings.Networks}}{{.IPAMConfig.IPv4Address}}{{end}}" cup-agent cup-socket-proxy-ro cup-socket-proxy-unix | xargs')"
  check cup-agent.api '"images":\[' "$(curl -s -m 15 http://192.168.1.101:8000/api/v3/json | head -c 40)"
  # Cup has no auth: only fastpi may reach port 8000 (firewall.sh)
  check cup-agent.firewall '^-A DOCKER-USER -s ! 192\.168\.1\.2/32 -i br0 -p tcp -m tcp --dport 8000 -j DROP$|^-A DOCKER-USER ! -s 192\.168\.1\.2/32 -i br0 -p tcp -m tcp --dport 8000 -j DROP$' "$(T 'iptables -S DOCKER-USER | grep -- "--dport 8000"')"
  # the socket proxy allows reads only
  check cup-agent.proxy-read-only '^POST=0 sock=ro$' "$(T 'docker inspect -f "{{range .Config.Env}}{{if eq . \"POST=0\"}}POST=0{{end}}{{end}} sock={{range .Mounts}}{{if eq .Destination \"/var/run/docker.sock\"}}{{if .RW}}rw{{else}}ro{{end}}{{end}}{{end}}" cup-socket-proxy-ro')"
  check cup-agent.internal-net '^true$' "$(T 'docker network inspect -f "{{.Internal}}" cup_socket')"
  check cup-agent.hardening '^ro=true caps=\[ALL\] nnp ro=true caps=\[ALL\] nnp$' "$(T 'docker inspect -f "ro={{.HostConfig.ReadonlyRootfs}} {{if .HostConfig.CapDrop}}caps={{.HostConfig.CapDrop}} {{end}}{{range .HostConfig.SecurityOpt}}{{if eq . \"no-new-privileges:true\"}}nnp{{end}}{{end}}" cup-agent cup-socket-proxy-unix' | xargs)"
fi
