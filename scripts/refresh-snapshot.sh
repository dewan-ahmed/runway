#!/usr/bin/env bash
set -euo pipefail

# Atomically refreshes the local Runway snapshot read by RunwayMenuBar.
# Holds no vendor credentials; reads only local usage exports.

RUNWAY_BIN="${RUNWAY_BIN:-runway}"
OUT_PATH="${RUNWAY_SNAPSHOT_PATH:-$HOME/.config/runway/snapshot.json}"
TTL_MINUTES="${RUNWAY_TTL_MINUTES:-60}"

if [[ -n "${RUNWAY_POLICY:-}" ]]; then
  exec "$RUNWAY_BIN" snapshot \
    --out "$OUT_PATH" \
    --policy "$RUNWAY_POLICY" \
    --source "${RUNWAY_SOURCE:?set RUNWAY_SOURCE}" \
    --file "${RUNWAY_FILE:?set RUNWAY_FILE}" \
    --ttl-minutes "$TTL_MINUTES"
else
  exec "$RUNWAY_BIN" snapshot \
    --out "$OUT_PATH" \
    --source "${RUNWAY_SOURCE:?set RUNWAY_SOURCE}" \
    --file "${RUNWAY_FILE:?set RUNWAY_FILE}" \
    --budget "${RUNWAY_BUDGET:?set RUNWAY_BUDGET}" \
    --period-start "${RUNWAY_PERIOD_START:?set RUNWAY_PERIOD_START}" \
    --period-end "${RUNWAY_PERIOD_END:?set RUNWAY_PERIOD_END}" \
    --ttl-minutes "$TTL_MINUTES"
fi
