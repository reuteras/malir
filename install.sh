#!/bin/bash

set -Eeuo pipefail

CONFIG_DIR="${HOME}/.config/malir"
PATH="${PATH}:/usr/libexec/docker/cli-plugins"
MALCOLM_VERSION="v26.12.1"
ALKEME_VERSION="v0.5.0"
ALKEME_SHA256="24fa01a8a2628a9a2ca52ac6bf354add65ed890c40d0c0e9f3581ffbea7dc7e6"
MALCOLM_DIR="${HOME}/Malcolm"
ADMIN_PASSWORD_FILE="${CONFIG_DIR}/admin-password"
MALIR_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
export PATH
export DEBIAN_FRONTEND=noninteractive

#
# Functions
#

# Functions to print messages
function info-message() {
    echo "**** INFO: $*"
}

function error-message() {
    (>&2 echo "**** ERROR: $*")
}

function error-exit-message() {
    (>&2 echo "**** ERROR: $*")
    exit 1
}

function require-supported-platform() {
    # shellcheck disable=SC1091
    source /etc/os-release
    [[ ${ID:-} == "debian" && ${VERSION_ID:-} == "13" ]] ||
        error-exit-message "This installer supports Debian 13 only."
    [[ $(dpkg --print-architecture) == "arm64" ]] ||
        error-exit-message "This installer supports arm64 only."
}

function require-single-match() {
    local pattern="$1"
    local file="$2"
    local count
    count=$(grep -Ec -- "${pattern}" "${file}" || true)
    [[ ${count} -eq 1 ]] ||
        error-exit-message "Expected one match for '${pattern}' in ${file}, found ${count}."
}

function replace-once() {
    local pattern="$1"
    local replacement="$2"
    local expected="$3"
    local file="$4"

    if grep -Eq -- "${expected}" "${file}"; then
        return
    fi
    require-single-match "${pattern}" "${file}"
    sed -i -e "s|${pattern}|${replacement}|" "${file}"
    grep -Eq -- "${expected}" "${file}" ||
        error-exit-message "Failed to update ${file}."
}

function replace-all() {
    local pattern="$1"
    local replacement="$2"
    local expected="$3"
    local file="$4"

    if ! grep -Eq -- "${pattern}" "${file}"; then
        grep -Eq -- "${expected}" "${file}" ||
            error-exit-message "Neither the original nor expected value was found in ${file}."
        return
    fi
    sed -i -e "s|${pattern}|${replacement}|g" "${file}"
    ! grep -Eq -- "${pattern}" "${file}" ||
        error-exit-message "Failed to replace every match in ${file}."
    grep -Eq -- "${expected}" "${file}" ||
        error-exit-message "Expected value was not found after updating ${file}."
}

function docker-ready() {
    docker --version >/dev/null 2>&1 && docker compose version >/dev/null 2>&1
}

function alkeme-ready() {
    [[ -x /usr/local/bin/alkeme ]] &&
        [[ $(/usr/local/bin/alkeme --version 2>/dev/null) == "alkeme ${ALKEME_VERSION#v}" ]]
}

function os-ready() {
    local package
    for package in apache2-utils ca-certificates curl jq moreutils openssl python3-ruamel.yaml python3-dotenv python3-dialog dialog; do
        grep -Fqx "installed" < <(dpkg-query -W -f='${db:Status-Status}\n' "${package}" 2>/dev/null) || return 1
    done
}

function maxmind-ready() {
    local file="${MALCOLM_DIR}/config/arkime-secret.env"
    [[ -f ${file} ]] &&
        grep -Eq '^MAXMIND_GEOIP_DB_ACCOUNT_ID=.+$' "${file}" &&
        ! grep -Eq '^MAXMIND_GEOIP_DB_ACCOUNT_ID=0$' "${file}" &&
        grep -Eq '^MAXMIND_GEOIP_DB_LICENSE_KEY=.+$' "${file}" &&
        ! grep -Eq '^MAXMIND_GEOIP_DB_LICENSE_KEY=0$' "${file}"
}

function admin-account-exists() {
    grep -Eqs '^admin:.+' "${MALCOLM_DIR}/nginx/htpasswd"
}

function configure-ready() {
    local settings_file
    admin-account-exists || return 1
    settings_file=$(mktemp --suffix=.json)
    if ! (cd "${MALCOLM_DIR}" && ./scripts/configure --dry-run --non-interactive --settings-scope config --export-malcolm-config-file "${settings_file}" >/dev/null); then
        rm -f "${settings_file}"
        return 1
    fi
    if jq -e '
        .configuration.dashboardsDarkMode == true and
        .configuration.reverseDns == true and
        .configuration.fileCarveHttpServer == true and
        .configuration.fileCarveMode == "all" and
        .configuration.filePreserveMode == "all" and
        .configuration.malcolmIcs == false and
        .configuration.zeekICSBestGuess == false
    ' "${settings_file}" >/dev/null; then
        rm -f "${settings_file}"
        return 0
    fi
    rm -f "${settings_file}"
    return 1
}

