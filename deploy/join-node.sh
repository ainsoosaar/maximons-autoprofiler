#!/usr/bin/env bash
# Join this machine to a Maximons network in one command.
# Usage: ./join-node.sh <cluster-dir> [node-id]
# Steps: profile check -> benchmark -> heartbeat. Downloads nothing.
set -euo pipefail
CLUSTER_DIR="${1:?usage: join-node.sh <cluster-dir> [node-id]}"
NODE_ID="${2:-$(hostname)}"
cd "$(dirname "$0")/.."

if [ ! -f hardware_profile.json ]; then
  echo "No hardware_profile.json here."
  echo "Run the AutoProfiler probe first: https://aucto.is-best.net/4/"
  echo "Then place hardware_profile.json next to this repo and re-run."
  exit 1
fi

echo "Benchmarking node (smart-auto on 127.0.0.1:4000)..."
BENCH=$(python3 contour/scripts/bench_node.py 2>/dev/null \
  | python3 -c "import json,sys;print(json.load(sys.stdin)['tok_s'])" || echo "")
if [ -n "$BENCH" ]; then echo "Node speed: $BENCH tok/s"; else
  echo "Gateway not reachable yet; joining without benchmark."
fi

python3 contour/scripts/cluster.py --dir "$CLUSTER_DIR" heartbeat \
  --node "$NODE_ID" --profile hardware_profile.json \
  ${BENCH:+--bench "$BENCH"}
echo "Node $NODE_ID joined. Network status:"
python3 contour/scripts/cluster.py --dir "$CLUSTER_DIR" status
