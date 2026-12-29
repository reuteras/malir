#!/usr/bin/env bats
# Tests for generate-tor-exit-intel.sh. Each test builds a small exit-list
# archive in the CollecTor layout, and a stub curl serves it. HOME and
# MALCOLM_DIR are temporary. Nothing reaches the network.

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SCRIPT="$REPO/generate-tor-exit-intel.sh"
DATE=2025-11-05
URL="https://collector.torproject.org/archive/exit-lists/exit-list-2025-11.tar.xz"

setup() {
	export HOME="$BATS_TEST_TMPDIR/home" MALCOLM_DIR="$BATS_TEST_TMPDIR/Malcolm"
	export ARCHIVE="$BATS_TEST_TMPDIR/exit-list-2025-11.tar.xz" CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
	mkdir -p "$HOME" "$MALCOLM_DIR/zeek/intel" "$BATS_TEST_TMPDIR/stubs"
	OUTPUT="$MALCOLM_DIR/zeek/intel/Tor/tor-exit-nodes-$DATE.intel"
	METADATA="$HOME/.config/malir/tor-exit-intel/tor-exit-nodes-$DATE.txt"

	cat >"$BATS_TEST_TMPDIR/stubs/curl" <<'EOF'
#!/bin/bash
out=""
while [[ $# -gt 0 ]]; do
	case "$1" in
	--output) out="$2"; shift ;;
	https://*) echo "$1" >>"$CURL_LOG" ;;
	esac
	shift
done
[[ -f "$ARCHIVE" ]] || { echo "curl: (22) 404" >&2; exit 22; }
cp "$ARCHIVE" "$out"
EOF
	chmod +x "$BATS_TEST_TMPDIR/stubs/curl"
	PATH="$BATS_TEST_TMPDIR/stubs:$PATH"
	SNAPSHOTS="$BATS_TEST_TMPDIR/snapshots"
}

# snapshot <day folder> <name> <exit address>...: one exit-list file.
snapshot() {
	local dir="$SNAPSHOTS/exit-list-2025-11/$1" file="$2" address
	shift 2
	mkdir -p "$dir"
	{
		echo "@type tordnsel 1.0"
		echo "Downloaded 2025-11-05 01:00:00"
		for address in "$@"; do
			echo "ExitNode 0011223344556677889900112233445566778899"
			echo "Published 2025-11-05 00:00:00"
			echo "ExitAddress $address 2025-11-05 00:30:00"
		done
	} >"$dir/$file"
}

archive() { tar -C "$SNAPSHOTS" -cJf "$ARCHIVE" exit-list-2025-11; }

@test "writes the unique addresses of every snapshot of the day" {
	snapshot 05 2025-11-05-01-00-00 192.0.2.10 198.51.100.7
	snapshot 05 2025-11-05-13-00-00 198.51.100.7 203.0.113.1
	# Other days, and a file that is not a snapshot, are left out.
	snapshot 04 2025-11-04-23-00-00 192.0.2.99
	snapshot 06 2025-11-06-00-00-00 192.0.2.98
	snapshot 05 2025-11-05-01-00-00.bak 192.0.2.97
	archive

	run "$SCRIPT" "$DATE"
	[ "$status" -eq 0 ]
	[[ "$output" == *"Wrote 3 unique Tor exit addresses from 2 snapshots."* ]]
	grep -qx "$URL" "$CURL_LOG"
	[ "$(head -1 "$OUTPUT")" = "$(printf '#fields\tindicator\tindicator_type\tmeta.source\tmeta.desc\tmeta.url')" ]
	[ "$(tail -n +2 "$OUTPUT" | cut -f1)" = "192.0.2.10
198.51.100.7
203.0.113.1" ]
	[ "$(sed -n 2p "$OUTPUT")" = "$(printf '192.0.2.10\tIntel::ADDR\tTor Project CollecTor\tListed in Tor exit snapshots for %s\t%s' "$DATE" "$URL")" ]
	grep -qx "snapshots=2" "$METADATA"
	grep -qx "unique_exit_addresses=3" "$METADATA"
	grep -qx "archive_sha256=$(sha256sum "$ARCHIVE" | cut -d' ' -f1)" "$METADATA"
}

@test "anything but an IPv4 address is dropped" {
	snapshot 05 2025-11-05-01-00-00 192.0.2.10 256.1.1.1 1.2.3 1.2.3.4.5 a.b.c.d 2001:db8::1 '1.2.3.-4'
	archive

	run "$SCRIPT" "$DATE"
	[ "$status" -eq 0 ]
	[ "$(tail -n +2 "$OUTPUT" | cut -f1)" = "192.0.2.10" ]
}

@test "no valid address fails without writing the intel file" {
	snapshot 05 2025-11-05-01-00-00 256.1.1.1
	archive

	run "$SCRIPT" "$DATE"
	[ "$status" -eq 1 ]
	[[ "$output" == *"No valid Tor exit addresses were found"* ]]
	[ ! -e "$OUTPUT" ]
}

@test "no snapshot for the day fails" {
	snapshot 04 2025-11-04-23-00-00 192.0.2.10
	archive

	run "$SCRIPT" "$DATE"
	[ "$status" -eq 1 ]
	[[ "$output" == *"contains no exit-list snapshots for $DATE"* ]]
}

@test "a failed download fails" {
	run "$SCRIPT" "$DATE"
	[ "$status" -eq 1 ]
	[[ "$output" == *"Unable to download"* ]]
}

@test "dates in the wrong format, impossible or in the future are refused" {
	for date in 2025-11-5 05-11-2025 2025-02-30 2025-13-01 "$(date -d tomorrow +%F)"; do
		run "$SCRIPT" "$date"
		[ "$status" -eq 1 ]
		[[ "$output" == *"ERROR"* ]]
	done
	[ ! -f "$CURL_LOG" ]
}

@test "a Malcolm without zeek/intel is refused" {
	rm -r "$MALCOLM_DIR/zeek"
	run "$SCRIPT" "$DATE"
	[ "$status" -eq 1 ]
	[[ "$output" == *"Malcolm intelligence directory not found"* ]]
}

@test "usage" {
	run "$SCRIPT"
	[ "$status" -eq 2 ]
	[[ "$output" == *"Usage:"* ]]
}