function zeek-intel-ready() {
    local file="${MALCOLM_DIR}/zeek/intel/Zeek-Intelligence-Feeds/main.zeek"
    [[ -f ${file} ]] &&
        ! grep -Fq '/usr/local/zeek/share/zeek/site/Zeek-Intelligence-Feeds' "${file}" &&
        grep -Fq '/opt/zeek/share/zeek/site/intel/Zeek-Intelligence-Feeds' "${file}"
}

function arkime-ready() {
    [[ -f ${MALCOLM_DIR}/arkime/etc/config-local.ini ]] &&
        cmp -s "${MALIR_DIR}/resources/config-local.ini" "${MALCOLM_DIR}/arkime/etc/config-local.ini" &&
        grep -Fqx 'includes=/opt/arkime/etc/config-local.ini' "${MALCOLM_DIR}/arkime/etc/config.ini"
}

function nginx-ready() {
    # shellcheck disable=SC2016
    grep -Fq 'upstream nfa {' "${MALCOLM_DIR}/nginx/nginx.conf" &&
        grep -Fq 'proxy_pass http://nfa/$1;' "${MALCOLM_DIR}/nginx/nginx.conf"
}

# The NFA commit to use is pinned by the resources/nfa submodule, which Dependabot
# updates. Only the recorded commit is read, the submodule is never checked out.
function nfa-pinned-commit() {
    git -C "${MALIR_DIR}" rev-parse --verify --quiet HEAD:resources/nfa
}

# Check a password against Malcolm's admin account. Passed on stdin so it does
# not appear in the process list.
function admin-password-valid() {
    printf '%s\n' "$1" | htpasswd -vi "${MALCOLM_DIR}/nginx/htpasswd" admin >/dev/null 2>&1
}

# NFA logs in to Arkime as admin, so its password must match Malcolm's. All other
# settings must match the template. Python's ConfigParser reads %% as %.
function nfa-config-ready() {
    local file="${MALCOLM_DIR}/nfa/config.ini"
    local password
    [[ -f ${file} ]] || return 1
    cmp -s <(grep -v '^password = ' "${MALIR_DIR}/resources/nfa-config.ini") \
        <(grep -v '^password = ' "${file}") || return 1
    password=$(sed -n 's/^password = //p' "${file}")
    admin-password-valid "${password//%%/%}"
}

function nfa-ready() {
    local commit
    commit=$(nfa-pinned-commit) || return 1
    [[ $(git -C "${MALCOLM_DIR}/nfa" rev-parse HEAD 2>/dev/null) == "${commit}" ]] &&
        [[ $(cat "${CONFIG_DIR}/nfa_done" 2>/dev/null) == "${commit}" ]] &&
        nfa-config-ready &&
        (cd "${MALCOLM_DIR}" && docker compose -f docker-compose.yml config --quiet &&
            grep -Fqx nfa < <(docker compose -f docker-compose.yml config --services)) &&
        (cd "${MALCOLM_DIR}" && docker compose -f docker-compose-dev.yml config --quiet &&
            grep -Fqx nfa < <(docker compose -f docker-compose-dev.yml config --services))
}

function add-nfa-compose-service() {
    local compose_file="$1"
    local service_file="$2"
    local healthcheck
    if grep -Fqx nfa < <(docker compose -f "${compose_file}" config --services 2>/dev/null); then
        # Older malir versions used curl, which the NFA image no longer contains.
        healthcheck=$(grep -F 'test: ' "${service_file}")
        sed -i "s|^ *test: \[\"CMD\", \"curl\", .*\"http://localhost:5001\"\]\$|${healthcheck}|" "${compose_file}"
        return
    fi
    require-single-match '^services:$' "${compose_file}"
    sed -i "/services:/r ${service_file}" "${compose_file}"
}

# shellcheck disable=SC2016
ZKG_INSTALL_LINE='  env "${ENVS[@]}" zkg install --nodeps --force --skiptests "${EXTRA_ZKG_PARAMS[@]}" --version "$COMMIT" "$REPO_URL"'
ZKG_FALLBACK_MARKER='# malir: zkg pinned-commit fallback'

function zeek-packages-ready() {
    grep -Fq "${ZKG_FALLBACK_MARKER}" "${MALCOLM_DIR}/zeek/scripts/zeek_install_plugins.sh"
}

function build-ready() {
    local image
    local found=false
    while IFS= read -r image; do
        [[ -n ${image} ]] || continue
        found=true
        docker image inspect "${image}" >/dev/null 2>&1 || return 1
    done < <(cd "${MALCOLM_DIR}" && docker compose -f docker-compose-dev.yml config --images)
    [[ ${found} == true ]]
}

function stage-complete() {
    local marker="$1"
    local validator="$2"
    [[ -e ${CONFIG_DIR}/${marker} ]] && "${validator}"
}

