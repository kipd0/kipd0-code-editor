#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
swiftc -warnings-as-errors GitHub/GitHubAPI.swift GitHub/GitHubActions.swift \
    GitHub/GitHubCollaboration.swift GitHubTests/Contract.swift -o "$temp/github-tests"
python3 GitHubTests/transport.py "$temp/github-tests"
