#!/bin/bash
# Sonora DJ. Read-only simulator tests, synthetic inputs only.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p reports
xcrun simctl list devices available -j > reports/inventory.json
python3 - "$@" <<'PY' > reports/devices.txt
import json, re, sys
devices = json.load(open("reports/inventory.json"))["devices"]
def version(key):
    return tuple(map(int,re.findall(r"\d+",key.split(".")[-1])))
families = sys.argv[1:] or ["iPad", "iPhone"]
for family in families:
    if family not in ("iPhone", "iPad"):
        raise SystemExit("Unknown simulator family")
    for key in sorted(devices,key=version,reverse=True):
        if "iOS-" not in key or version(key) < (17,):
            continue
        group = [d for d in devices[key] if d["name"].startswith(family) and "Duo" not in d["name"]]
        if not group:
            continue
        def priority(d):
            name=d["name"]
            if family=="iPad":
                return ("Pro" not in name, "13-inch" not in name)
            return ("mini" not in name, "Max" in name, "Plus" in name)
        device=min(group,key=priority)
        print(family,device["udid"],key,device["name"])
        break
    else:
        raise SystemExit("No available " + family + " simulator")
PY
cat reports/devices.txt
products="$(mktemp -d)"
build_project() {
  xcodebuild -project SonoraDJ.xcodeproj -scheme SonoraDJ -derivedDataPath "$products" -configuration Debug "$@"
}
build_project -quiet -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build-for-testing
result=0
while read -r family id name; do
  echo "Testing $name / $id"
  xcrun simctl bootstatus "$id" -b </dev/null
  bundle="reports/$family.xcresult"
  if build_project -destination "platform=iOS Simulator,id=$id" \
    -parallel-testing-enabled NO -resultBundlePath "$bundle" \
    -only-testing:SonoraDJUITests/DJDragUITests/testManualDrop test-without-building \
    </dev/null 2>&1 | tee "reports/$family.log"; then
    echo "Completed $family"
  else
    result=1
  fi
  xcrun simctl shutdown "$id" </dev/null || true
  if grep -Fq "Publishing changes from within view updates" "reports/$family.log"; then
    echo "::error::SwiftUI state publication during a view update on $family"
    result=1
  fi
  if [[ -d "$bundle" ]]; then
    xcrun xcresulttool get test-results summary --path "$bundle" > "reports/$family.json" || result=1
    xcrun xcresulttool export attachments --path "$bundle" --output-path "reports/$family-images" || true
    python3 -c 'import json,sys; data=json.load(open(sys.argv[1])); sys.exit(0 if data.get("passedTests",0)==1 and not data.get("failedTests") else 1)' "reports/$family.json" || result=1
  else
    result=1
  fi
done < reports/devices.txt
exit "$result"
