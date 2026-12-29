#!/bin/bash

set -Eeuo pipefail

CONFIG_DIR="${HOME}/.config/malir"
MALIR_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"


# Functions to print messages
function info-message() {
    echo "**** INFO: $*"
}


function error-message() {
    (>&2 echo "**** ERROR: $*")
}


# Show the output of a command only if it fails
function run-quiet() {
    local output
    if ! output=$("$@" 2>&1); then
        echo "${output}" >&2
        error-message "Command failed: $*"
        return 1
    fi
}


function apt-install() {
    run-quiet sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}


# The desktop settings need GNOME and a graphical session
function desktop-available() {
    command -v gsettings > /dev/null &&
        gsettings get org.gnome.shell favorite-apps > /dev/null 2>&1
}


function add-favorite() {
    local app="$1"
    local favorites
    favorites=$(gsettings get org.gnome.shell favorite-apps)
    [[ ${favorites} != *"'${app}'"* ]] || return 0
    info-message "Add ${app} to favorites."
    if [[ ${favorites} == *"[]" ]]; then
        gsettings set org.gnome.shell favorite-apps "['${app}']"
    else
        gsettings set org.gnome.shell favorite-apps "${favorites%]}, '${app}']"
    fi
}


function configure-desktop() {
    add-favorite org.gnome.Terminal.desktop
    add-favorite chromium.desktop
    if [[ ! -e "${CONFIG_DIR}/google_done" ]]; then
        info-message "Set Chromium as default browser."
        xdg-settings set default-web-browser chromium.desktop
        touch "${CONFIG_DIR}/google_done"
    fi
    if [[ ! -e "${CONFIG_DIR}/background_done" ]]; then
        info-message "Set background."
        gsettings set org.gnome.desktop.background picture-uri "file://${MALIR_DIR}/resources/bg.jpg"
        touch "${CONFIG_DIR}/background_done"
    fi
}


mkdir -p "${CONFIG_DIR}"
echo "wireshark-common wireshark-common/install-setuid boolean true" | \
    sudo debconf-set-selections

info-message "Update apt."
run-quiet sudo apt-get update
info-message "Install packages."
apt-install \
    7zip \
    ascii \
    bsdgames \
    chromium \
    dos2unix \
    exfat-fuse \
    ghex \
    git \
    jq \
    ngrep \
    python3-yara \
    screen \
    sqlite3 \
    sqlitebrowser \
    strace \
    tcpslice \
    tmux \
    tshark \
    unrar-free \
    vim \
    vim-doc \
    vim-scripts \
    whois \
    wireshark \
    wswedish \
    yara \
    yara-doc \
    zip

if desktop-available; then
    configure-desktop
else
    info-message "No GNOME session found, skipping the desktop settings. Run tools.sh from the desktop to apply them."
fi
info-message "Tools installed."
