#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p dist .build/test-tmp .build/test-home .build/test-cache
export TMPDIR="$PWD/.build/test-tmp/"
export CFFIXED_USER_HOME="$PWD/.build/test-home"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/test-cache"
swift test --disable-sandbox --scratch-path .build/tests --cache-path .build/test-cache --jobs 4 "$@"
