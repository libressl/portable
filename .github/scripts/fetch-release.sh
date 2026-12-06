#!/bin/sh
# Copyright (c) 2026 Joshua Sing <joshua@joshuasing.dev>
#
# Permission to use, copy, modify, and distribute this software for any
# purpose with or without fee is hereby granted, provided that the above
# copyright notice and this permission notice appear in all copies.
#
# THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
# WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
# MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
# ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
# WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
# ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
# OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

#
# Usage: fetch-release.sh [-w minutes] <tag> <directory>
#  Downloads the release tarball, its signatures and the release notes for
#  the given tag (e.g. v4.4.1 or 4.4.1) from the OpenBSD mirror into
#  <directory>. Verifies them with signify(1) and libressl.pub, then checks
#  the GPG signatures with the key in libressl.asc. Requires curl, signify,
#  gpg and gpgv.
#
#  -w minutes  Wait up to this many minutes for the release to appear on
#              the mirror before downloading.
#
#  The mirror defaults to https://ftp.openbsd.org/pub/OpenBSD/LibreSSL, but
#  can be changed by setting the environment variable $LIBRESSL_MIRROR.
#  Only HTTPS with TLS 1.3 is allowed.
#

set -eu

progname="${0##*/}"

log() {
	echo "$progname: $*" 1>&2
}

fatal() {
	log "$@"
	exit 1
}

usage() {
	echo "usage: $progname [-w minutes] tag directory" 1>&2
	exit 1
}

wait_minutes=0
while getopts w: opt; do
	case "$opt" in
	w)	wait_minutes="$OPTARG" ;;
	*)	usage ;;
	esac
done
shift $((OPTIND - 1))

[ "$#" -eq 2 ] || usage

tag="$1"
dir="$2"

# matches checks that $1 is one line that fully matches the extended regex $2.
# grep checks each line, so reject values with a newline.
matches() {
	[ "$(printf '%s\n' "$1" | wc -l)" -eq 1 ] &&
	    printf '%s\n' "$1" | grep -Eqx "$2"
}

matches "$wait_minutes" '[0-9]+' ||
    fatal "invalid wait time '$wait_minutes'"

matches "$tag" 'v?[0-9]+\.[0-9]+\.[0-9]+(rc[0-9]+)?' ||
    fatal "invalid tag '$tag'"

version="${tag#v}"
tarball="libressl-$version.tar.gz"
mirror="${LIBRESSL_MIRROR:-https://ftp.openbsd.org/pub/OpenBSD/LibreSSL}"
pubkey="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)/libressl.pub"

# On Debian, "signify" can be a different program. Try signify-openbsd first.
if command -v signify-openbsd >/dev/null 2>&1; then
	signify=signify-openbsd
elif command -v signify >/dev/null 2>&1; then
	signify=signify
else
	fatal "signify not found"
fi
for cmd in curl gpg gpgv; do
	command -v "$cmd" >/dev/null 2>&1 || fatal "$cmd not found"
done

fetch() {
	# -q: ignore .curlrc.
	# --location --max-redirs 0: make a redirect an error.
	curl -q \
	    --proto '=https' --tlsv1.3 \
	    --location --max-redirs 0 \
	    --fail --silent --show-error \
	    --connect-timeout 30 --max-time 600 \
	    --max-filesize 64M \
	    "$@"
}

# Check the tarball is on the mirror, waiting up to -w minutes.
waited=0
while ! fetch --head --output /dev/null "$mirror/$tarball"; do
	[ "$waited" -lt "$wait_minutes" ] ||
	    fatal "timed out waiting for $mirror/$tarball"
	log "waiting for $tarball ($waited/$wait_minutes min)"
	waited=$((waited + 1))
	sleep 60
done

mkdir -p -- "$dir"
cd -- "$dir"

# Download each of the release assets from the mirror.
download_files="$tarball $tarball.asc libressl-$version-relnotes.txt
    SHA256 SHA256.asc SHA256.sig libressl.asc"

for file in $download_files; do
	log "downloading $mirror/$file"
	if ! fetch --retry 3 --output "$file" "$mirror/$file"; then
		rm -f -- "$file"
		fatal "failed to download $file"
	fi
done

# Verify the signature of SHA256.sig and the checksums of the listed files.
"$signify" -C -p "$pubkey" -x SHA256.sig \
    "$tarball" "libressl-$version-relnotes.txt" libressl.asc

# Verify SHA256 matches the list embedded in SHA256.sig.
tail -n +3 SHA256.sig | cmp -s - SHA256 ||
    fatal "SHA256 does not match the list signed in SHA256.sig"

# Verify the GPG signatures. libressl.asc is trusted because it is verified
# with signify above. The key is not a release asset, so remove it after use.
gpg --dearmor < libressl.asc > libressl.gpg
gpgv --keyring ./libressl.gpg "$tarball.asc" "$tarball"
gpgv --keyring ./libressl.gpg SHA256.asc SHA256
rm -f libressl.asc libressl.gpg
