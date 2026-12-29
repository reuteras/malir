#!/bin/bash
#
# Upgrade an existing installation to the Malcolm version pinned in install.sh.
# Follows https://malcolm.fyi/docs/malcolm-upgrade.html#UpgradeGitEnv. Settings,
# passwords and data are kept. Run "git pull" in the malir directory first.
#
# Usage: ./upgrade.sh [-y|--yes]   (-y upgrades without asking)

set -Eeuo pipefail

# shellcheck source=install.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/install.sh"

BACKUP_DIR=""

function confirm() {
    local answer=""
    read -rp "$* [y/N] " answer || return 1
    [[ ${answer} =~ ^[Yy]([Ee][Ss])?$ ]]
}

function installed-version() {
    git -C "${MALCOLM_DIR}" describe --tags --exact-match HEAD 2>/dev/null
}

# Save everything that the upgrade changes, except Malcolm's data directories.
function backup-malcolm() {
    local -a paths=()
    local path

    cd "${MALCOLM_DIR}"
    BACKUP_DIR="${CONFIG_DIR}/upgrades/$(date +%Y%m%d-%H%M%S)-$1-to-${MALCOLM_VERSION}"
    info-message "Save the configuration in ${BACKUP_DIR}."
    # The files contain passwords and keys.
    mkdir -p "${CONFIG_DIR}/upgrades"
    mkdir -m 0700 "${BACKUP_DIR}"
    git diff --binary HEAD >"${BACKUP_DIR}/local-changes.patch"

    for path in config nginx/htpasswd nginx/certs nginx/ca-trust htadmin/metadata logstash/certs filebeat/certs \
        opensearch/opensearch.keystore .opensearch.primary.curlrc .opensearch.secondary.curlrc \
        docker-compose.yml docker-compose-dev.yml; do
        [[ ! -e ${path} ]] || paths+=("${path}")
    done
    # Containers can own some of the files.
    # shellcheck disable=SC2024
    sudo tar -czf - "${paths[@]}" >"${BACKUP_DIR}/config.tar.gz"

    # Versions before v26.12.1 have no --settings-scope.
    local -a scope=()
    ! grep -Fq -- '--settings-scope' scripts/installer/args/environment_args.py || scope=(--settings-scope config)
    ./scripts/configure --dry-run --non-interactive "${scope[@]}" \
        --export-malcolm-config-file "${BACKUP_DIR}/settings.json" >/dev/null
    [[ -s ${BACKUP_DIR}/settings.json ]] || error-exit-message "Could not export Malcolm's settings."
}

# Check out the new version. This removes all changes in tracked files, which
# are Malcolm's settings and malir's patches. Both are applied again.
function checkout-malcolm() {
    cd "${MALCOLM_DIR}"
    git reset --quiet --hard HEAD
    git -c advice.detachedHead=false checkout --quiet "refs/tags/${MALCOLM_VERSION}" ||
        error-exit-message "Could not check out ${MALCOLM_VERSION}. The configuration is saved in ${BACKUP_DIR}."
}

function restore-settings() {
    cd "${MALCOLM_DIR}"
    info-message "Apply the saved settings to ${MALCOLM_VERSION}."
    # Migrates the settings files and adds new settings with default values.
    ./scripts/status
    ./scripts/configure --non-interactive --settings-scope config \
        --import-malcolm-config-file "${BACKUP_DIR}/settings.json"
    malcolm-configure-settings
    cd "${MALCOLM_DIR}"
    malcolm-auth-keep
    configure-ready || error-exit-message "Malcolm configuration validation failed. The old configuration is in ${BACKUP_DIR}."
    touch "${CONFIG_DIR}/configure_done"
}

function upgrade-malcolm() {
    local old_version="$1"
    cd "${MALCOLM_DIR}"
    info-message "Stop Malcolm."
    ./scripts/stop
    backup-malcolm "${old_version}"
    checkout-malcolm
    # install.sh checks the other stages itself and repeats those that are needed.
    rm -f -- "${CONFIG_DIR}/build_done"
    restore-settings
}

function remove-old-images() {
    local old_version="$1"
    local -a images
    mapfile -t images < <(docker image ls --format '{{.Repository}}:{{.Tag}}' "ghcr.io/idaholab/malcolm/*:${old_version#v}")
    [[ ${#images[@]} -gt 0 ]] || return 0
    info-message "${#images[@]} images from ${old_version} are left. They are only needed to go back to that version."
    if [[ -t 0 ]] && confirm "Remove the ${old_version} images to free disk space?"; then
        docker image rm "${images[@]}" >/dev/null || error-message "Some images could not be removed."
    fi
}

function main() {
    local assume_yes=false
    local old_version
    case "${1:-}" in
    "") ;;
    -y | --yes) assume_yes=true ;;
    *)
        echo "Usage: $0 [-y|--yes]" >&2
        exit 2
        ;;
    esac

    [[ -d ${MALCOLM_DIR}/.git ]] || error-exit-message "No Malcolm checkout in ${MALCOLM_DIR}. Run install.sh instead."
    [[ -e ${CONFIG_DIR}/configure_done ]] || error-exit-message "The installation isn't finished. Run install.sh first."
    info-message "Fetch Malcolm ${MALCOLM_VERSION}."
    git -C "${MALCOLM_DIR}" fetch --quiet origin "refs/tags/${MALCOLM_VERSION}:refs/tags/${MALCOLM_VERSION}"
    old_version=$(installed-version) ||
        error-exit-message "${MALCOLM_DIR} is not at a release tag, so it can't be upgraded automatically."
    if [[ ${old_version} == "${MALCOLM_VERSION}" ]]; then
        info-message "Malcolm is already ${MALCOLM_VERSION}. Run install.sh to apply other changes in malir."
        return
    fi
    [[ $(printf '%s\n' "${old_version}" "${MALCOLM_VERSION}" | sort -V | tail -n 1) == "${MALCOLM_VERSION}" ]] ||
        error-exit-message "Malcolm ${old_version} is newer than ${MALCOLM_VERSION}. Downgrades are not supported."

    info-message "Upgrade Malcolm from ${old_version} to ${MALCOLM_VERSION}. All containers are rebuilt, which takes time and disk space."
    info-message "Read https://github.com/idaholab/Malcolm/releases and take a snapshot of the VM first."
    ${assume_yes} || confirm "Continue?" || return 0

    upgrade-malcolm "${old_version}"
    "${MALIR_DIR}/install.sh"
    remove-old-images "${old_version}"
    info-message "Upgrade done. Your own changes to Malcolm's files, if any, are in ${BACKUP_DIR}/local-changes.patch."
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
