#!/bin/bash
#
# Free disk space on the VM. Shows what each step would free and asks before
# running it. Docker images and containers are never removed, so Malcolm does
# not need to be rebuilt afterwards.
#
# Usage: ./clean.sh [-y|--yes]   (-y runs every step without asking)

set -Euo pipefail

JOURNAL_MAX_SIZE="100M"
ASSUME_YES=false

case "${1:-}" in
"") ;;
-y | --yes) ASSUME_YES=true ;;
*)
    echo "Usage: $0 [-y|--yes]" >&2
    exit 2
    ;;
esac

function info-message() {
    echo "**** INFO: $*"
}

function error-message() {
    (>&2 echo "**** ERROR: $*")
}

# Ask a yes/no question, defaulting to no. Always yes with -y.
function confirm() {
    local answer=""
    ${ASSUME_YES} && return 0
    read -rp "$* [y/N] " answer || return 1
    [[ ${answer} =~ ^[Yy]([Ee][Ss])?$ ]]
}

function disk-free() {
    df -h --output=avail / | tail -n 1 | tr -d ' '
}

function clean-docker-build-cache() {
    local size
    if ! docker info >/dev/null 2>&1; then
        info-message "Docker is not available, skipping Docker build cache."
        return
    fi
    size=$(docker system df --format '{{if eq .Type "Build Cache"}}{{.Reclaimable}}{{end}}' | tr -d '[:space:]')
    if confirm "Remove all Docker build cache (${size:-unknown} reclaimable, built images are kept)?"; then
        docker builder prune --all --force || error-message "Failed to prune Docker build cache."
    fi
}

function clean-apt() {
    local size
    size=$(sudo du -sh /var/cache/apt 2>/dev/null | cut -f1)
    if confirm "Clean apt package cache (${size:-unknown}) and remove unused packages?"; then
        sudo apt-get -y autoremove || error-message "apt-get autoremove failed."
        sudo apt-get clean || error-message "apt-get clean failed."
    fi
}

function clean-journal() {
    local size
    size=$(sudo journalctl --disk-usage 2>/dev/null | grep -Eo '[0-9.]+[KMGT]?B?' | head -n 1)
    if confirm "Shrink systemd journal logs (${size:-unknown}) to at most ${JOURNAL_MAX_SIZE}?"; then
        sudo journalctl --vacuum-size="${JOURNAL_MAX_SIZE}" || error-message "Failed to shrink journal logs."
    fi
}

BEFORE=$(disk-free)
info-message "Free disk space on /: ${BEFORE}"
clean-docker-build-cache
clean-apt
clean-journal
info-message "Free disk space on /: ${BEFORE} before, $(disk-free) now."
