#!/bin/bash
#
# Count values in one uploaded PCAP with Malcolm's field aggregation API, for
# example the user agents or DNS queries. Read-only. See usage below.

set -Eeuo pipefail

QUERIES="useragents dns tls ja4 severity"

URL="${MALCOLM_URL:-https://localhost}"
ADMIN_USER="${MALIR_ADMIN_USER:-admin}"
TAG=""
ALL_UPLOADS=false
FROM="0"
TO="now"
LIMIT=25
JSON=false
INSECURE=false
INCOMPLETE=false

function usage() {
    cat <<USAGE
Usage: $0 QUERY -t TAG [options]
       $0 QUERY -a [options]

Queries:
  tags         Tags in Malcolm. Use it to find the tag of an upload.
  useragents   User agents
  dns          DNS queries
  tls          TLS server names (SNI)
  ja4          JA4 client fingerprints
  severity     Malcolm's severity tags
  all          All of the above except tags

Options:
  -t TAG       Only count events with this tag. Tags are case-sensitive.
  -a           Count events from all uploads. Default for the query tags.
  -f FROM      Start of the time range, default is all data
  -T TO        End of the time range, default is now
  -n LIMIT     Number of values to show, default ${LIMIT}
  -j           Write the API's JSON response, one object per query
  -k           Don't verify the certificate. Always the case for localhost.
  -h           Show this help

The time is when the packets were captured, not when they were uploaded. Use
UTC, like 2022-03-21T14:00:00Z.

The password is read from MALIR_ADMIN_PASSWORD. If it isn't set, malir's default
password is tried on localhost, and otherwise the password is asked for.
MALIR_ADMIN_USER changes the user from admin and MALCOLM_URL the address from
https://localhost.

Exit status: 0 success, 1 error, 2 wrong usage, 3 incomplete results.
USAGE
}

function error-exit() {
    echo "**** ERROR: $*" >&2
    exit 1
}

function usage-error() {
    echo "**** ERROR: $*" >&2
    echo "Run $0 -h for help." >&2
    exit 2
}

function warning() {
    echo "**** WARNING: $*" >&2
}

function query-field() {
    case "$1" in
    tags) echo "tags" ;;
    useragents) echo "user_agent.original" ;;
    dns) echo "zeek.dns.query" ;;
    tls) echo "tls.client.server_name" ;;
    ja4) echo "tls.client.ja4" ;;
    severity) echo "event.severity_tags" ;;
    *) return 1 ;;
    esac
}

# Escape a string for a quoted value in a curl config file.
function curl-quote() {
    local value="${1//\\/\\\\}"
    printf '"%s"' "${value//\"/\\\"}"
}

function default-password-valid() {
    curl --silent --insecure --fail --max-time 10 --output /dev/null \
        --user "${ADMIN_USER}:password" "${URL%/}/mapi/ping"
}

# Send a query and print the response. A POST request is used since the API
# ignores a filter that it can't parse in a GET request.
function api-aggregate() {
    local field="$1"
    local body response status message
    local -a options=(--silent --show-error --max-time 120)
    ! ${INSECURE} || options+=(--insecure)

    # "!field": null only matches events that have the field.
    body=$(jq -n --arg field "${field}" --arg tag "${TAG}" --arg from "${FROM}" --arg to "${TO}" \
        --argjson limit "${LIMIT}" '{
            from: $from, to: $to, limit: $limit, doctype: "network",
            filter: ({("!" + $field): null} + (if $tag == "" then {} else {tags: $tag} end))
        }')
    # The password is passed on stdin so it does not appear in the process list.
    response=$(printf 'user = %s\n' "$(curl-quote "${ADMIN_USER}:${PASSWORD}")" |
        curl --config - "${options[@]}" --write-out '\n%{http_code}' \
            --header 'Content-Type: application/json' --data-binary "${body}" \
            "${URL%/}/mapi/agg/${field}") ||
        error-exit "Could not connect to ${URL}. Is Malcolm running?"
    status="${response##*$'\n'}"
    response="${response%$'\n'*}"
    case "${status}" in
    200) ;;
    401) error-exit "Wrong user name or password for ${ADMIN_USER}." ;;
    403) error-exit "${ADMIN_USER} is not allowed to use the API." ;;
    502 | 503 | 504) error-exit "Malcolm is not ready yet (HTTP ${status}). Try again in a few minutes." ;;
    *)
        message=$(jq -r '.error? // empty' <<<"${response}" 2>/dev/null || true)
        error-exit "The API answered with HTTP ${status}${message:+: ${message}}"
        ;;
    esac
    jq -e --arg field "${field}" 'has($field)' <<<"${response}" >/dev/null 2>&1 ||
        error-exit "Unexpected response from ${URL}/mapi. Is it a Malcolm server?"
    printf '%s\n' "${response}"
}

