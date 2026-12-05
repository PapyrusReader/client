#!/usr/bin/env sh
set -eu

if [ ! -f .env ]; then
  cp .env.example .env
fi

exec uv run --locked python scripts/local_setup.py bootstrap "$@"
