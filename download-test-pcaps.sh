#!/bin/bash

URLS="https://www.malware-traffic-analysis.net/2026/10/16/2026-10-16-Coruna-like-iOS-exploit-traffic.pcap.zip \
    https://www.malware-traffic-analysis.net/2022/03/21/2022-03-21-traffic-analysis-exercise.pcap.zip \
    https://www.malware-traffic-analysis.net/2022/02/23/2022-02-23-traffic-analysis-exercise.pcap.zip \
    https://www.malware-traffic-analysis.net/2022/01/07/2022-01-07-traffic-analysis-exercise.pcap.zip \
    https://www.malware-traffic-analysis.net/2021/12/08/2021-12-08-ISC-Forensic-Challenge.pcap.zip \
    https://www.malware-traffic-analysis.net/2021/10/22/2021-10-22-ISC-forensic-challenge-traffic.pcap.zip \
    https://www.malware-traffic-analysis.net/2021/09/10/2021-09-10-traffic-analysis-exercise.pcap.zip \
    https://www.malware-traffic-analysis.net/2021/08/19/2021-08-19-traffic-analysis-exercise.pcap.zip \
    https://www.malware-traffic-analysis.net/2021/07/14/2021-07-traffic-analysis-exercise.pcap.zip \
    https://www.malware-traffic-analysis.net/2021/02/08/2021-02-08-traffic-analysis-exercise.pcap.zip \
    https://www.malware-traffic-analysis.net/2021/01/21/2021-01-21-traffic-analysis-exercise.pcap.zip"

DEST_DIR="${HOME}/Downloads/malir-pcaps"
WORK_DIR=$(mktemp -d) || exit
trap 'rm -rf -- "${WORK_DIR}"' EXIT
mkdir -p -- "${DEST_DIR}" || exit

FAILED=0
echo "Download sample pcap files from https://www.malware-traffic-analysis.net/ and save them in ${DEST_DIR}."
for url in ${URLS}; do
    file="${WORK_DIR}/${url##*/}"
    echo "Download ${url}"
    if ! wget -q -O "${file}" "${url}"; then
        echo "**** ERROR: Failed to download ${url}" >&2
        FAILED=1
        continue
    fi
    # The password contains the publication date, which is the path in the URL.
    number=$(echo "${url}" | cut -d/ -f4-6 | tr -d '/')
    password="infected_${number}"
    echo "Unzip ${url##*/} with password ${password}"
    if ! unzip -q -o -P "${password}" "${file}" -d "${DEST_DIR}"; then
        echo "**** ERROR: Failed to unzip ${url##*/}" >&2
        FAILED=1
    fi
    rm -f -- "${file}"
done

exit "${FAILED}"
