#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
  brew install xcodegen
fi
xcodegen --version

mkdir -p BaiyunKeys/Assets.xcassets/AppIcon.appiconset
python3 -c "import base64; open('BaiyunKeys/Assets.xcassets/AppIcon.appiconset/icon-1024.png','wb').write(base64.b64decode(open('icon.b64').read()))"
file BaiyunKeys/Assets.xcassets/AppIcon.appiconset/icon-1024.png

xcodegen generate

xcodebuild \
  -project BaiyunKeys.xcodeproj \
  -scheme BaiyunKeys \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY= \
  build

APP_PATH="build/Build/Products/Release-iphoneos/BaiyunKeys.app"
test -d "$APP_PATH"
rm -rf Payload BaiyunKeys-unsigned.ipa
mkdir Payload
cp -R "$APP_PATH" Payload/
zip -r BaiyunKeys-unsigned.ipa Payload
ls -lh BaiyunKeys-unsigned.ipa

if [ -n "${GH_TOKEN:-}" ]; then
  if ! gh release view ipa-latest >/dev/null 2>&1; then
    gh release create ipa-latest \
      --title "BaiyunKeys 未签名 IPA" \
      --notes "GitHub Actions 自动构建的未签名 IPA，需用 TrollStore / AltStore / SideStore 等侧载工具重签名安装。"
  fi
  gh release upload ipa-latest BaiyunKeys-unsigned.ipa --clobber
fi
