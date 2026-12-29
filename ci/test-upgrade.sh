#!/bin/bash
#
# Test that upgrade.sh moves an installation of the previous Malcolm release to
# the pinned version and keeps its settings and password. Nothing is built.

set -Eeuo pipefail

MALIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR=$(mktemp -d)
export HOME="${WORK_DIR}"
trap 'rm -rf -- "${WORK_DIR}"' EXIT

# shellcheck source=upgrade.sh
source "${MALIR}/upgrade.sh"
mkdir -p "${CONFIG_DIR}"

# Passwords and certificates that must be the same after the upgrade.
function secrets-digest() {
    (cd "${MALCOLM_DIR}" && grep -hE '^(MALCOLM_PASSWORD|ARKIME_PASSWORD_SECRET|POSTGRES_PASSWORD|VALKEY_PASSWORD|SECRET_KEY)=.' \
        config/*.env | tr -d "'\"" | sort -u && sha256sum nginx/certs/key.pem)
}

OLD_VERSION=$(git ls-remote --tags --refs https://github.com/idaholab/Malcolm.git 'v[0-9]*' |
    sed 's|.*refs/tags/||' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V |
    grep -Fx -B 1 "${MALCOLM_VERSION}" | head -n 1)
[[ ${OLD_VERSION} != "${MALCOLM_VERSION}" ]] || error-exit-message "No release before ${MALCOLM_VERSION} found."

info-message "Prepare Malcolm ${OLD_VERSION}."
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "${OLD_VERSION}" \
    https://github.com/idaholab/Malcolm.git "${MALCOLM_DIR}"
cd "${MALCOLM_DIR}"
./scripts/configure --dry-run --non-interactive --export-malcolm-config-file "${WORK_DIR}/old.json" >/dev/null
# dashboardsDarkMode is set by malir. pcapNodeName stands for a user's own setting.
jq '.configuration.dashboardsDarkMode = true | .configuration.pcapNodeName = "malir-test"' \
    "${WORK_DIR}/old.json" >"${WORK_DIR}/new.json"
./scripts/configure --non-interactive --import-malcolm-config-file "${WORK_DIR}/new.json" >/dev/null
if grep -Fq -- '--settings-scope' scripts/installer/args/environment_args.py; then
    MALIR_ADMIN_PASSWORD='own-password' malcolm-auth-configure >/dev/null
else
    # As malir did before v26.12.1. Remove this when the previous release is v26.12.1.
    python3 scripts/auth_setup --auth --auth-noninteractive --auth-method basic \
        --auth-admin-username admin \
        --auth-admin-password-htpasswd "$(htpasswd -nbB admin 'own-password' | cut -d: -f2)" \
        --auth-admin-password-openssl "$(openssl passwd -1 'own-password')" \
        --auth-arkime-password ArkimePassword123 \
        --auth-generate-webcerts --auth-generate-fwcerts --auth-generate-netbox-passwords \
        --auth-generate-valkey-password --auth-generate-postgres-password \
        --auth-generate-opensearch-internal-creds >/dev/null
fi
admin-password-valid 'own-password' || error-exit-message "The test's password was not set."
SECRETS=$(secrets-digest)
nginx-configure
echo '# own change' >>docker-compose.yml
touch "${CONFIG_DIR}/configure_done" "${CONFIG_DIR}/build_done"

info-message "Upgrade to ${MALCOLM_VERSION}."
git fetch --quiet --depth 1 origin "refs/tags/${MALCOLM_VERSION}:refs/tags/${MALCOLM_VERSION}"
upgrade-malcolm "$(installed-version)"

[[ $(installed-version) == "${MALCOLM_VERSION}" ]] || error-exit-message "Wrong version after the upgrade."
configure-ready || error-exit-message "The configuration is not valid."
admin-password-valid 'own-password' || error-exit-message "The admin password was changed."
[[ -n ${SECRETS} && $(secrets-digest) == "${SECRETS}" ]] || error-exit-message "Passwords or certificates were changed."
grep -Fq '# own change' "${BACKUP_DIR}/local-changes.patch" || error-exit-message "Local changes were not saved."
tar -tzf "${BACKUP_DIR}/config.tar.gz" nginx/htpasswd >/dev/null
[[ ! -e ${CONFIG_DIR}/build_done ]] || error-exit-message "The containers would not be rebuilt."
! nginx-ready || error-exit-message "The old nginx patch is still there."
cd "${MALCOLM_DIR}"
./scripts/configure --dry-run --non-interactive --export-malcolm-config-file "${WORK_DIR}/after.json" >/dev/null
[[ $(jq -r .configuration.pcapNodeName "${WORK_DIR}/after.json") == "malir-test" ]] ||
    error-exit-message "The user's own setting was lost."

info-message "All tests passed."
