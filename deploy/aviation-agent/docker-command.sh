#!/usr/bin/env bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ -x "$project_dir/docker/bin/docker" ]]; then
    export DOCKER_CONFIG="$project_dir/docker/client"
    unset DOCKER_CONTEXT
    exec "$project_dir/docker/bin/docker" \
        --host unix:///run/fourislands-docker/docker.sock "$@"
fi
exec docker "$@"
