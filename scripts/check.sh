#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
shasum -a 256 --check --quiet Tests/fixtures.sha256
if [[ $(find Tests/Fixtures -type f | wc -l) -ne $(wc -l < Tests/fixtures.sha256) || -n $(find Tests/Fixtures -type l -print -quit) ]]; then
  echo "Unexpected file or link in test fixtures" >&2
  exit 1
fi
./scripts/compile.sh Sources/{Sampler,Quota,Activity,RateHistory,ProviderReadings,Preferences,Insights,UsageCache}.swift Tests/Check.swift Tests/ModelSamples.swift -o .build/check
./scripts/test-env.sh .build/check
