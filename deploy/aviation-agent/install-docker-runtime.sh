#!/usr/bin/env bash
set -euo pipefail
umask 077

project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ "$project_dir" != /opt/fourislands-aviation || $(uname -m) != x86_64 || $EUID != 0 ]]; then
    printf '%s\n' 'Run as root from the Fourislands deployment on the x86-64 VPS.' >&2
    exit 1
fi
if systemctl is-active --quiet fourislands-docker.service; then
    printf '%s\n' 'Stop the dedicated Docker service in a maintenance window before upgrading.' >&2
    exit 1
fi
command -v iptables >/dev/null

runtime="$project_dir/docker"
install -d -m 0700 "$runtime/bin" "$runtime/client/cli-plugins"
downloads=$(mktemp -d "$project_dir/runtime-download.XXXXXX")
trap 'rm -f -- "$downloads/docker-29.10.0.tgz" "$downloads/docker-compose-linux-x86_64"; rmdir -- "$downloads"' EXIT

cd -- "$downloads"
curl --fail --silent --show-error --location --retry 3 \
    --output docker-29.10.0.tgz \
    https://download.docker.com/linux/static/stable/x86_64/docker-29.10.0.tgz
curl --fail --silent --show-error --location --retry 3 \
    --output docker-compose-linux-x86_64 \
    https://github.com/docker/compose/releases/download/v5.6.0/docker-compose-linux-x86_64
sha256sum -c <<'SUMS'
7c1ebadc65c716cdc6d35fc78759ed0e4317debf43c21dd12f066f2006999def  docker-29.10.0.tgz
40343e21ca777173e69cff5dbafeb37c6f81f3b0d57d9e597f036e95eb63e76a  docker-compose-linux-x86_64
SUMS
tar --extract --gzip --file docker-29.10.0.tgz --strip-components=1 \
    --no-same-owner --directory "$runtime/bin"
install -m 0755 docker-compose-linux-x86_64 "$runtime/client/cli-plugins/docker-compose"
install -m 0600 "$project_dir/docker-daemon.json" "$runtime/daemon.json"
"$runtime/bin/dockerd" --validate --config-file "$runtime/daemon.json"
bash "$project_dir/docker-command.sh" compose version
