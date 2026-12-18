#!/bin/bash
set -e
cd "$(dirname "$0")"
SRC=../itmo-mobdev-swift
OUT=$(mktemp -d "${TMPDIR:-/tmp}/agent.XXXXXXXX")
trap 'rm -rf "$OUT"' EXIT
swiftc -parse-as-library "$SRC"/{API,Storage,ChatModel,Sync,Outbox,ImageCache}.swift main.swift -o "$OUT/tests"
"$OUT/tests" "$OUT" seed
"$OUT/tests" "$OUT" verify
plutil -lint "$SRC"/*.lproj/*.strings
