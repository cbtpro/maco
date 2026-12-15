#!/bin/bash
set -euo pipefail
maco_repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
maco_build_dir="${1:-${TMPDIR:-/tmp}/maco-browser-storage-build}"
maco_cmake="${MACO_CMAKE:-cmake}"
mkdir -p "$maco_build_dir"
fetch_source() {
  local name="$1" version="$2" checksum="$3"
  local archive="$maco_build_dir/$name-$version.tar.gz"
  if [ ! -f "$archive" ]; then curl --fail --location --max-time 120 "https://github.com/google/$name/archive/refs/tags/$version.tar.gz" --output "$archive"; fi
  [ "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" = "$checksum" ] || { echo "Source checksum mismatch: $name" >&2; exit 1; }
  if [ ! -d "$maco_build_dir/$name-$version" ]; then tar -xzf "$archive" -C "$maco_build_dir"; fi
}
fetch_source leveldb 1.23 9a37f8a6174f09bd622bc723b55881dc541cd50747cbd08831c2a82d620f6d76
fetch_source snappy 1.2.2 90f74bc1fbf78a6c56b3c4a082a05103b3a56bb17bca1a27e052ea11723292dc
"$maco_cmake" -S "$maco_repo_dir/Tools/BrowserStorageReader" -B "$maco_build_dir/build" \
  -DMACO_LEVELDB_SOURCE="$maco_build_dir/leveldb-1.23" -DMACO_SNAPPY_SOURCE="$maco_build_dir/snappy-1.2.2" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DCMAKE_OSX_ARCHITECTURES="${MACO_ARCHS:-arm64;x86_64}"
"$maco_cmake" --build "$maco_build_dir/build" --parallel 2
mkdir -p "$maco_repo_dir/MacoAIUsageHelper/Resources"
cp "$maco_build_dir/build/BrowserStorageReader" "$maco_repo_dir/MacoAIUsageHelper/Resources/BrowserStorageReader"
{ cat "$maco_build_dir/leveldb-1.23/LICENSE"; printf '\n\nSnappy 1.2.2\n'; cat "$maco_build_dir/snappy-1.2.2/COPYING"; } > "$maco_repo_dir/MacoAIUsageHelper/Resources/BrowserStorageReader-LICENSES.txt"
