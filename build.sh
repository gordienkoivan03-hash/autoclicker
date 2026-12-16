#!/bin/bash
# Сборка «Автокликера» для macOS 14 и новее.
# Запуск: bash build.sh
set -euo pipefail
cd "$(dirname "$0")"

APP="Автокликер.app"
EXE="Autoclicker"
MIN_MACOS="14.0"

macos="$(sw_vers -productVersion)"
if [ "${macos%%.*}" -lt 14 ]; then
  echo "Нужна macOS 14 (Sonoma) или новее, а у вас $macos."
  exit 1
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Не найден компилятор Swift."
  echo "Сейчас откроется окно установки инструментов разработчика от Apple: нажмите «Установить»."
  echo "Когда установка закончится, снова выполните: bash build.sh"
  xcode-select --install >/dev/null 2>&1 || true
  exit 1
fi

if pgrep -x "$EXE" >/dev/null 2>&1; then
  echo "Закрываю запущенный Автокликер…"
  pkill -x "$EXE" || true
  sleep 1
fi

echo "Собираю «Автокликер», это около минуты…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun swiftc -O -swift-version 5 -parse-as-library \
  -target "$(uname -m)-apple-macos$MIN_MACOS" \
  Autoclicker.swift -o "$APP/Contents/MacOS/$EXE"

if [ -d AppIcon.iconset ]; then
  iconutil -c icns AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null \
    || echo "(Иконку собрать не получилось, это не страшно.)"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>ru</string>
  <key>CFBundleExecutable</key><string>$EXE</string>
  <key>CFBundleIdentifier</key><string>local.text-autoclicker</string>
  <key>CFBundleName</key><string>Автокликер</string>
  <key>CFBundleDisplayName</key><string>Автокликер</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"

# После каждой сборки macOS считает приложение новым, и старые разрешения к нему не подходят.
# Сбрасываем их, чтобы при включении macOS просто спросила заново.
tccutil reset ScreenCapture local.text-autoclicker >/dev/null 2>&1 || true
tccutil reset Accessibility local.text-autoclicker >/dev/null 2>&1 || true

echo ""
echo "Готово: $(pwd)/$APP"
echo "При первом включении macOS попросит разрешения «Запись экрана» и «Универсальный доступ»."
echo "Запускаю. Приложение можно перетащить в «Программы»."
open "$APP"
