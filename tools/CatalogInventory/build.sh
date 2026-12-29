#!/usr/bin/env bash
# Compila o inventário do catálogo como um executável macOS, reaproveitando os
# mesmos motores de fonte do app. Uso: tools/CatalogInventory/build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/tools/CatalogInventory/.build"
mkdir -p "$OUT"
cd "$ROOT"

swiftc -O -swift-version 5 -o "$OUT/inventory" \
  tools/CatalogInventory/main.swift \
  Sources/Models/SourceModels.swift \
  Sources/Services/Providers/*.swift \
  Sources/Services/Providers/Engines/*.swift \
  Sources/Core/Networking/NetworkUsage.swift \
  Sources/Core/Networking/HTTPClient.swift \
  Sources/Core/Networking/NetworkSecurity.swift \
  Sources/Core/Settings/SourceSettings.swift \
  Sources/Core/Settings/Preferences.swift \
  Sources/Core/Catalog/Languages.swift \
  Sources/Core/Catalog/ContentFilter.swift \
  Sources/Core/Catalog/TitleConcepts.swift

echo "$OUT/inventory"
