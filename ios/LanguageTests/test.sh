#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
swiftc LanguageServices/LSPDocument.swift LanguageTests/Document.swift -o "$temp/document"
"$temp/document"
cc -Wall -Wextra -Werror -c Connections/SSH.c -o "$temp/ssh.o"
cc -Wall -Wextra -Werror -c LanguageTests/WorkerLifetime.c -o "$temp/lifetime.o"
swiftc -swift-version 5 -import-objc-header Connections/SSH.h LanguageServices/{RustAnalysis,LSPDocument}.swift \
    Connections/SSHTransport.swift LanguageTests/Integration.swift "$temp/ssh.o" "$temp/lifetime.o" \
    -Xlinker --wrap=ws_new -Xlinker --wrap=ws_free -lssh2 -o "$temp/analyzer"
python3 LanguageTests/server.py "$temp" "$temp/analyzer"
