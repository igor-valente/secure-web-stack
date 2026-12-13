#!/usr/bin/env bash
# Send a burst of HTTPS requests and count the response codes.
# Usage: ./scripts/burst-test.sh [number_of_requests] [url]
set -euo pipefail

N="${1:-50}"
URL="${2:-https://localhost}"

for i in $(seq 1 "$N"); do
  curl -sk --max-time 5 -o /dev/null -w "%{http_code}\n" "$URL" || true
done | sort | uniq -c