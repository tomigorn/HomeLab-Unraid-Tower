#!/usr/bin/env bash
#
# Stop and remove the Nextcloud stack's containers. Data (pool bind mounts), the network and the secrets file stay; up.sh brings everything back.
#
# Run ON THE SERVER:  bash /boot/config/scripts/stacks/nextcloud/down.sh

set -euo pipefail

for c in nextcloud nextcloud-redis nextcloud-db; do
  docker rm -f "$c" >/dev/null 2>&1 && echo ">>> removed $c" || true
done
