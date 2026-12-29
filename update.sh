#!/bin/bash

set -Eeuo pipefail

function update-zeek-intel-critical-path-security(){
    local old_path='/usr/local/zeek/share/zeek/site/Zeek-Intelligence-Feeds'
    local new_path='/opt/zeek/share/zeek/site/intel/Zeek-Intelligence-Feeds'

    cd ~/Malcolm/zeek/intel/Zeek-Intelligence-Feeds
    git fetch origin master
    git reset --hard FETCH_HEAD
    git clean -df

    # The reset restores the upstream paths, so change them again as install.sh does.
    sed -i -e "s|${old_path}|${new_path}|g" main.zeek
    if ! grep -Fq "${new_path}" main.zeek; then
        echo "**** ERROR: No feed paths found in ${PWD}/main.zeek." >&2
        exit 1
    fi
}

update-zeek-intel-critical-path-security