# Function to update Ubuntu
function update-os() {
    info-message "Running apt update."
    # shellcheck disable=SC2024
    sudo apt-get update
    info-message "Running apt dist-upgrade."
    local attempt
    for attempt in {1..6}; do
        if sudo DEBIAN_FRONTEND=noninteractive apt-get -y dist-upgrade; then
            break
        fi
        [[ ${attempt} -lt 6 ]] || error-exit-message "APT dist-upgrade failed after 6 attempts."
        info-message "APT failed or is busy. Retrying in 10 seconds (${attempt}/6)."
        sleep 10
    done
    info-message "Running apt install to install needed packages."
    sudo DEBIAN_FRONTEND=noninteractive apt-get -y install apache2-utils ca-certificates curl jq moreutils openssl python3-ruamel.yaml python3-dotenv python3-dialog dialog
    if command -v snap >/dev/null; then
        info-message "Update snap."
        sudo snap refresh
    fi
    os-ready || error-exit-message "Required operating-system packages are missing after installation."
    touch "${CONFIG_DIR}/os_done"
}

# Install Docker
function install-docker() {
    if docker-ready; then
        touch "${CONFIG_DIR}/docker_done"
        return
    fi
    sudo install -m 0755 -d /etc/apt/keyrings >/dev/null 2>&1
    sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc >/dev/null 2>&1
    sudo chmod a+r /etc/apt/keyrings/docker.asc
    # shellcheck disable=SC1091
    echo \
        "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian \
            $(. /etc/os-release && echo "$VERSION_CODENAME") stable" |
        sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
    sudo apt-get update
    info-message "Install Docker."
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    docker-ready || error-exit-message "Docker or the Docker Compose plugin is not available after installation."
    touch "${CONFIG_DIR}/docker_done"
}

# Install Alkeme, the Arkime terminal user interface
function install-alkeme() {
    local asset="alkeme-linux-arm64"
    local download_url="https://github.com/arkime/alkeme/releases/download/${ALKEME_VERSION}/${asset}"
    local temp_dir
    local temp_file

    if alkeme-ready; then
        touch "${CONFIG_DIR}/alkeme_done"
        return
    fi

    info-message "Install Alkeme ${ALKEME_VERSION}."
    temp_dir=$(mktemp -d)
    temp_file="${temp_dir}/${asset}"
    if ! curl --fail --location --silent --show-error "${download_url}" --output "${temp_file}"; then
        rm -rf -- "${temp_dir}"
        error-exit-message "Failed to download Alkeme ${ALKEME_VERSION}."
    fi
    if ! echo "${ALKEME_SHA256}  ${temp_file}" | sha256sum --check --status; then
        rm -rf -- "${temp_dir}"
        error-exit-message "Alkeme ${ALKEME_VERSION} checksum verification failed."
    fi
    sudo install -m 0755 "${temp_file}" /usr/local/bin/alkeme
    rm -rf -- "${temp_dir}"
    alkeme-ready || error-exit-message "Alkeme installation validation failed."
    touch "${CONFIG_DIR}/alkeme_done"
}

