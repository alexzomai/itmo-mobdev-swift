#!/bin/bash
set -e
cd "$(dirname "$0")"
SRC=../itmo-mobdev-swift
OUT=$(mktemp -d "${TMPDIR:-/tmp}/agent.XXXXXXXX")
trap 'rm -rf "$OUT"' EXIT
swiftc "$SRC/ContactsViewModel.swift" main.swift -o "$OUT/tests"
for lang in ru en; do
    cp "$SRC/$lang.lproj/Localizable.strings" "$OUT/"
    "$OUT/tests" "$lang"
done
