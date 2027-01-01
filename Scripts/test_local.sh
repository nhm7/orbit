#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

echo "==> 1. Checking shell script syntax"
for script in Scripts/*.sh; do
  bash -n "${script}"
  echo "    OK: ${script}"
done
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck Scripts/*.sh
  echo "    OK: shellcheck passed"
fi

echo "==> 2. Validating Info.plist & platform constraints"
python3 - <<'EOF'
import pathlib, plistlib, re
data = plistlib.loads(pathlib.Path("Resources/Info.plist").read_bytes())
required = [
    "CFBundleIdentifier", "CFBundleExecutable", "CFBundleShortVersionString",
    "CFBundleVersion", "CFBundlePackageType", "CFBundleIconFile", "LSMinimumSystemVersion"
]
missing = [k for k in required if not data.get(k)]
if missing:
    raise SystemExit(f"Missing required Info.plist keys: {missing}")
if data["CFBundlePackageType"] != "APPL":
    raise SystemExit(f"Info.plist CFBundlePackageType must be APPL, got {data['CFBundlePackageType']}")
if data["CFBundleExecutable"] != "Orbit":
    raise SystemExit(f"Info.plist CFBundleExecutable must be Orbit, got {data['CFBundleExecutable']}")
if data["CFBundleIconFile"] != "AppIcon":
    raise SystemExit(f"Info.plist CFBundleIconFile must be AppIcon, got {data['CFBundleIconFile']}")
min_ver = str(data["LSMinimumSystemVersion"])
if not re.fullmatch(r"26\.\d+(?:\.\d+)?", min_ver):
    raise SystemExit(f"Info.plist LSMinimumSystemVersion must target macOS 26+, got {min_ver}")
if data.get("LSUIElement") is not True:
    raise SystemExit(f"Info.plist LSUIElement must be true, got {data.get('LSUIElement')}")
if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", str(data["CFBundleIdentifier"])):
    raise SystemExit(f"Info.plist CFBundleIdentifier must be reverse-DNS, got {data['CFBundleIdentifier']}")
if not re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", str(data["CFBundleShortVersionString"])):
    raise SystemExit(f"Info.plist CFBundleShortVersionString must be semver, got {data['CFBundleShortVersionString']}")
if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", str(data["CFBundleVersion"])):
    raise SystemExit(f"Info.plist CFBundleVersion must match build_app.sh numeric format, got {data['CFBundleVersion']}")

pkg_lines = [line.split("//", 1)[0] for line in pathlib.Path("Package.swift").read_text(encoding="utf-8").splitlines()]
pkg_code = "\n".join(pkg_lines)
if ".macOS(.v26)" not in pkg_code:
    raise SystemExit("Package.swift must target .macOS(.v26)")
if not re.search(r'(?ms)#if\s+os\(macOS\).*?\.executableTarget\(\s*name:\s*"Orbit".*?#endif', pkg_code):
    raise SystemExit("Package.swift must guard the Orbit executable target with #if os(macOS)")

cask_lines = [line.split("#", 1)[0] if not line.lstrip().startswith("url ") else line for line in pathlib.Path("Casks/orbit.rb").read_text(encoding="utf-8").splitlines()]
cask_code = "\n".join(cask_lines)
if "depends_on arch: :arm64" not in cask_code or "depends_on macos: :tahoe" not in cask_code:
    raise SystemExit("Casks/orbit.rb must declare depends_on arch: :arm64 and depends_on macos: :tahoe")
if not re.search(r'(?m)^\s*version\s+"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"', cask_code):
    raise SystemExit("Casks/orbit.rb must declare a valid semver version")
if not re.search(r'(?m)^\s*sha256\s+"[0-9a-f]{64}"', cask_code):
    raise SystemExit("Casks/orbit.rb must declare a 64-char lowercase hex sha256")
if "Orbit-#{version}-arm64-macos.zip" not in cask_code:
    raise SystemExit("Casks/orbit.rb url must reference Orbit-#{version}-arm64-macos.zip")

print(f"    OK: {data['CFBundleIdentifier']} v{data['CFBundleShortVersionString']} (macOS {min_ver}+, arm64, :tahoe)")
EOF

echo "==> 3. Validating Asset Catalog JSON manifests"
python3 - <<'EOF'
import json, pathlib, struct
appicon_manifest = pathlib.Path("Sources/Orbit/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json")
if not appicon_manifest.is_file():
    raise SystemExit(f"Missing AppIcon manifest: {appicon_manifest}")
for manifest in sorted(pathlib.Path("Sources/Orbit/Resources/Assets.xcassets").rglob("Contents.json")):
    obj = json.loads(manifest.read_text(encoding="utf-8"))
    if "info" not in obj:
        raise SystemExit(f"Invalid asset manifest (missing 'info'): {manifest}")
    print(f"    OK: {manifest}")
    if "images" in obj:
        checked = 0
        for img in obj["images"]:
            filename = img.get("filename")
            if not filename:
                continue
            rel = pathlib.PurePosixPath(filename)
            if rel.is_absolute() or ".." in rel.parts:
                raise SystemExit(f"Unsafe asset filename '{filename}' in {manifest}")
            path = manifest.parent / filename
            if not path.is_file():
                raise SystemExit(f"Missing referenced icon file: {path}")
            raw = path.read_bytes()
            if raw[:8] != b"\x89PNG\r\n\x1a\n" or len(raw) < 24 or raw[12:16] != b"IHDR":
                raise SystemExit(f"Invalid PNG header in icon file: {path}")
            w, h = struct.unpack(">II", raw[16:24])
            size_str = img.get("size", "")
            scale_str = img.get("scale", "1x")
            if "x" in size_str and scale_str.endswith("x"):
                bw, bh = (int(float(v)) for v in size_str.split("x", 1))
                scale = int(scale_str[:-1])
                if (w, h) != (bw * scale, bh * scale):
                    raise SystemExit(f"Icon dimension mismatch for {path}: expected {bw * scale}x{bh * scale}, got {w}x{h}")
            checked += 1
        if manifest.parent.name == "AppIcon.appiconset" and checked == 0:
            raise SystemExit(f"AppIcon.appiconset must reference at least one PNG file: {manifest}")
        print(f"    OK: all {checked} referenced icon files present and valid")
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
  ruby -ryaml -e 'files = Dir[".github/workflows/*.{yml,yaml}"].sort; raise "No workflows found" if files.empty?; files.each { |f| d = YAML.safe_load(File.read(f)); has_on = d.is_a?(Hash) && (d.key?("on") || d.key?(true)); raise "Invalid #{f}" unless has_on && d["jobs"].is_a?(Hash) && !d["jobs"].empty?; puts "    OK: #{f}" }'
elif python3 -c "import yaml" >/dev/null 2>&1; then
  python3 - <<'EOF'
import pathlib, yaml
files = sorted(list(pathlib.Path(".github/workflows").glob("*.yml")) + list(pathlib.Path(".github/workflows").glob("*.yaml")))
if not files:
    raise SystemExit("No workflows found")
for wf in files:
    data = yaml.safe_load(wf.read_text(encoding="utf-8"))
    has_on = isinstance(data, dict) and ("on" in data or True in data)
    assert has_on and isinstance(data.get("jobs"), dict) and len(data["jobs"]) > 0, f"Invalid workflow: {wf}"
    print(f"    OK: {wf}")
EOF
else
  echo "    SKIP: neither ruby nor PyYAML installed"
fi

echo "==> 6. Static Swift hygiene checks"
python3 - <<'EOF'
import pathlib, re, sys

IMPORT_RE = re.compile(
    r'^\s*(?:@[A-Za-z_][A-Za-z0-9_]*\s+)*'
    r'(?:(?:public|package|internal|fileprivate|private)\s+)?'
    r'import\s+'
    r'(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?'
    r'([A-Za-z_][A-Za-z0-9_]*)'
)

def scan_swift(src: str, path: pathlib.Path) -> int:
    errors = 0
    if re.search(r'^(<<<<<<<|=======|>>>>>>>)(\s|$)', src, re.M):
        print(f"    ERROR: Unresolved git conflict marker in {path}")
        errors += 1

    # State-machine lexer checking ordered {}, (), [] balance across raw/multiline strings,
    # nested block comments, and \(...) interpolations, while building comment/string-stripped code.
    stack = []
    interp_stack = []
    stripped_chars = []
    n = len(src)
    i = 0
    line = 1

    def scan_string_body(start_i: int, start_line: int, hashes: int, is_multi: bool, is_continuation: bool):
        nonlocal errors
        cur = start_i
        cur_line = start_line
        close_quote = '"""' if is_multi else '"'
        close_seq = close_quote + ('#' * hashes)
        esc_seq = '\\' + ('#' * hashes)
        while cur < n:
            if src[cur] == '\n':
                cur_line += 1
                stripped_chars.append('\n')
                cur += 1
                continue
            if src.startswith(esc_seq, cur):
                k = cur + len(esc_seq)
                if k < n and src[k] == '(':
                    interp_stack.append((hashes, is_multi, len(stack)))
                    stack.append(('(', cur_line))
                    return k + 1, cur_line, True
                if k < n and src[k] == '\n':
                    cur_line += 1
                    stripped_chars.append('\n')
                cur = k + 1
                continue
            if src.startswith(close_seq, cur):
                return cur + len(close_seq), cur_line, True
            cur += 1
        kind = "interpolated string" if is_continuation else "string literal"
        print(f"    ERROR: Unterminated {kind} near line {cur_line} in {path}")
        errors += 1
        return cur, cur_line, False

    while i < n:
        ch = src[i]
        if ch == '\n':
            line += 1
            stripped_chars.append('\n')
            i += 1
            continue
        if ch == '/' and i + 1 < n and src[i + 1] == '/':
            while i < n and src[i] != '\n':
                i += 1
            continue
        if ch == '/' and i + 1 < n and src[i + 1] == '*':
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src[i] == '\n':
                    line += 1
                    stripped_chars.append('\n')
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
        if ch == '#' or ch == '"':
            hashes = 0
            j = i
            while j < n and src[j] == '#':
                hashes += 1
                j += 1
            if j < n and src[j] == '"':
                is_multi = (j + 2 < n and src[j:j + 3] == '"""')
                i, line, _ = scan_string_body(j + (3 if is_multi else 1), line, hashes, is_multi, False)
                continue
        if ch in '({[':
            stack.append((ch, line))
            stripped_chars.append(ch)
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
                    i, line, _ = scan_string_body(i + 1, line, hashes, is_multi, True)
                    continue
            stripped_chars.append(ch)
            i += 1
            continue
        stripped_chars.append(ch)
        i += 1

    if stack:
        top, lno = stack[-1]
        print(f"    ERROR: Unclosed '{top}' opened at line {lno} in {path}")
        errors += 1

    stripped_src = "".join(stripped_chars)

    # Pure-Foundation allowlist guard for cross-platform OrbitCore and OrbitCoreTests (handles modifiers, decl kinds, and `;`)
    if path.parts[:2] in {("Sources", "OrbitCore"), ("Tests", "OrbitCoreTests")}:
        allowed_modules = {"Foundation"} if path.parts[:2] == ("Sources", "OrbitCore") else {"Foundation", "XCTest", "OrbitCore"}
        for raw_line in stripped_src.splitlines():
            for stmt in raw_line.split(";"):
                m = IMPORT_RE.match(stmt)
                if m and m.group(1) not in allowed_modules:
                    print(f"    ERROR: {path.parts[0]}/{path.parts[1]} must stay cross-platform; found import {m.group(1)} in {path}")
                    errors += 1

    if_depth = 0
    for lineno, raw_line in enumerate(stripped_src.splitlines(), 1):
        stripped = raw_line.strip()
        if re.match(r'^#if\b', stripped):
            if_depth += 1
        elif re.match(r'^#(?:else|elseif)\b', stripped):
            if if_depth == 0:
                print(f"    ERROR: Unmatched directive '{stripped.split()[0]}' at line {lineno} in {path}")
                errors += 1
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
for p in sorted(list(pathlib.Path("Sources").rglob("*.swift")) + list(pathlib.Path("Tests").rglob("*.swift")) + [pathlib.Path("Package.swift")]):
    bad += scan_swift(p.read_text(encoding="utf-8"), p)
if bad:
    sys.exit(1)
print("    OK: Swift files balanced and clean")
EOF

echo "==> 7. Running Swift unit tests"
if [[ "${SKIP_SWIFT_TEST:-0}" == "1" ]]; then
  echo "    SKIP: SKIP_SWIFT_TEST=1"
elif command -v swift >/dev/null 2>&1; then
  swift test
  if [[ "$(uname -s)" == "Darwin" && "${SKIP_SWIFT_BUILD:-0}" != "1" ]]; then
    echo "==> 8. Building Orbit executable (debug)"
    swift build
  fi
else
  echo "    SKIP: swift toolchain not installed in this environment (CI runs swift test on macos-26)"
fi

echo "==> All available local checks passed!"
