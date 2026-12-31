#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

echo "==> 1. Checking shell script syntax"
for script in Scripts/*.sh; do
  bash -n "${script}"
  echo "    OK: ${script}"
done

echo "==> 2. Validating Info.plist & platform constraints"
python3 - <<'EOF'
import pathlib, plistlib
data = plistlib.loads(pathlib.Path("Resources/Info.plist").read_bytes())
required = ["CFBundleIdentifier", "CFBundleExecutable", "CFBundleShortVersionString", "LSMinimumSystemVersion"]
missing = [k for k in required if not data.get(k)]
if missing:
    raise SystemExit(f"Missing required Info.plist keys: {missing}")
min_ver = data["LSMinimumSystemVersion"]
pkg = pathlib.Path("Package.swift").read_text(encoding="utf-8")
cask = pathlib.Path("Casks/orbit.rb").read_text(encoding="utf-8")
if ".macOS(.v26)" not in pkg:
    raise SystemExit("Package.swift must target .macOS(.v26)")
if not min_ver.startswith("26."):
    raise SystemExit(f"Info.plist LSMinimumSystemVersion must target macOS 26+, got {min_ver}")
if "depends_on arch: :arm64" not in cask or "depends_on macos: :tahoe" not in cask:
    raise SystemExit("Casks/orbit.rb must declare depends_on arch: :arm64 and depends_on macos: :tahoe")
print(f"    OK: {data['CFBundleIdentifier']} v{data['CFBundleShortVersionString']} (macOS {min_ver}+, arm64, :tahoe)")
EOF

echo "==> 3. Validating Asset Catalog JSON manifests"
python3 - <<'EOF'
import json, pathlib
for manifest in sorted(pathlib.Path("Sources/Orbit/Resources/Assets.xcassets").rglob("Contents.json")):
    obj = json.loads(manifest.read_text())
    if "info" not in obj:
        raise SystemExit(f"Invalid asset manifest (missing 'info'): {manifest}")
    print(f"    OK: {manifest}")
    if "images" in obj:
        checked = 0
        for img in obj["images"]:
            filename = img.get("filename")
            if not filename:
                continue
            path = manifest.parent / filename
            if not path.is_file():
                raise SystemExit(f"Missing referenced icon file: {path}")
            checked += 1
        print(f"    OK: all {checked} referenced icon files present")
EOF

echo "==> 4. Validating Homebrew Cask syntax"
if command -v ruby >/dev/null 2>&1; then
  ruby -c Casks/orbit.rb >/dev/null
  echo "    OK: Casks/orbit.rb"
else
  echo "    SKIP: ruby not installed"
fi

echo "==> 5. Checking GitHub Actions workflow YAML"
if command -v ruby >/dev/null 2>&1; then
  ruby -ryaml -e 'Dir[".github/workflows/*.yml"].sort.each { |f| d = YAML.load_file(f); raise "Invalid #{f}" unless d.is_a?(Hash) && d["jobs"]; puts "    OK: #{f}" }'
elif python3 -c "import yaml" >/dev/null 2>&1; then
  python3 - <<'EOF'
import pathlib, yaml
for wf in sorted(pathlib.Path(".github/workflows").glob("*.yml")):
    data = yaml.safe_load(wf.read_text())
    assert isinstance(data, dict) and "jobs" in data, f"Invalid workflow: {wf}"
    print(f"    OK: {wf}")
EOF
else
  echo "    SKIP: neither ruby nor PyYAML installed"
fi

echo "==> 6. Static Swift hygiene checks"
python3 - <<'EOF'
import pathlib, re, sys
strip_re = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', re.S)
bad = 0
for p in sorted(list(pathlib.Path("Sources").rglob("*.swift")) + list(pathlib.Path("Tests").rglob("*.swift"))):
    code = strip_re.sub("", p.read_text())
    if code.count("{") != code.count("}"):
        print(f"    ERROR: Unbalanced braces in {p}")
        bad += 1
    if code.count("(") != code.count(")"):
        print(f"    ERROR: Unbalanced parentheses in {p}")
        bad += 1
if bad:
    sys.exit(bad)
print("    OK: Swift files balanced and clean")
EOF

echo "==> 7. Running Swift unit tests"
if command -v swift >/dev/null 2>&1; then
  swift test
else
  echo "    SKIP: swift toolchain not installed in this environment (CI runs swift test on macos-26)"
fi

echo "==> All available local checks passed!"
