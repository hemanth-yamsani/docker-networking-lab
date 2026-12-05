#!/usr/bin/env bash
# Local practice lab: recreates the SadServers "Los Algodones" scenario
# (app container cannot reach Redis) plus a few extra broken variants.
# Uses the original Dockerfile, app.py and container settings from the scenario.
# Needs: Docker and internet access (pulls python + redis images, pip install redis).
#
# Usage:
#   ./algodones-lab.sh scenario <name>   build + start a broken setup
#   ./algodones-lab.sh check             run the same test the SadServers check used
#   ./algodones-lab.sh reset             remove lab containers and networks
#
# Scenarios:
#   default   both on default bridge, REDIS_HOST=redis   (the original problem)
#   typo      user-defined network, but REDIS_HOST=redis-server
#   split     app and redis on two different user-defined networks
#   port      same network, but REDIS_PORT=6380 (Redis listens on 6379)
#   stopped   everything correct, but the redis container is stopped
#
# The page is on http://127.0.0.1:8080 (override with HOST_PORT=9090).

set -u
DIR="$(cd "$(dirname "$0")" && pwd)/algodones-lab"
HOST_PORT="${HOST_PORT:-8080}"
IMG="algodones-app:1.0"

write_files() {
  mkdir -p "$DIR"
  cat > "$DIR/app.py" <<'EOF'
#!/usr/bin/env python3
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

import redis

REDIS_HOST = os.environ.get("REDIS_HOST", "redis")
REDIS_PORT = int(os.environ.get("REDIS_PORT", "6379"))


def redis_ok():
    try:
        client = redis.Redis(
            host=REDIS_HOST,
            port=REDIS_PORT,
            socket_connect_timeout=1,
            socket_timeout=1,
        )
        return bool(client.ping())
    except Exception:
        return False


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ("/", "/health"):
            self.send_response(404)
            self.end_headers()
            return

        ok = redis_ok()
        body = b"OK" if ok else b"Error: cannot connect to Redis"
        self.send_response(200 if ok else 503)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        return


if __name__ == "__main__":
    HTTPServer(("0.0.0.0", 80), Handler).serve_forever()
EOF
  cat > "$DIR/Dockerfile" <<'EOF'
FROM python:3.12.8-alpine3.21
ARG PIP_OPTS=""
RUN pip install --no-cache-dir $PIP_OPTS redis==5.2.1
COPY app.py /app/app.py
WORKDIR /app
EXPOSE 80
CMD ["python", "/app/app.py"]
EOF
}

build() {
  write_files
  docker build --build-arg PIP_OPTS="${PIP_OPTS:-}" -t "$IMG" "$DIR"
}

reset() {
  docker rm -f app redis >/dev/null 2>&1
  docker network rm lab_net lab_net_a lab_net_b >/dev/null 2>&1
  echo "lab reset"
}

# run_redis [extra docker args]   /   run_app [extra docker args]
run_redis() {
  docker run -d --name redis --restart always "$@" redis:7.4.2-alpine
}

run_app() {
  docker run -d --name app --restart always -p "${HOST_PORT}:80" "$@" "$IMG"
}

check() {
  local code body
  body="$(curl -s --max-time 5 "http://127.0.0.1:${HOST_PORT}/")"
  code="$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${HOST_PORT}/")"
  echo "curl : ${body}  (HTTP ${code})"
  echo "check: $(docker exec app python -c 'import redis; print("PONG" if redis.Redis(host="redis", socket_connect_timeout=1).ping() else "FAIL")' 2>/dev/null | tr -d '\r\n')"
}

scenario() {
  reset
  build || exit 1
  case "${1:-}" in
    default)
      run_redis
      run_app -e REDIS_HOST=redis -e REDIS_PORT=6379
      ;;
    typo)
      docker network create lab_net
      run_redis --network lab_net
      run_app --network lab_net -e REDIS_HOST=redis-server -e REDIS_PORT=6379
      ;;
    split)
      docker network create lab_net_a
      docker network create lab_net_b
      run_redis --network lab_net_b
      run_app --network lab_net_a -e REDIS_HOST=redis -e REDIS_PORT=6379
      ;;
    port)
      docker network create lab_net
      run_redis --network lab_net
      run_app --network lab_net -e REDIS_HOST=redis -e REDIS_PORT=6380
      ;;
    stopped)
      docker network create lab_net
      run_redis --network lab_net
      run_app --network lab_net -e REDIS_HOST=redis -e REDIS_PORT=6379
      sleep 2
      docker update --restart no redis >/dev/null
      docker stop redis
      ;;
    *)
      echo "unknown scenario. choose: default | typo | split | port | stopped"
      exit 1
      ;;
  esac
  sleep 2
  echo
  echo "Scenario '${1}' is up. Page: http://127.0.0.1:${HOST_PORT}/"
  check
}

case "${1:-}" in
  scenario) scenario "${2:-}" ;;
  check)    check ;;
  reset)    reset ;;
  *)        sed -n '2,22p' "$0" ;;
esac
