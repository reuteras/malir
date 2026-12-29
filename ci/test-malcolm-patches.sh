#!/bin/bash
#
# Test that install.sh's changes still apply to the pinned Malcolm version, and
# that the pinned NFA commit builds and starts. Uses install.sh's own functions
# in a temporary home directory. Malcolm's own images are not built.

set -Eeuo pipefail

MALIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR=$(mktemp -d)
export HOME="${WORK_DIR}"

function cleanup() {
    if [[ -f ${WORK_DIR}/Malcolm/nfa/config.ini ]]; then
        (cd "${WORK_DIR}/Malcolm" && docker compose -f docker-compose-dev.yml down >/dev/null 2>&1) || true
    fi
    rm -rf -- "${WORK_DIR}"
}
trap cleanup EXIT

# shellcheck source=install.sh
source "${MALIR}/install.sh"

mkdir -p "${CONFIG_DIR}"
info-message "Clone Malcolm ${MALCOLM_VERSION}."
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "${MALCOLM_VERSION}" \
    https://github.com/idaholab/Malcolm.git "${MALCOLM_DIR}"

info-message "Configure Malcolm."
malcolm-configure-settings
cd "${MALCOLM_DIR}"

function arkime-secret() {
    sed -n 's/^ARKIME_PASSWORD_SECRET=//p' config/arkime-secret.env | tr -d "'\""
}

info-message "Check the generated passwords."
unset MALIR_ADMIN_PASSWORD MALIR_ARKIME_PASSWORD_SECRET
malcolm-auth-configure
generated=$(cat "${ADMIN_PASSWORD_FILE}")
secret=$(arkime-secret)
[[ ${#generated} -eq 20 && $(stat -c %a "${ADMIN_PASSWORD_FILE}") == 600 ]] ||
    error-exit-message "The generated password was not saved correctly."
admin-password-valid "${generated}" || error-exit-message "The generated password doesn't work."
[[ ${#secret} -eq 40 ]] || error-exit-message "No Arkime secret was generated."

# Contains characters that are special to sed, awk, ConfigParser and the shell.
# shellcheck disable=SC2016
export MALIR_ADMIN_PASSWORD='p%a&|\"x y%%$1'
malcolm-auth-configure
[[ ! -e ${ADMIN_PASSWORD_FILE} ]] || error-exit-message "The replaced password is still saved."
[[ $(arkime-secret) == "${secret}" ]] || error-exit-message "The Arkime secret was changed."
configure-ready || error-exit-message "Malcolm configuration validation failed."

# Each function validates its own result and exits on failure. Run everything
# twice, since install.sh can be rerun after a partial installation.
printf '%s\n' 123456 test-key | malcolm-maxmind
for run in 1 2; do
    info-message "Apply changes, run ${run}."
    malcolm-zeek-intel
    malcolm-configure-arkime
    nginx-configure
    add-nfa
    zeek-packages-patch
    cd "${MALCOLM_DIR}"
    malcolm-build-patch
done

# The same checks as install.sh uses to decide if a stage can be skipped.
for stage in configure maxmind zeek-intel arkime nginx nfa zeek-packages; do
    "${stage}-ready" || error-exit-message "Stage ${stage} is not ready after the changes."
done

info-message "Check the fields that api-query.sh uses."
mapfile -t fields < <(sed -n 's/^ *[a-z0-9]*) echo "\([a-z0-9_.]*\)" ;;$/\1/p' "${MALIR}/api-query.sh")
[[ ${#fields[@]} -gt 0 ]] || error-exit-message "No fields found in api-query.sh."
for field in "${fields[@]}"; do
    # Logstash writes a.b as [a][b].
    grep -rFq "[${field//./][}]" logstash/pipelines ||
        error-exit-message "Malcolm ${MALCOLM_VERSION} does not set the field ${field}."
done

info-message "Update the Zeek feeds."
"${MALIR}/update.sh"
zeek-intel-ready || error-exit-message "update.sh broke the Zeek feeds."

info-message "Build and start NFA."
docker compose -f docker-compose-dev.yml build nfa
if ! docker compose -f docker-compose-dev.yml up --detach --no-build --no-deps --wait --wait-timeout 120 nfa; then
    docker compose -f docker-compose-dev.yml logs nfa
    error-exit-message "NFA did not become healthy."
fi

info-message "All tests passed."
