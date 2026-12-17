#!/bin/bash
set -e
cd "$(dirname "$0")"
SRC=../itmo-mobdev-swift
OUT=$(mktemp -d "${TMPDIR:-/tmp}/agent.XXXXXXXX")
trap 'rm -rf "$OUT"' EXIT
swiftc -parse-as-library "$SRC/API.swift" "$SRC/Storage.swift" "$SRC/ChatModel.swift" main.swift -o "$OUT/tests"
"$OUT/tests"
plutil -lint "$SRC"/*.lproj/*.strings
