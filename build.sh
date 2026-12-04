#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")" && pwd)"
cd "$project_root"
compiler="${DAILYBUGLE_SWIFTC:-${MORNINGTEN_SWIFTC:-$(xcrun -f swiftc)}}"
sdk_path="${DAILYBUGLE_SDK:-${MORNINGTEN_SDK:-$(xcrun --sdk macosx --show-sdk-path)}}"
lipo_tool="${DAILYBUGLE_LIPO:-${MORNINGTEN_LIPO:-$(xcrun -f lipo)}}"
mkdir -p build dist
common=(-swift-version 5 -parse-as-library -sdk "$sdk_path" -module-cache-path "$project_root/build/module-cache")
core=(Sources/Models.swift Sources/Language.swift Sources/Feeds.swift Sources/Discovery.swift Sources/Verification.swift)
frameworks=(-framework AppKit -framework SwiftUI -framework UserNotifications -framework ServiceManagement -framework Translation -framework PDFKit -framework NaturalLanguage)

echo "==> Core checks"
"$compiler" "${common[@]}" "${core[@]}" Tests/SelfTests.swift -framework PDFKit -framework NaturalLanguage -o build/DailyNewsBugleTests
build/DailyNewsBugleTests Resources/feeds.json

echo "==> Interface checks"
"$compiler" "${common[@]}" -D DAILYBUGLE_INTERFACE_CHECKS "${core[@]}" Sources/Store.swift Sources/App.swift Tests/InterfaceChecks.swift "${frameworks[@]}" -o build/DailyNewsBugleInterfaceChecks
build/DailyNewsBugleInterfaceChecks Resources/feeds.json

echo "==> Universal app"
app_bundle="dist/Daily News Bugle.app"
rm -rf "$app_bundle"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"
for architecture in arm64 x86_64; do
  mkdir -p "build/$architecture"
  "$compiler" "${common[@]}" -O -whole-module-optimization -target "$architecture-apple-macos15.0" \
    "${core[@]}" Sources/Store.swift Sources/App.swift "${frameworks[@]}" \
    -o "build/$architecture/DailyNewsBugle"
done
"$lipo_tool" -create build/arm64/DailyNewsBugle build/x86_64/DailyNewsBugle -output "$app_bundle/Contents/MacOS/DailyNewsBugle"
cp Resources/Info.plist "$app_bundle/Contents/Info.plist"
cp Resources/feeds.json Resources/AppIcon.icns "$app_bundle/Contents/Resources/"
source_bundle="$app_bundle/Contents/Resources/Source"
mkdir -p "$source_bundle"
cp -R Sources Resources Tests build.sh README.md "$source_bundle/"
chmod 755 "$app_bundle/Contents/MacOS/DailyNewsBugle"
codesign --force --deep --sign - "$app_bundle"
codesign --verify --deep --strict "$app_bundle"
ditto -c -k --norsrc --noextattr --keepParent "$app_bundle" "dist/Daily News Bugle.app.zip"
(cd dist && shasum -a 256 "Daily News Bugle.app.zip" > SHA256SUMS)
echo "==> Done: $project_root/$app_bundle"