function print-table() {
    local name="$1" field="$2" response="$3"
    echo "== ${name} (${field})"
    # Values come from network traffic. Replace control characters, which could
    # otherwise change what the terminal shows.
    jq -r --arg field "${field}" '
        def clean: tostring | gsub("[\\x{00}-\\x{1f}\\x{7f}-\\x{9f}\\x{200b}-\\x{200f}\\x{202a}-\\x{202e}\\x{2066}-\\x{2069}]"; "?");
        .[$field]
        | (.buckets[] | "\(.doc_count)\t\(.key | clean)"),
          (if .buckets == [] then "No events found." else empty end),
          (if (.sum_other_doc_count // 0) > 0
           then "Not shown: \(.sum_other_doc_count) events with other values. Use -n to show more."
           else empty end)
    ' <<<"${response}" | awk -F '\t' 'NF > 1 { printf "%10s  %s\n", $1, $2; next } { print }'
    echo
}

# A mistyped tag must not look like an upload without interesting traffic.
function check-tag() {
    local response
    response=$(api-aggregate tags)
    jq -e '.tags.buckets != []' <<<"${response}" >/dev/null ||
        error-exit "No events with the tag '${TAG}' in the time range. '$0 tags' shows the tags."
}

function run-query() {
    local name="$1"
    local field response
    field=$(query-field "${name}")
    response=$(api-aggregate "${field}")
    if ${JSON}; then
        # ASCII output, so that control characters are escaped.
        jq -ca --arg query "${name}" '{query: $query} + .' <<<"${response}"
    else
        print-table "${name}" "${field}" "${response}"
    fi
    if ! jq -e '.timed_out == false and .shards.failed == 0' <<<"${response}" >/dev/null; then
        warning "The search for ${name} was not complete, so events can be missing."
        INCOMPLETE=true
    fi
}

QUERY=""
if [[ $# -gt 0 && $1 != -* ]]; then
    QUERY="$1"
    shift
fi
while getopts ':t:af:T:n:jkh' option; do
    case "${option}" in
    t) TAG="${OPTARG}" ;;
    a) ALL_UPLOADS=true ;;
    f) FROM="${OPTARG}" ;;
    T) TO="${OPTARG}" ;;
    n) LIMIT="${OPTARG}" ;;
    j) JSON=true ;;
    k) INSECURE=true ;;
    h)
        usage
        exit 0
        ;;
    :) usage-error "Option -${OPTARG} needs a value." ;;
    *) usage-error "Unknown option -${OPTARG}." ;;
    esac
done
shift $((OPTIND - 1))

[[ -n ${QUERY} ]] || usage-error "No query given."
[[ $# -eq 0 ]] || usage-error "Unexpected argument '$1'."
[[ ${QUERY} == "all" ]] || query-field "${QUERY}" >/dev/null || usage-error "Unknown query '${QUERY}'."
[[ ${LIMIT} =~ ^[1-9][0-9]{0,4}$ ]] || usage-error "The limit must be from 1 to 99999."
[[ -n ${FROM} && -n ${TO} ]] || usage-error "The time can't be empty."
[[ ${URL} == https://* ]] || usage-error "MALCOLM_URL must start with https://."
if [[ -n ${TAG} ]]; then
    ! ${ALL_UPLOADS} || usage-error "Use either -t or -a."
elif [[ ${QUERY} != "tags" ]] && ! ${ALL_UPLOADS}; then
    usage-error "Select an upload with -t TAG, or all uploads with -a. '$0 tags' shows the tags."
fi
LOCAL=false
if [[ ${URL} =~ ^https://(localhost|127\.0\.0\.1)([:/]|$) ]]; then
    LOCAL=true
    INSECURE=true
fi
for command in curl jq; do
    command -v "${command}" >/dev/null || error-exit "${command} is not installed."
done

if [[ -n ${MALIR_ADMIN_PASSWORD:-} ]]; then
    PASSWORD="${MALIR_ADMIN_PASSWORD}"
elif ${LOCAL} && default-password-valid; then
    PASSWORD="password"
elif [[ -t 0 ]]; then
    read -rsp "Password for ${ADMIN_USER} on ${URL}: " PASSWORD
    echo >&2
else
    error-exit "Set MALIR_ADMIN_PASSWORD, since there is no terminal to ask for the password."
fi

[[ -z ${TAG} ]] || check-tag
if [[ ${QUERY} == "all" ]]; then
    for name in ${QUERIES}; do
        run-query "${name}"
    done
else
    run-query "${QUERY}"
fi
! ${INCOMPLETE} || exit 3
