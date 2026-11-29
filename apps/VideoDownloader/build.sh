#!/usr/bin/env bash
# Wrapper build cho VideoDownloader
cd "$(dirname "$0")"
exec ../../toolkit/build_app.sh . "$@"
