#!/usr/bin/env bash
# Send a burst of HTTPS requests and count the response codes.
# Usage: ./scripts/burst-test.sh [number_of_requests]
set -euo pipefail

N="${1:-50}"

for i in $(seq 1 "$N"); do
  curl -sk --max-time 5 -o /dev/null -w "%{http_code}\n" https://localhost
done | sort | uniq -c