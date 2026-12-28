#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
export PROJECT_DIR
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
OPENCODE_WEB_DIR="${OPENCODE_WEB_DIR:?OPENCODE_WEB_DIR must point to the worker metadata directory}"
export OPENCODE_WEB_DIR PORT

run_timed() {
  /usr/bin/time -p "$@"
}

# This static project has no runtime dependencies; install only when package.json declares any.
if [[ -f package.json ]] && run_timed node -e 'const p=require("./package.json"); process.exit(Object.keys({...p.dependencies,...p.devDependencies}).length ? 0 : 1)'; then
  if [[ -f package-lock.json ]]; then
    run_timed npm ci --no-audit --no-fund
  else
    run_timed npm install --no-audit --no-fund
  fi
fi

# Build the deployable static directory from the single-page source.
run_timed mkdir -p "$PROJECT_DIR/dist" "$OPENCODE_WEB_DIR"
run_timed cp "$PROJECT_DIR/index.html" "$PROJECT_DIR/dist/index.html"
run_timed node -e 'const fs=require("node:fs"); const path=require("node:path"); fs.writeFileSync(path.join(process.env.OPENCODE_WEB_DIR,"deployment-output.json"), JSON.stringify({project:process.env.PROJECT_DIR,directory:path.resolve("dist")}))'

# Keep the server in the foreground for the controller's tmux lifecycle.
exec /usr/bin/time -p python3 -m http.server "$PORT" --bind 0.0.0.0 --directory "$PROJECT_DIR/dist"
