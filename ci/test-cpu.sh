#!/usr/bin/env bash
# test-cpu.sh IMAGE — smoke test of the CPU image: the tools answer, the
# Python environments import, the terminal comes up, the metrics beacon
# writes to the container log. No GPU, no network.
set -euo pipefail
img="${1:?usage: test-cpu.sh IMAGE}"
name="cpu-test-$$"
trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT

echo "-- tools and environments"
docker run --rm --network none --entrypoint bash "$img" -c '
  set -e
  claude --version
  codex --version
  opencode --version
  goose --version
  agy --version
  copilot --version | head -1
  pi --version
  omp --version
  muse --version
  gh --version | head -1
  duckdb --version
  test -x /home/jovyan/.npm-global/bin/mcp-server-filesystem
  # The MESA MCP servers are registered for the four CLIs above too, and
  # Copilot is told not to fetch a newer release of itself.
  python3 -c "
import json, sys
for path in sys.argv[1:]:
    servers = json.load(open(path))[\"mcpServers\"]
    assert sorted(servers) == [\"filesystem\", \"formation\", \"irods\", \"mesa\"], (path, sorted(servers))
" ~/.copilot/mcp-config.json ~/.pi/agent/mcp.json ~/.omp/agent/mcp.json ~/.config/muse/settings.json
  grep -q "checkUpdate: false" ~/.omp/agent/config.yml && grep -q "startupTimeoutMs: 10000" ~/.omp/agent/config.yml
  test "$COPILOT_AUTO_UPDATE" = false
  command -v mesa-mcp mesa-ducklake irods-mcp-server gocmd aws ttyd tini >/dev/null
  /opt/mesa/bin/python -c "from importlib.metadata import version as v; print(\"mesa-mcp\", v(\"mesa-mcp\"), \"mesa-ducklake\", v(\"mesa-ducklake\"))"
  /opt/conda/bin/python -c "import duckdb; print(\"duckdb\", duckdb.__version__)"
  /opt/conda/envs/geospatial/bin/python -c "from osgeo import gdal; import pdal, geopandas; print(\"gdal\", gdal.__version__)" 2>/dev/null
  test -z "$(find /home/jovyan -xdev ! -user jovyan -print -quit)"
'

echo "-- ttyd answers on 7681"
docker run -d --name "$name" -e IPLANT_USER=cputest -p 127.0.0.1::7681 "$img" >/dev/null
port=$(docker port "$name" 7681/tcp | head -1 | sed 's/.*://')
up=0
for _ in $(seq 60); do
  if [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/")" = 200 ]; then
    up=1
    break
  fi
  sleep 2
done
if [ "$up" != 1 ]; then
  docker logs "$name" 2>&1 | grep -v '^MESA_METRICS ' | tail -20 || true
  echo "FAIL $img: ttyd did not answer" >&2
  exit 1
fi

echo "-- metrics beacon writes to the container log"
# entry.sh starts /usr/local/bin/mesa-metrics.sh in the background before ttyd.
# The pipeline's status is not used (|| true): a non-empty match is "found", and
# a docker logs or grep failure reads as "no line yet" and is retried.
for _ in $(seq 15); do
  beacon=$(docker logs "$name" 2>&1 | grep '^MESA_METRICS v1 {' | tail -1) || true
  if [ -n "$beacon" ]; then
    echo "$beacon"
    echo "PASS $img"
    exit 0
  fi
  sleep 2
done
docker logs "$name" 2>&1 | tail -20
echo "FAIL $img: no MESA_METRICS v1 line in the container log within 30 s" >&2
exit 1
