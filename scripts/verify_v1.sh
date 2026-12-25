#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/audit_v1_source.py
scripts/build.sh unit
scripts/build.sh test
if [[ -x /opt/homebrew/bin/qpdf && -x /opt/homebrew/bin/pdftoppm && -x /opt/homebrew/bin/pdftotext ]]; then
    scripts/check-removals.sh
fi
scripts/build.sh build
if [[ -n "${PDF_TEST_FILE:-}" ]]; then
    scripts/test-launch.sh "$PDF_TEST_FILE"
fi
