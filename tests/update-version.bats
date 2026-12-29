#!/usr/bin/env bats
# Tests for ci/update-version.sh. Each test runs a copy of the script next to
# a copy of install.sh, with stubs: gh prints $TAG as the latest release, and
# curl writes $ALKEME_BINARY (or fails when it is unset). Nothing reaches the
# network.

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup() {
	ROOT="$BATS_TEST_TMPDIR/repo"
	STUBS="$BATS_TEST_TMPDIR/stubs"
	export GH_LOG="$BATS_TEST_TMPDIR/gh.log" CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
	mkdir -p "$ROOT/ci" "$STUBS"
	cp "$REPO/ci/update-version.sh" "$ROOT/ci/"
	cp "$REPO/install.sh" "$ROOT/"
	cp "$ROOT/install.sh" "$BATS_TEST_TMPDIR/install.sh.orig"
	MALCOLM=$(current MALCOLM_VERSION)
	ALKEME=$(current ALKEME_VERSION)
	ALKEME_SHA=$(current ALKEME_SHA256)

	cat >"$STUBS/gh" <<'EOF'
#!/bin/bash
echo "$*" >>"$GH_LOG"
echo "$TAG"
EOF
	cat >"$STUBS/curl" <<'EOF'
#!/bin/bash
out=""
while [[ $# -gt 0 ]]; do
	case "$1" in
	--output) out="$2"; shift ;;
	https://*) echo "$1" >>"$CURL_LOG" ;;
	esac
	shift
done
[[ -n "${ALKEME_BINARY:-}" ]] || { echo "curl: (22) 404" >&2; exit 22; }
printf '%s' "$ALKEME_BINARY" >"$out"
EOF
	chmod +x "$STUBS/"*
	PATH="$STUBS:$PATH"
}

current() { sed -n "s/^$1=\"\(.*\)\"\$/\1/p" "$ROOT/install.sh"; }
unchanged() { diff "$BATS_TEST_TMPDIR/install.sh.orig" "$ROOT/install.sh"; }
update() { run "$ROOT/ci/update-version.sh" "$@"; }

# bump <vX.Y.Z> <part>: the version with part 1, 2 or 3 raised by one.
bump() {
	local -a v
	IFS=. read -r -a v <<<"${1#v}"
	v[$2 - 1]=$((v[$2 - 1] + 1))
	local IFS=.
	echo "v${v[*]}"
}

@test "malcolm: a newer release is written and printed" {
	tag=$(bump "$MALCOLM" 3)

	TAG="$tag" update malcolm
	[ "$status" -eq 0 ]
	[ "$output" = "$tag" ]
	[ "$(current MALCOLM_VERSION)" = "$tag" ]
	[ "$(current ALKEME_VERSION)" = "$ALKEME" ]
	grep -qx "api repos/idaholab/Malcolm/releases/latest --jq .tag_name" "$GH_LOG"
	# Only the version line changed.
	[ "$(diff "$BATS_TEST_TMPDIR/install.sh.orig" "$ROOT/install.sh" | grep -c '^[<>]')" -eq 2 ]
}

@test "malcolm: the same release changes nothing" {
	TAG="$MALCOLM" update malcolm
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	unchanged
}

@test "malcolm: an older release is not a downgrade" {
	TAG=v1.0.0 update malcolm
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	unchanged
}

@test "versions compare by number, not as text" {
	sed -i 's/^MALCOLM_VERSION=.*/MALCOLM_VERSION="v26.12.9"/' "$ROOT/install.sh"

	TAG=v26.9.0 update malcolm
	[ -z "$output" ]
	TAG=v26.12.10 update malcolm
	[ "$output" = v26.12.10 ]
	[ "$(current MALCOLM_VERSION)" = v26.12.10 ]
}

@test "an unexpected tag is refused" {
	for tag in v99.0.0-rc1 latest 99.0.0 'v99.0;x' ''; do
		TAG="$tag" update malcolm
		[ "$status" -eq 1 ]
		[[ "$output" == *"Unexpected version"* ]]
	done
	unchanged
}

@test "alkeme: a newer release updates the version and the SHA256 of the download" {
	binary="not really an arm64 binary"
	tag=$(bump "$ALKEME" 2)
	sha=$(printf '%s' "$binary" | sha256sum | cut -d' ' -f1)

	TAG="$tag" ALKEME_BINARY="$binary" update alkeme
	[ "$status" -eq 0 ]
	[ "$output" = "$tag" ]
	[ "$(current ALKEME_VERSION)" = "$tag" ]
	[ "$(current ALKEME_SHA256)" = "$sha" ]
	[ "$sha" != "$ALKEME_SHA" ]
	grep -qx "https://github.com/arkime/alkeme/releases/download/$tag/alkeme-linux-arm64" "$CURL_LOG"
	[ "$(current MALCOLM_VERSION)" = "$MALCOLM" ]
}

@test "alkeme: a failed download changes nothing" {
	TAG="$(bump "$ALKEME" 2)" update alkeme
	[ "$status" -ne 0 ]
	unchanged
}

@test "usage" {
	update
	[ "$status" -eq 2 ]
	[[ "$output" == *"Usage:"* ]]
	update arkime
	[ "$status" -eq 2 ]
}
