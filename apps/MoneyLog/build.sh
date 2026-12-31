#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
exec ../../toolkit/build_app.sh . "$@"