# Print a random string of letters and digits, without those that look alike.
function random-string() {
    local length="$1"
    local value=""
    while [[ ${#value} -lt ${length} ]]; do
        value+=$(openssl rand -base64 48 | tr -dc 'a-km-zA-HJ-NP-Z2-9')
    done
    printf '%s' "${value:0:length}"
}

# Save a random admin password. It is needed again after the reboot. An existing
# file is from an installation that was interrupted.
function generate-admin-password() {
    [[ ! -s ${ADMIN_PASSWORD_FILE} ]] || return 0
    (umask 077 && random-string 20 >"${ADMIN_PASSWORD_FILE}")
}

# The admin password that malir knows about. "password" was the default before
# random passwords.
function known-admin-password() {
    if [[ -n ${MALIR_ADMIN_PASSWORD:-} ]]; then
        printf '%s' "${MALIR_ADMIN_PASSWORD}"
    elif [[ -s ${ADMIN_PASSWORD_FILE} ]]; then
        cat "${ADMIN_PASSWORD_FILE}"
    else
        printf 'password'
    fi
}

function malcolm-auth-configure() (
    local admin_password arkime_secret auth_file

    if [[ -n ${MALIR_ADMIN_PASSWORD:-} ]]; then
        # A generated password from an earlier attempt is no longer valid.
        rm -f -- "${ADMIN_PASSWORD_FILE}"
    else
        generate-admin-password
    fi
    admin_password=$(known-admin-password)

    # Arkime's stored users depend on the secret, so an existing one is kept.
    arkime_secret="${MALIR_ARKIME_PASSWORD_SECRET:-}"
    if [[ -z ${arkime_secret} ]] && ! grep -Eqs '^ARKIME_PASSWORD_SECRET=.*[^"'"'"'[:space:]]' config/arkime-secret.env; then
        arkime_secret=$(random-string 40)
    fi

    auth_file=$(mktemp --suffix=.json)
    trap 'rm -f -- "${auth_file}"' EXIT
    # Pass credentials via jq's environment so they are absent from its arguments.
    MALIR_ADMIN_PASSWORD="${admin_password}" MALIR_ARKIME_PASSWORD_SECRET="${arkime_secret}" \
        jq -n '{
            configuration: {
                authMode: "basic",
                authAdminUsername: "admin",
                authAdminPassword: $ENV.MALIR_ADMIN_PASSWORD
            }
        }
        | if $ENV.MALIR_ARKIME_PASSWORD_SECRET != "" then
            .configuration.authArkimePasswordSecret = $ENV.MALIR_ARKIME_PASSWORD_SECRET
        else . end' >"${auth_file}"
    ./scripts/configure --auth --non-interactive --import-malcolm-config-file "${auth_file}"
)

function show-admin-password() {
    if [[ -s ${ADMIN_PASSWORD_FILE} ]] && admin-password-valid "$(cat "${ADMIN_PASSWORD_FILE}")"; then
        info-message "Log in to Malcolm as admin with the password $(cat "${ADMIN_PASSWORD_FILE}")"
        info-message "It is saved in ${ADMIN_PASSWORD_FILE}."
    elif admin-password-valid password; then
        error-message "The admin password is 'password'. Change it if others can reach this computer, see README.md."
    fi
}

# Keep the existing accounts and passwords, but create any that are missing.
function malcolm-auth-keep() {
    ./scripts/configure --auth --non-interactive
}

# Change Malcolm's settings with its scripted configuration
function malcolm-configure-settings() {
    cd "${MALCOLM_DIR}" || exit

    # From https://malcolm.fyi/docs/malcolm-config.html#CommandLineConfig
    # export the current configuration to a JSON file without modifying anything in ./config/
    SETTINGS_FILE="$(mktemp --suffix=.json)"
    ./scripts/configure --dry-run --non-interactive --settings-scope config --export-malcolm-config-file "${SETTINGS_FILE}"

    # use JQ To set whatever options in the exported JSON configuration file you wish to change
    JQ_FILE="$(mktemp --suffix=.jq)"
    tee "${JQ_FILE}" >/dev/null <<EOF
        .configuration.dashboardsDarkMode = true
        | .configuration.reverseDns = true
        | .configuration.fileCarveHttpServer = true
        | .configuration.fileCarveMode = "all"
        | .configuration.filePreserveMode = "all"
        | .configuration.malcolmIcs = false
        | .configuration.zeekICSBestGuess = false
EOF
    jq -f "${JQ_FILE}" "${SETTINGS_FILE}" | sponge "${SETTINGS_FILE}"

    # import the modified configuration
    ./scripts/configure --non-interactive --settings-scope config --import-malcolm-config-file "${SETTINGS_FILE}"

    # clean up
    rm -f "${SETTINGS_FILE}" "${JQ_FILE}"
    # End from https://malcolm.fyi/docs/malcolm-config.html#CommandLineConfig
}

# Function to configure Malcolm
function malcolm-configure() {
    info-message "Starting automatic configuration of Malcolm"
    malcolm-configure-settings
    sudo python3 scripts/install.py --non-interactive
    # Don't reset the password of an existing installation to the default.
    if [[ -z ${MALIR_ADMIN_PASSWORD:-} ]] && admin-account-exists; then
        malcolm-auth-keep
    else
        malcolm-auth-configure
    fi
    configure-ready || error-exit-message "Malcolm configuration validation failed."
    info-message "Configuration of Malcolm done."
    touch "${CONFIG_DIR}/configure_done"
    show-admin-password
    info-message "Reboot to update settings. Then run the script install.sh again."
    exit
}

# Use the DNS server in MALIR_BUILD_DNS during the build. The system's own DNS
# settings are used if it isn't set.
function build-dns-set() {
    local backup="${CONFIG_DIR}/resolv.conf.backup"
    build-dns-restore # after an interrupted build
    [[ -n ${MALIR_BUILD_DNS:-} ]] || return 0
    [[ ${MALIR_BUILD_DNS} =~ ^[0-9A-Fa-f.:]+$ ]] ||
        error-exit-message "MALIR_BUILD_DNS must be an IP address, got '${MALIR_BUILD_DNS}'."
    info-message "Use DNS server ${MALIR_BUILD_DNS} during the build."
    cat /etc/resolv.conf >"${backup}"
    trap build-dns-restore EXIT
    { echo "nameserver ${MALIR_BUILD_DNS}"; grep -v '^nameserver' "${backup}" || true; } |
        sudo tee /etc/resolv.conf >/dev/null
}

function build-dns-restore() {
    local backup="${CONFIG_DIR}/resolv.conf.backup"
    [[ -f ${backup} ]] || return 0
    # shellcheck disable=SC2024
    if sudo tee /etc/resolv.conf <"${backup}" >/dev/null; then
        rm -f -- "${backup}"
        info-message "Restored /etc/resolv.conf."
    else
        error-message "Could not restore /etc/resolv.conf. The original is in ${backup}."
    fi
}

# Change Malcolm's build script. Run from the Malcolm directory.
function malcolm-build-patch() {
    replace-once '200000000' '100000000' '100000000' scripts/build.sh
}

# Function to build Malcolm containers
function malcolm-build() {
    info-message "Starting build process for docker containers."
    info-message "This will take some time..."
    build-dns-set
    cd "${MALCOLM_DIR}" || exit
    MAXMIND_ID="${MAXMIND_ID:-${MAXMIND_GEOIP_DB_ACCOUNT_ID:-}}"
    MAXMIND_KEY="${MAXMIND_KEY:-${MAXMIND_GEOIP_DB_LICENSE_KEY:-}}"
    if [[ -z ${MAXMIND_ID} || -z ${MAXMIND_KEY} ]]; then
        # shellcheck disable=SC1091
        source "${HOME}/Malcolm/config/arkime-secret.env"
        MAXMIND_ID="${MAXMIND_GEOIP_DB_ACCOUNT_ID}"
        MAXMIND_KEY="${MAXMIND_GEOIP_DB_LICENSE_KEY}"
        if [[ -z ${MAXMIND_ID} || -z ${MAXMIND_KEY} ]]; then
            malcolm-maxmind
            MAXMIND_ID="${MAXMIND_ACCOUNT}"
        fi
    fi
    malcolm-github-token
    malcolm-build-patch

    local attempts="${MALIR_BUILD_ATTEMPTS:-3}"
    local log_dir="${CONFIG_DIR}/build-logs"
    local attempt log_file
    [[ ${attempts} =~ ^[1-9][0-9]*$ ]] ||
        error-exit-message "MALIR_BUILD_ATTEMPTS must be a positive integer, got '${attempts}'."
    mkdir -p "${log_dir}"
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        log_file="${log_dir}/build-$(date +%Y%m%d-%H%M%S)-attempt-${attempt}.log"
        info-message "Build attempt ${attempt}/${attempts}, logging to ${log_file}."
        if malcolm-build-attempt "${log_file}"; then
            build-dns-restore
            info-message "Build done."
            touch "${CONFIG_DIR}/build_done"
            return
        fi
        error-message "Build attempt ${attempt}/${attempts} failed. Last error lines from ${log_file}:"
        grep -Ei 'error|failed' "${log_file}" | tail -n 15 >&2 || true
        [[ ${attempt} -lt ${attempts} ]] || break
        malcolm-build-clean "${attempt}"
    done
    error-exit-message "Build failed after ${attempts} attempts. Logs are in ${log_dir}. Rerun install.sh to try again."
}

# Run Malcolm's build script once. Succeeds only if every "docker compose build"
# call succeeded, build.sh's own image checks passed and every image exists.
function malcolm-build-attempt() {
    local log_file="$1"
    local status_file rc=0
    status_file=$(mktemp)
    echo "N" | GITHUB_TOKEN="${GITHUB_TOKEN:-}" MAXMIND_GEOIP_DB_ACCOUNT_ID="${MAXMIND_ID}" MAXMIND_GEOIP_DB_LICENSE_KEY="${MAXMIND_KEY}" \
        ZEEK_DEB_ALTERNATE_DOWNLOAD_URL=https://malcolm.fyi/zeek \
        MALCOLM_CONTAINER_RUNTIME="${MALIR_DIR}/resources/docker-build-status.sh" MALIR_BUILD_STATUS_FILE="${status_file}" \
        ./scripts/build.sh ./docker-compose-dev.yml 2>&1 | tee "${log_file}" || rc=$?
    if [[ ${rc} -ne 0 ]]; then
        error-message "Malcolm build script exited with status ${rc}."
    elif [[ ! -s ${status_file} ]]; then
        error-message "No docker compose build status was recorded."
        rc=1
    elif grep -Fvxq 0 "${status_file}"; then
        error-message "docker compose build failed."
        rc=1
    elif ! build-ready; then
        error-message "One or more configured container images are missing after the build."
        rc=1
    fi
    rm -f -- "${status_file}"
    return "${rc}"
}

# Clean Docker caches before a retry, more aggressively on each later attempt.
# Built images are kept, so a full rebuild is never forced on its own.
function malcolm-build-clean() {
    local attempt="$1"
    if [[ ${attempt} -eq 1 ]]; then
        info-message "Removing dangling build cache and images before retrying."
        docker builder prune --force
    else
        info-message "Removing all build cache and dangling images before retrying."
        docker builder prune --all --force
    fi
    docker image prune --force
}

# Function to get a GitHub token for the build. Malcolm passes it as a BuildKit
# secret to Jekyll (nginx docs build) to avoid GitHub API rate limits. Never stored on disk.
function malcolm-github-token() {
    local source=""
    if [[ -n ${GITHUB_TOKEN:-} ]]; then
        source="environment"
    elif command -v gh >/dev/null 2>&1 && GITHUB_TOKEN="$(gh auth token 2>/dev/null)" && [[ -n ${GITHUB_TOKEN} ]]; then
        source="gh CLI"
    fi
    if [[ -n ${source} ]]; then
        GITHUB_TOKEN="$(strip-whitespace "${GITHUB_TOKEN}")"
        info-message "Found GitHub token from ${source}: $(mask-token "${GITHUB_TOKEN}")"
        if github-token-valid "${GITHUB_TOKEN}"; then
            info-message "GitHub token accepted by the GitHub API."
            export GITHUB_TOKEN
            return
        fi
        error-message "GitHub token from ${source} was rejected by the GitHub API."
    fi

    GITHUB_TOKEN=""
    info-message "The nginx documentation build needs a valid GitHub token."
    info-message "Create a fine-grained token with no extra permissions at https://github.com/settings/tokens"
    while true; do
        read-masked "GitHub token (shown as *, press enter to skip): " GITHUB_TOKEN
        GITHUB_TOKEN="$(strip-whitespace "${GITHUB_TOKEN}")"
        if [[ -z ${GITHUB_TOKEN} ]]; then
            error-message "No GitHub token supplied, the nginx documentation build will likely fail."
            break
        fi
        info-message "Received token: $(mask-token "${GITHUB_TOKEN}")"
        if github-token-valid "${GITHUB_TOKEN}"; then
            info-message "GitHub token accepted by the GitHub API."
            break
        fi
        error-message "GitHub API rejected the token (check for a truncated or garbled paste). Try again."
    done
    export GITHUB_TOKEN
}

# Read a secret from the terminal, echoing one '*' per character. Handles backspace.
function read-masked() {
    local prompt="$1"
    local -n result="$2"
    local char
    result=""
    printf '%s' "${prompt}"
    while IFS= read -rsn1 char; do
        if [[ -z ${char} || ${char} == $'\n' || ${char} == $'\r' ]]; then
            break
        elif [[ ${char} == $'\x7f' || ${char} == $'\b' ]]; then
            if [[ -n ${result} ]]; then
                result="${result%?}"
                printf '\b \b'
            fi
        else
            result+="${char}"
            printf '*'
        fi
    done
    echo ""
}

# Remove spaces, tabs, CR and LF that copy-paste into a VM console tends to add.
function strip-whitespace() {
    printf '%s' "${1//[[:space:]]/}"
}

# Show enough of a token to recognise it without revealing it.
function mask-token() {
    local token="$1"
    local prefix="${token%%_*}"
    [[ ${prefix} == "${token}" ]] && prefix="" || prefix="${prefix}_"
    [[ ${prefix} == "github_" ]] && prefix="github_pat_"
    printf '%s...%s (%d characters)' "${prefix}" "${token: -4}" "${#token}"
}

# Check the token against the GitHub API. The header is passed on stdin so the
# token does not appear in the process list.
function github-token-valid() {
    local status
    status=$(printf 'Authorization: Bearer %s\n' "$1" |
        curl --silent --output /dev/null --write-out '%{http_code}' --max-time 15 \
            --header @- https://api.github.com/rate_limit) || status="000"
    if [[ ${status} == "000" ]]; then
        error-message "Could not reach api.github.com to verify the token."
        return 1
    fi
    [[ ${status} == "200" ]]
}

# Function to set MaxMind GeoIP license key for Arkime
function malcolm-maxmind() {
    info-message "The build process needs your Maxmind API Key (free)"
    info-message "Get it from https://www.maxmind.com/"
    echo ""
    cd "${MALCOLM_DIR}" || exit
    MAXMIND_ACCOUNT=""
    MAXMIND_KEY=""
    while [[ -z "${MAXMIND_ACCOUNT}" ]]; do
        read -rp "Maxmind GeoIP account ID: " MAXMIND_ACCOUNT
    done
    while [[ -z "${MAXMIND_KEY}" ]]; do
        read -rp "Maxmind GeoIP license key (will echo key): " MAXMIND_KEY
    done
    export MAXMIND_ACCOUNT MAXMIND_KEY
    echo ""
    sed -i -e "s/MAXMIND_GEOIP_DB_ACCOUNT_ID=0/MAXMIND_GEOIP_DB_ACCOUNT_ID=$MAXMIND_ACCOUNT/" config/arkime-secret.env
    sed -i -e "s/MAXMIND_GEOIP_DB_LICENSE_KEY=0/MAXMIND_GEOIP_DB_LICENSE_KEY=$MAXMIND_KEY/" config/arkime-secret.env
    if grep "MAXMIND_GEOIP_DB_ACCOUNT_ID=0" config/arkime-secret.env >/dev/null 2>&1; then
        error-exit-message "Maxmind GeoIP License key not updated, exiting."
    fi
    if grep "MAXMIND_GEOIP_DB_LICENSE_KEY=0" config/arkime-secret.env >/dev/null 2>&1; then
        error-exit-message "Maxmind GeoIP License key not updated, exiting."
    fi
    maxmind-ready || error-exit-message "MaxMind configuration validation failed."
    touch "${CONFIG_DIR}/maxmind_done"
}

# Function to add intel from Critical Path Security to Zeek
function malcolm-zeek-intel() {
    info-message "Clone Zeek intel from Critical Path Security"
    if zeek-intel-ready; then
        touch "${CONFIG_DIR}/zeek_intel_done"
        return
    fi
    CDIR="$(pwd)"
    cd "${MALCOLM_DIR}/zeek/intel" || exit
    [[ -d Zeek-Intelligence-Feeds ]] ||
        git clone --quiet --depth 1 https://github.com/CriticalPathSecurity/Zeek-Intelligence-Feeds.git
    cd "${MALCOLM_DIR}" || exit
    replace-all '/usr/local/zeek/share/zeek/site/Zeek-Intelligence-Feeds' '/opt/zeek/share/zeek/site/intel/Zeek-Intelligence-Feeds' '/opt/zeek/share/zeek/site/intel/Zeek-Intelligence-Feeds' zeek/intel/Zeek-Intelligence-Feeds/main.zeek
    cd "${CDIR}" || exit
    zeek-intel-ready || error-exit-message "Zeek Intelligence Feeds installation validation failed."
    touch "${CONFIG_DIR}/zeek_intel_done"
}

# Change nginx configuration - add nfa
function nginx-configure() {
    info-message "Configure nginx."
    cd "${MALCOLM_DIR}" || exit
    if nginx-ready; then
        touch "${CONFIG_DIR}/nginx_done"
        return
    fi
    require-single-match '^  upstream upload' nginx/nginx.conf
    require-single-match '^    # Malcolm file upload' nginx/nginx.conf
    sed -i -e "/  upstream upload/i \ \ upstream nfa {\n    server nfa:5001;\n  }\n" nginx/nginx.conf
    # shellcheck disable=SC2016
    sed -i -e '/    # Malcolm file upload/i \ \ \ \ # nfa\n    location ~* \/nfa\/(.*) {\n      proxy_pass http:\/\/nfa\/\$1;\n      proxy_redirect off;\n      proxy_set_header Host nfa.malcolm.local;\n    }\n' nginx/nginx.conf
    nginx-ready || error-exit-message "Failed to add the NFA nginx configuration."
    touch "${CONFIG_DIR}/nginx_done"
}

# Function to change Arkime configuration
function malcolm-configure-arkime() {
    info-message "Configure Arkime"
    cd "${MALCOLM_DIR}" || exit
    if ! grep -Fqx 'includes=/opt/arkime/etc/config-local.ini' arkime/etc/config.ini; then
        require-single-match '^\[default\]$' arkime/etc/config.ini
        sed -i -e '/^\[default\]$/a\
includes=/opt/arkime/etc/config-local.ini' arkime/etc/config.ini
    fi
    cp "${MALIR_DIR}/resources/config-local.ini" arkime/etc
    arkime-ready || error-exit-message "Failed to configure Arkime."
    touch "${CONFIG_DIR}/arkime_done"
}

# Function to make pinned Zeek packages installable after upstream moves on.
# zkg clones with --depth 1 and then checks out the pinned commit, which fails with
# "no such commit" once the commit is no longer a branch tip. On failure, fetch the
# exact commit with Malcolm's git_clone_pinned and let zkg install from that local clone.
function zeek-packages-patch() {
    info-message "Patch Zeek package installer to handle pinned commits that are no longer branch tips."
    cd "${MALCOLM_DIR}" || exit
    local file="zeek/scripts/zeek_install_plugins.sh"
    local count line_number snippet
    if zeek-packages-ready; then
        touch "${CONFIG_DIR}/zeek_packages_done"
        return
    fi
    count=$(grep -Fxc -- "${ZKG_INSTALL_LINE}" "${file}" || true)
    [[ ${count} -eq 1 ]] ||
        error-exit-message "Expected one zkg install line in ${file}, found ${count}."
    line_number=$(grep -Fxn -- "${ZKG_INSTALL_LINE}" "${file}" | cut -d: -f1)
    snippet=$(mktemp)
    # shellcheck disable=SC2016
    tee "${snippet}" >/dev/null <<EOF
  ${ZKG_FALLBACK_MARKER}
  echo "zkg could not check out \$COMMIT from \$REPO_URL, retrying from a pinned local clone"
  local LOCAL_DIR RC=0
  LOCAL_DIR="/tmp/zkg-pinned/\$(basename "\${REPO_URL%.git}")"
  rm -rf "\$LOCAL_DIR"
  git_clone_pinned "\$REPO_URL" "\$COMMIT" "\$LOCAL_DIR" &&
    env "\${ENVS[@]}" zkg install --nodeps --force --skiptests "\${EXTRA_ZKG_PARAMS[@]}" --version "\$COMMIT" "\$LOCAL_DIR" || RC=\$?
  rm -rf "\$LOCAL_DIR"
  return \$RC
EOF
    sed -i -e "${line_number}s/\$/ \\&\\& return/" -e "${line_number}r ${snippet}" "${file}"
    rm -f "${snippet}"
    bash -n "${file}" || error-exit-message "Patched ${file} has a syntax error."
    zeek-packages-ready || error-exit-message "Failed to patch ${file}."
    touch "${CONFIG_DIR}/zeek_packages_done"
}

# Write NFA's configuration with Malcolm's admin password. The password may have
# been set in an earlier run, before the reboot, so ask if the known one is wrong.
function write-nfa-config() {
    local password
    password=$(known-admin-password)
    while ! admin-password-valid "${password}"; do
        [[ -t 0 ]] ||
            error-exit-message "NFA needs Malcolm's admin password. Set MALIR_ADMIN_PASSWORD and rerun install.sh."
        error-message "Malcolm's admin password is not the one that malir knows about."
        read-masked "Malcolm admin password (shown as *): " password
    done
    if [[ -s ${ADMIN_PASSWORD_FILE} ]] && ! admin-password-valid "$(cat "${ADMIN_PASSWORD_FILE}")"; then
        info-message "Remove ${ADMIN_PASSWORD_FILE}, since the password was changed."
        rm -f -- "${ADMIN_PASSWORD_FILE}"
    fi
    NFA_PASSWORD="${password//%/%%}" awk '
        /^password = / { print "password = " ENVIRON["NFA_PASSWORD"]; next }
        { print }
    ' "${MALIR_DIR}/resources/nfa-config.ini" >nfa/config.ini
    nfa-config-ready || error-exit-message "Failed to write the NFA configuration."
}

function add-nfa() {
    local commit url built_commit
    info-message "Add nfa"
    cd "${MALCOLM_DIR}" || exit
    commit=$(nfa-pinned-commit) ||
        error-exit-message "No pinned NFA commit found. ${MALIR_DIR} must be a Git clone of malir."
    url=$(git config --file "${MALIR_DIR}/.gitmodules" submodule.resources/nfa.url)
    built_commit=$(cat "${CONFIG_DIR}/nfa_done" 2>/dev/null || true)
    rm -f -- "${CONFIG_DIR}/nfa_done"

    [[ -d nfa ]] || git clone --quiet "${url}" nfa
    git -C nfa cat-file -e "${commit}^{commit}" 2>/dev/null || git -C nfa fetch --quiet "${url}" "${commit}"
    git -C nfa -c advice.detachedHead=false checkout --quiet "${commit}"
    write-nfa-config
    add-nfa-compose-service docker-compose.yml "${MALIR_DIR}/resources/nfa-docker-compose.yml"
    add-nfa-compose-service docker-compose-dev.yml "${MALIR_DIR}/resources/nfa-docker-compose-dev.yml"

    # An image from an earlier commit satisfies build-ready, so rebuild it here.
    if [[ ${built_commit} != "${commit}" ]] && docker image inspect reuteras/nfa:latest >/dev/null 2>&1; then
        info-message "Rebuild the NFA image. Restart Malcolm afterwards if it is running."
        docker compose -f docker-compose-dev.yml build nfa
    fi
    echo "${commit}" >"${CONFIG_DIR}/nfa_done"
    nfa-ready || error-exit-message "NFA configuration or a Docker Compose file is invalid."
}

# End of functions

# Only define the functions when sourced, which upgrade.sh and the tests in ci do.
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then
    return 0
fi

# Create directory for status of installation and setup
info-message "Start installation of Malcolm and extra tools."
test -d "${CONFIG_DIR}" || mkdir -p "${CONFIG_DIR}"
require-supported-platform

# Check for membership in group docker
if ! grep "docker:" /etc/group | grep -E "(,|:)${USER}" >/dev/null; then
    info-message "Add current user to group docker."
    grep docker: /etc/group >/dev/null 2>&1 || sudo groupadd docker
    sudo usermod -aG docker "$USER" || exit
    info-message "Logout and back in again to update group memberships."
    exit
fi

# Checkout Malcolm in home dir
cd "${HOME}" || exit
if ! test -d "${MALCOLM_DIR}"; then
    git clone https://github.com/idaholab/Malcolm.git >/dev/null
    cd "${MALCOLM_DIR}" || exit
    git fetch --all --tags
    info-message "Using version $MALCOLM_VERSION of Malcolm."
    git -c advice.detachedHead=false checkout --quiet tags/"$MALCOLM_VERSION"
else
    [[ -d ${MALCOLM_DIR}/.git ]] || error-exit-message "${MALCOLM_DIR} exists but is not a Git checkout."
    cd "${MALCOLM_DIR}" || exit
    MALCOLM_REMOTE=$(git remote get-url origin 2>/dev/null || true)
    [[ ${MALCOLM_REMOTE} == "https://github.com/idaholab/Malcolm.git" ||
        ${MALCOLM_REMOTE} == "git@github.com:idaholab/Malcolm.git" ]] ||
        error-exit-message "Existing Malcolm checkout has an unexpected origin: ${MALCOLM_REMOTE:-none}."
    EXPECTED_COMMIT=$(git rev-parse --verify --quiet "refs/tags/${MALCOLM_VERSION}^{commit}" || true)
    [[ -n ${EXPECTED_COMMIT} && $(git rev-parse HEAD) == "${EXPECTED_COMMIT}" ]] ||
        error-exit-message "Existing Malcolm checkout is not ${MALCOLM_VERSION}. Run ${MALIR_DIR}/upgrade.sh to upgrade it."
fi

stage-complete os_done os-ready || update-os
stage-complete alkeme_done alkeme-ready || install-alkeme
stage-complete docker_done docker-ready || install-docker
stage-complete configure_done configure-ready || malcolm-configure
stage-complete maxmind_done maxmind-ready || malcolm-maxmind
stage-complete zeek_intel_done zeek-intel-ready || malcolm-zeek-intel
stage-complete arkime_done arkime-ready || malcolm-configure-arkime
stage-complete nginx_done nginx-ready || nginx-configure
stage-complete nfa_done nfa-ready || add-nfa
stage-complete zeek_packages_done zeek-packages-ready || zeek-packages-patch
stage-complete build_done build-ready || malcolm-build

info-message "Installation done."

# Offer to free disk space used by the build. Images are kept.
if [[ -t 0 ]]; then
    info-message "The build leaves Docker build cache, apt cache and logs on disk."
    bash "${MALIR_DIR}/clean.sh" || error-message "Cleaning failed. Run ${MALIR_DIR}/clean.sh to try again."
else
    info-message "Run ${MALIR_DIR}/clean.sh to free disk space used by the build."
fi

show-admin-password
info-message "Start Malcolm by changing to the ~/Malcolm directory and run ./scripts/start."
