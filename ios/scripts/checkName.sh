#!/bin/sh
# The name is Dumpstr everywhere people can see it. Run: sh ios/scripts/checkName.sh
cd "$(dirname "$0")/.." || exit 1
if grep -rnwI --exclude-dir=build --exclude=checkName.sh -e Dumpster -e DUMPSTER DumpsterIOS run.sh; then
  echo "FAIL: old spelling above"; exit 1
fi
plutil -extract CFBundleDisplayName raw DumpsterIOS/Info.plist | grep -qx Dumpstr || { echo "FAIL: icon name"; exit 1; }
echo "name ok"
