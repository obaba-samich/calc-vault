#!/bin/bash
# Runs the given test suites one after another on the booted simulator ($UDID). Each one starts with a fresh app.
# Results go to shots/<suite>/.
folder="" face="" failed=""

# Puts photos in the Files app: a "Holiday" folder (2 photos, 1 more in "Beach"), or that folder as a zip plus loose photos.
files() {
  [ "$folder" = "$1" ] && return
  if [ -z "$folder" ]; then
    xcrun simctl launch "$UDID" com.apple.DocumentsApp && sleep 10
    xcrun simctl terminate "$UDID" com.apple.DocumentsApp
  fi
  folder=$1
  local group files icon
  group=$(xcrun simctl get_app_container "$UDID" com.apple.DocumentsApp groups | grep FileProvider.LocalStorage | cut -f2)
  files="$group/File Provider Storage"
  icon=$(find Sources -name "*.png" | head -1)
  mkdir -p "$files/Holiday/Beach"
  # A few extra bytes each, so they aren't exact copies.
  cp "$icon" "$files/Holiday/one.png"
  (cat "$icon"; echo 2) > "$files/Holiday/two.png"
  (cat "$icon"; echo 33) > "$files/Holiday/Beach/three.png"
  if [ "$1" = zip ]; then
    ditto -c -k --keepParent "$files/Holiday" "$files/Holiday.zip" && rm -r "$files/Holiday"
    local n=4 name
    for name in cp cat moved cat2 extra1 extra2; do (cat "$icon"; printf "%0${n}d" 0) > "$files/$name-.png"; n=$((n + 1)); done
    sips -Z 300 "$icon" --out "$files/sips-.png" > /dev/null
    sips -Z 200 "$icon" --out "$files/sips2-.png" > /dev/null
  fi
  find "$files"
}

# Sets up Face ID on the simulator and keeps showing it a matching face.
face() {
  [ -n "$face" ] && return
  face=1
  xcrun simctl spawn "$UDID" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
  xcrun simctl spawn "$UDID" notifyutil -p com.apple.BiometricKit.enrollmentChanged
  while true; do xcrun simctl spawn "$UDID" notifyutil -p com.apple.BiometricKit_Sim.pearl.match; sleep 2; done > /dev/null 2>&1 &
}

xcrun simctl bootstatus "$UDID" -b > /dev/null
for suite in "$@"; do
  echo "::group::$suite"
  case $suite in
    unit) only=CalculatorTests ;;
    gallery) only=CalculatorUITests/FlowTests/testGallery ;;
    locking) only=CalculatorUITests/FlowTests/testDecoyLockingAndRelaunch ;;
    face) only=CalculatorUITests/FlowTests/testPermissionsAndFaceID; face ;;
    update) only=CalculatorUITests/FlowTests/testPermissionsAfterUpdating; face ;;
    folders) only=CalculatorUITests/FlowTests/testFolderImport; files folder ;;
    paste) only=CalculatorUITests/FlowTests/testFolderPaste; files folder ;;
    drop) only=CalculatorUITests/FlowTests/testFolderDrop; files folder ;;
    zip) only=CalculatorUITests/FlowTests/testZipImport; files zip ;;
    again) only=CalculatorUITests/FlowTests/testFilesAgain; files zip ;;
    backup) only=CalculatorUITests/FlowTests/testBackup; files zip ;;
    *) echo "No suite called $suite"; exit 2 ;;
  esac
  xcrun simctl uninstall "$UDID" com.obaba.calculator || true
  out=shots/$suite start=$(date +%s)
  mkdir -p "$out"
  xcodebuild -project Calculator.xcodeproj -scheme Calculator -configuration Debug \
    -destination "id=$UDID" -derivedDataPath build -resultBundlePath "$suite.xcresult" \
    -only-testing:"$only" -parallel-testing-enabled NO CODE_SIGN_IDENTITY="-" test-without-building > "$out/test.log" 2>&1
  ok=$?
  # A run that found no tests also counts as a failure.
  grep -q "Test Case.*passed" "$out/test.log" || ok=1
  took=$(($(date +%s) - start))
  grep -E "error:|^note:|Test Case.*(passed|failed)|Executed|Fatal|crash" "$out/test.log" | sort -u | head -100
  xcrun xcresulttool export attachments --path "$suite.xcresult" --output-path "$out"
  if [ $ok != 0 ]; then
    failed="$failed $suite"
    cp ~/Library/Logs/DiagnosticReports/Calculator* "$out/" 2>/dev/null
    xcrun simctl spawn "$UDID" log show --last $((took / 60 + 1))m --style compact --predicate 'process == "Calculator" OR process CONTAINS[c] "document" OR process CONTAINS[c] "files" OR process CONTAINS[c] "fileprovider"' 2>/dev/null | tail -c 30000000 | gzip > "$out/system.log.gz"
  fi
  echo "::endgroup::"
  echo "RESULT $suite $([ $ok = 0 ] && echo passed || echo FAILED) in $took s"
done
kill $(jobs -p) 2>/dev/null
[ -z "$failed" ] || { echo "Failed:$failed"; exit 1; }
