#!/usr/bin/env bash
set -uo pipefail

if (( EUID != 0 )); then
    printf '%s\n' 'Running without root. Restricted checks may be incomplete.' >&2
fi

section() {
    printf '\n[%s]\n' "$1"
}

section 'Host and OS'
date -u '+%Y-%m-%dT%H:%M:%SZ'
hostname -f
cat /etc/os-release
uname -rm
nproc
getenforce

section 'cPanel, Apache and proxy modules'
cat /usr/local/cpanel/version
httpd -v
httpd -t
httpd -M | awk '/ (proxy(_[^ ]+)?|headers|rewrite|ssl)_module /'
for domain in fourislands.net n8n.fourislands.net; do
    awk -F ': *' -v domain="$domain" '$1 == domain {print $1, $2}' /etc/userdomains
done
httpd -S 2>&1 | awk '/fourislands\.net|Syntax error/'

section 'Host addresses and public DNS'
ip -br addr show scope global
if command -v dig >/dev/null 2>&1; then
    for domain in fourislands.net n8n.fourislands.net; do
        printf '%s\n' "$domain"
        dig +short "$domain" A
        dig +short "$domain" AAAA
    done
fi

section 'Disk and memory'
df -hP / /home /var /var/lib
free -h

section 'Firewall services and installed components'
systemctl show -p Id -p LoadState -p ActiveState -p UnitFileState \
    firewalld.service csf.service lfd.service nftables.service docker.service podman.service
rpm -q firewalld nftables docker-ce docker-ce-cli docker-compose-plugin podman podman-docker containerd.io
if command -v csf >/dev/null 2>&1; then
    csf -v
    awk '/^(TCP_IN|TCP6_IN|UDP_IN|UDP6_IN|DOCKER|IPV6)[[:space:]]*=/' /etc/csf/csf.conf
fi
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --list-all-zones
fi
if command -v nft >/dev/null 2>&1; then
    if (( EUID == 0 )); then
        nft list ruleset
    else
        printf '%s\n' 'Root is required to read the live nftables policy.'
    fi
fi

section 'Container tooling'
if command -v docker >/dev/null 2>&1; then
    docker_version=$(docker --version 2>&1)
    printf '%s\n' "$docker_version"
    if [[ "$docker_version" == *'Docker version '* ]]; then
        docker compose version
        if systemctl is-active --quiet docker.service; then
            docker -H unix:///var/run/docker.sock version --format 'Server {{.Server.Version}}'
            docker -H unix:///var/run/docker.sock ps --format 'table {{.Names}}\t{{.Ports}}'
        fi
    fi
fi
if command -v podman >/dev/null 2>&1; then
    podman --version
fi

section 'TCP and UDP listeners'
ss -H -lntup
