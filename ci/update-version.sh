#!/bin/bash
#
# Update the version of Malcolm or Alkeme in install.sh to the latest release.
# Prints the new version, or nothing if install.sh is up to date. Needs gh.
#
# Usage: ci/update-version.sh malcolm|alkeme

set -Eeuo pipefail

INSTALL="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/install.sh"

function current() {
    sed -n "s/^$1=\"\(.*\)\"\$/\1/p" "${INSTALL}"
}

function replace() {
    sed -i "s/^$1=\".*\"\$/$1=\"$2\"/" "${INSTALL}"
    [[ $(current "$1") == "$2" ]]
}

case "${1:-}" in
malcolm) REPO="idaholab/Malcolm" NAME="MALCOLM_VERSION" ;;
alkeme) REPO="arkime/alkeme" NAME="ALKEME_VERSION" ;;
*)
    echo "Usage: $0 malcolm|alkeme" >&2
    exit 2
    ;;
esac

OLD=$(current "${NAME}")
NEW=$(gh api "repos/${REPO}/releases/latest" --jq .tag_name)
# The version is written to a script and used in a branch name.
if [[ ! ${NEW} =~ ^v[0-9]+(\.[0-9]+)+$ ]]; then
    echo "**** ERROR: Unexpected version '${NEW}' of ${REPO}." >&2
    exit 1
fi
if [[ ${NEW} == "${OLD}" || $(printf '%s\n' "${OLD}" "${NEW}" | sort -V | tail -n 1) == "${OLD}" ]]; then
    exit 0
fi

if [[ $1 == "alkeme" ]]; then
    FILE=$(mktemp)
    trap 'rm -f -- "${FILE}"' EXIT
    curl --fail --location --silent --show-error --output "${FILE}" \
        "https://github.com/${REPO}/releases/download/${NEW}/alkeme-linux-arm64"
    replace ALKEME_SHA256 "$(sha256sum "${FILE}" | cut -d' ' -f1)"
fi
replace "${NAME}" "${NEW}"
echo "${NEW}"
