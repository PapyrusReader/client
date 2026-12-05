#!/usr/bin/env bash

set -euo pipefail

workspace_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
client_dir="${workspace_root}/app"
server_dir="${workspace_root}/server"

required_commands=(git docker uv openssl)

for command_name in "${required_commands[@]}"; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Missing required command: ${command_name}"
    exit 1
  fi
done

if ! docker compose version >/dev/null 2>&1; then
  echo "Docker Compose is required but 'docker compose' is unavailable."
  exit 1
fi

echo "Preparing project Flutter SDK..."
"${workspace_root}/tools/papyrus" sdk

echo "Preparing client..."
if [[ ! -f "${client_dir}/.dart_defines" ]]; then
  cp "${client_dir}/.dart_defines.example" "${client_dir}/.dart_defines"
  echo "Created app/.dart_defines from the example."
fi

(
  cd "${client_dir}"
  "${workspace_root}/tools/flutter" pub get --enforce-lockfile
)

echo "Preparing server..."
(
  cd "${server_dir}"
  uv sync --locked --extra dev
  ./scripts/bootstrap_local.sh --setup-only
)

echo
echo "Papyrus workspace setup complete."
echo "Start the Storage, Back-end, and Client VS Code tasks independently."
