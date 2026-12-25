#!/bin/bash
# Compile once. Run each sample in a fresh process to reset PDFKit's caches.
set -euo pipefail
cd "$(dirname "$0")/.."
export PDFX_APP_TESTS=1
first=1
for fixture in dense light; do
    export PDFX_FLIP_BENCHMARK="$fixture"
    for trial in 1 2 3; do
        for mode in off on; do
            echo "RUN $fixture $mode trial $trial"
            unset PDFX_DISABLE_PREFETCH
            if [[ $mode == off ]]; then export PDFX_DISABLE_PREFETCH=1; fi
            if (( first )); then
                scripts/build.sh test
                first=0
            else
                .build/native/AppTests
            fi
        done
    done
done
