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
  ruby -ryaml -e 'Dir[".github/workflows/*.{yml,yaml}"].sort.each { |f| d = YAML.load_file(f); raise "Invalid #{f}" unless d.is_a?(Hash) && d["jobs"]; puts "    OK: #{f}" }'
elif python3 -c "import yaml" >/dev/null 2>&1; then
  python3 - <<'EOF'
import pathlib, yaml
files = sorted(list(pathlib.Path(".github/workflows").glob("*.yml")) + list(pathlib.Path(".github/workflows").glob("*.yaml")))
for wf in files:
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

def scan_swift(src: str, path: pathlib.Path) -> int:
    errors = 0
    if re.search(r'^(<<<<<<<|=======|>>>>>>>)(\s|$)', src, re.M):
        print(f"    ERROR: Unresolved git conflict marker in {path}")
        errors += 1

    # Pure-Foundation guard for cross-platform OrbitCore
    if "Sources/OrbitCore" in path.as_posix():
        forbidden = {"AppKit", "SwiftUI", "IOKit", "Darwin", "CoreServices", "Security", "UserNotifications", "ServiceManagement", "Network", "CryptoKit"}
        for m in re.finditer(r'(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)', src):
            if m.group(1) in forbidden:
                print(f"    ERROR: OrbitCore must stay pure Foundation; found import {m.group(1)} in {path}")
                errors += 1

    # State-machine lexer checking ordered {}, (), [] balance across raw/multiline strings, nested block comments, and \(...) interpolations
    stack = []
    # Interpolation frames track (raw_hashes, is_multiline, paren_depth_when_entered)
    interp_stack = []
    n = len(src)
    i = 0
    line = 1
    while i < n:
        ch = src[i]
        if ch == '\n':
            line += 1
            i += 1
            continue
        # Line comment
        if ch == '/' and i + 1 < n and src[i + 1] == '/':
            while i < n and src[i] != '\n':
                i += 1
            continue
        # Nested block comment
        if ch == '/' and i + 1 < n and src[i + 1] == '*':
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src[i] == '\n':
                    line += 1
                if src[i] == '/' and i + 1 < n and src[i + 1] == '*':
                    depth += 1
                    i += 2
                elif src[i] == '*' and i + 1 < n and src[i + 1] == '/':
                    depth -= 1
                    i += 2
                else:
                    i += 1
            if depth != 0:
                print(f"    ERROR: Unterminated block comment in {path}")
                errors += 1
            continue
        # Raw or normal string literal
        if ch == '#' or ch == '"':
            hashes = 0
            j = i
            while j < n and src[j] == '#':
                hashes += 1
                j += 1
            if j < n and src[j] == '"':
                is_multi = (j + 2 < n and src[j:j + 3] == '"""')
                i = j + (3 if is_multi else 1)
                close_quote = '"""' if is_multi else '"'
                close_seq = close_quote + ('#' * hashes)
                esc_seq = '\\' + ('#' * hashes)
                closed = False
                while i < n:
                    if src[i] == '\n':
                        line += 1
                    if src.startswith(esc_seq, i):
                        k = i + len(esc_seq)
                        if k < n and src[k] == '(':
                            interp_stack.append((hashes, is_multi, len(stack)))
                            stack.append(('(', line))
                            i = k + 1
                            closed = True
                            break
                        i = k + 1
                        continue
                    if src.startswith(close_seq, i):
                        i += len(close_seq)
                        closed = True
                        break
                    i += 1
                if not closed:
                    print(f"    ERROR: Unterminated string literal near line {line} in {path}")
                    errors += 1
                continue
        if ch in '({[':
            stack.append((ch, line))
            i += 1
            continue
        if ch in ')}]':
            expected = {')': '(', '}': '{', ']': '['}[ch]
            if not stack or stack[-1][0] != expected:
                print(f"    ERROR: Unmatched '{ch}' at line {line} in {path}")
                errors += 1
            else:
                stack.pop()
                if ch == ')' and interp_stack and len(stack) == interp_stack[-1][2]:
                    hashes, is_multi, _ = interp_stack.pop()
                    close_quote = '"""' if is_multi else '"'
                    close_seq = close_quote + ('#' * hashes)
                    esc_seq = '\\' + ('#' * hashes)
                    i += 1
                    closed = False
                    while i < n:
                        if src[i] == '\n':
                            line += 1
                        if src.startswith(esc_seq, i):
                            k = i + len(esc_seq)
                            if k < n and src[k] == '(':
                                interp_stack.append((hashes, is_multi, len(stack)))
                                stack.append(('(', line))
                                i = k + 1
                                closed = True
                                break
                            i = k + 1
                            continue
                        if src.startswith(close_seq, i):
                            i += len(close_seq)
                            closed = True
                            break
                        i += 1
                    if not closed:
                        print(f"    ERROR: Unterminated interpolated string near line {line} in {path}")
                        errors += 1
                    continue
            i += 1
            continue
        i += 1

    if stack:
        top, lno = stack[-1]
        print(f"    ERROR: Unclosed '{top}' opened at line {lno} in {path}")
        errors += 1

    if_depth = 0
    for lineno, raw_line in enumerate(src.splitlines(), 1):
        stripped = raw_line.strip()
        if re.match(r'^#if\b', stripped):
            if_depth += 1
        elif re.match(r'^#endif\b', stripped):
            if_depth -= 1
            if if_depth < 0:
                print(f"    ERROR: Unmatched #endif at line {lineno} in {path}")
                errors += 1
                if_depth = 0
    if if_depth != 0:
        print(f"    ERROR: Unclosed #if directive in {path}")
        errors += 1
    return errors

bad = 0
for p in sorted(list(pathlib.Path("Sources").rglob("*.swift")) + list(pathlib.Path("Tests").rglob("*.swift"))):
    bad += scan_swift(p.read_text(encoding="utf-8"), p)
if bad:
    sys.exit(bad)
print("    OK: Swift files balanced and clean")
EOF

echo "==> 7. Running Swift unit tests"
if [[ "${SKIP_SWIFT_TEST:-0}" == "1" ]]; then
  echo "    SKIP: SKIP_SWIFT_TEST=1"
elif command -v swift >/dev/null 2>&1; then
  swift test
else
  echo "    SKIP: swift toolchain not installed in this environment (CI runs swift test on macos-26)"
fi

echo "==> All available local checks passed!"
