#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/review
./scripts/compile.sh -D CHECKS Sources/*.swift Tests/Review.swift Tests/ThemeReview.swift Tests/StateReview.swift -o .build/ui-review
./scripts/test-env.sh .build/ui-review "$PWD/.build/review"
