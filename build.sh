#!/bin/bash
# 맥 리모컨을 만든다.
#   ./build.sh          build/ 에 앱을 만든다
#   ./build.sh install  만든 뒤 응용 프로그램 폴더에 넣고 켠다
set -euo pipefail
cd "$(dirname "$0")"

if ! xcode-select -p >/dev/null 2>&1; then
  echo "애플 개발자 도구가 필요합니다. 'xcode-select --install' 을 실행해 설치한 뒤 다시 해 주세요."
  exit 1
fi

name="맥 리모컨"
app="build/$name.app"
echo "만드는 중입니다…"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" Sources/*.swift -o "$app/Contents/MacOS/MacRemote"
cp Info.plist "$app/Contents/"
cp -R web icon/AppIcon.icns "$app/Contents/Resources/"

# 개발자 인증서로 서명하면 앱을 다시 만들어도 '손쉬운 사용' 권한이 남는다. 없으면 임시 서명(-)을 쓴다
identity=$(security find-identity -v -p codesigning | awk '!id && /"Apple Development: / { id = $2 } END { print id }')
codesign --force --timestamp=none --sign "${identity:--}" "$app" 2>/dev/null
codesign --verify --strict "$app"
echo "만들었습니다: $app"

if [ "${1:-}" = install ]; then
  target="/Applications/$name.app"
  if pkill -x MacRemote; then sleep 1; fi
  rm -rf "$target"
  ditto "$app" "$target"
  open "$target"
  echo "응용 프로그램 폴더에 넣고 켰습니다: $target"
fi
