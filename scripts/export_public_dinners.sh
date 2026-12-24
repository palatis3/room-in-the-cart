#!/bin/bash
# Export only the original meal catalog. The web deployment does not include
# native source files, household records, or a Swift toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."
work=".build/public-dinner-export"
mkdir -p "$work/Sources"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "ExportPublicDinners", platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../../ios/Packages/CoreDomain")],
    targets: [.executableTarget(name: "ExportPublicDinners", dependencies: ["CoreDomain"], path: "Sources")])
SWIFT
cp ios/Features/Dinners/DinnerPatternCatalog.swift scripts/ExportPublicDinners.swift "$work/Sources/"
swift run --package-path "$work" -j 2 ExportPublicDinners "$PWD" "$@"
