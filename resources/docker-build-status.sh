#!/bin/bash
#
# Pass-through wrapper for docker, used by install.sh as MALCOLM_CONTAINER_RUNTIME.
# Malcolm's scripts/build.sh does not check the exit status of "docker compose
# build", so a failed build can still end with exit status 0. This wrapper
# records the exit status of every "docker compose ... build" call in the file
# named by MALIR_BUILD_STATUS_FILE so install.sh can detect the failure.

set -uo pipefail

docker "$@"
rc=$?

if [[ ${1:-} == "compose" && -n ${MALIR_BUILD_STATUS_FILE:-} ]]; then
    for arg in "$@"; do
        if [[ ${arg} == "build" ]]; then
            echo "${rc}" >>"${MALIR_BUILD_STATUS_FILE}"
            break
        fi
    done
fi

exit "${rc}"
