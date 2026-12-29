#!/usr/bin/env bash
# Puts every string of the code into the string catalogs (Russian is the source language). Run it after texts have changed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
derived=$(mktemp -d)
trap 'rm -rf "$derived"' EXIT
cd "$root/ios"
xcodegen --quiet
xcodebuild -quiet build -scheme Kotcast -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
  ARCHS=arm64 SWIFT_EMIT_LOC_STRINGS=YES
sync() {
  local target=$1 catalog=$2 data=()
  while IFS= read -r file; do data+=(--stringsdata "$file"); done < <(find "$derived" -path "*/$target.build/*" -name '*.stringsdata')
  [[ ${#data[@]} -gt 0 ]] || { echo "no strings of $target" >&2; exit 1; }
  xcrun xcstringstool sync "$catalog" "${data[@]}"
}
sync Kotcast App/Resources/Localizable.xcstrings
sync DesignSystem Packages/DesignSystem/Sources/DesignSystem/Resources/Localizable.xcstrings
# Every string needs its English. Its Russian is written out too: English is the language of the app for those whose iPhone knows neither, and
# with a string missing in `ru.lproj` iOS might take that one. The compiler overlooks some literals (the last one of `a ? "…" : "…"`): those
# are in the catalog by hand (`"extractionState" : "manual"`).
python3 - App/Resources/Localizable.xcstrings Packages/DesignSystem/Sources/DesignSystem/Resources/Localizable.xcstrings <<'EOF'
import json, sys
missing = []
for path in sys.argv[1:]:
    with open(path) as file: catalog = json.load(file)
    for key, entry in catalog["strings"].items():
        if not key: continue
        texts = entry.setdefault("localizations", {})
        russian = texts.setdefault("ru", {"stringUnit": {"value": key}})["stringUnit"]
        texts["ru"]["stringUnit"] = {"state": "translated", "value": russian["value"]}
        if "en" not in texts: missing.append(f"no English in {path}: {key}")
        entry["localizations"] = dict(sorted(texts.items()))
    with open(path, "w") as file: json.dump(catalog, file, ensure_ascii=False, indent=2, separators=(",", " : "))
print("\n".join(missing), file=sys.stderr)
sys.exit(1 if missing else 0)
EOF
