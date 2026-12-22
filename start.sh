#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PORT="${PORT:-3000}"
OPENCODE_WEB_DIR="${OPENCODE_WEB_DIR:-${RUNNER_TEMP:-/tmp}/omgithub-web}"
DEPLOYMENT_FILE="$OPENCODE_WEB_DIR/deployment-output.json"

run() {
  /usr/bin/time -p "$@"
}

[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 0 && PORT < 65536 )) || { echo "Invalid PORT: $PORT" >&2; exit 1; }
run mkdir -p "$OPENCODE_WEB_DIR"
cd "$PROJECT_DIR"
export OPENCODE_WEB_DIR PORT

if [[ -f package.json ]]; then
  if [[ -f package-lock.json ]]; then
    run npm ci --no-audit --no-fund
  else
    run npm install --no-audit --no-fund
  fi
  if run node -e 'process.exit(require("./package.json").scripts?.build ? 0 : 1)' ; then
    run npm run build
  fi
  if [[ -f "$PROJECT_DIR/dist/index.html" ]]; then
    STATIC_DIR="$PROJECT_DIR/dist"
  elif [[ -f "$PROJECT_DIR/build/index.html" ]]; then
    STATIC_DIR="$PROJECT_DIR/build"
  elif [[ -f "$PROJECT_DIR/index.html" ]]; then
    STATIC_DIR="$PROJECT_DIR"
  else
    echo "Build completed but no index.html exists in dist/, build/, or project root." >&2
    exit 1
  fi
elif [[ -f "$PROJECT_DIR/index.html" ]]; then
  STATIC_DIR="$PROJECT_DIR"
else
  echo "No package.json build project or index.html found in $PROJECT_DIR; cannot serve an app." >&2
  exit 1
fi

STATIC_DIR="$(cd "$STATIC_DIR" && pwd -P)"
case "$STATIC_DIR/" in
  "$PROJECT_DIR/"*) ;;
  *) echo "Static output must remain inside PROJECT_DIR: $STATIC_DIR" >&2; exit 1 ;;
esac
run node - "$DEPLOYMENT_FILE" "$PROJECT_DIR" "$STATIC_DIR" <<'NODE'
const fs = require('node:fs')
const [file, project, directory] = process.argv.slice(2)
fs.mkdirSync(require('node:path').dirname(file), { recursive: true })
fs.writeFileSync(file, JSON.stringify({ project, directory }))
NODE

export STATIC_DIR PORT
run node --input-type=commonjs <<'NODE'
const fs = require('node:fs')
const path = require('node:path')
const http = require('node:http')
const root = path.resolve(process.env.STATIC_DIR)
const mime = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp', '.glb': 'model/gltf-binary', '.woff2': 'font/woff2' }
http.createServer((req, res) => {
  let pathname
  try { pathname = decodeURIComponent(new URL(req.url, 'http://localhost').pathname) } catch { res.writeHead(400).end('Bad request'); return }
  let file = path.resolve(root, `.${pathname}`)
  if (file !== root && !file.startsWith(root + path.sep)) { res.writeHead(403).end('Forbidden'); return }
  try {
    if (fs.statSync(file).isDirectory()) file = path.join(file, 'index.html')
    if (!fs.statSync(file).isFile()) throw new Error('Not a file')
    res.writeHead(200, { 'Content-Type': mime[path.extname(file).toLowerCase()] || 'application/octet-stream', 'Cache-Control': 'no-store' })
    fs.createReadStream(file).pipe(res)
  } catch { res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' }).end('Not found') }
}).listen(Number(process.env.PORT), '0.0.0.0', () => console.log(`Serving ${root} at http://0.0.0.0:${process.env.PORT}`))
NODE
