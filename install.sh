#!/bin/bash
# Puts RawSlim on your iPhone, over Wi-Fi or by cable.
#
#   ./install.sh        install or update. From then on this Mac renews the signature before its 7 days are over.
#   ./install.sh off    stop renewing
#
# Every 10 minutes the Mac looks whether less than 3 days are left, and then installs the app again (`renew`). It does so
# from a copy in ~/Library/Application Support/RawSlim, because macOS keeps background jobs out of folders like the Desktop.
set -eu
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
cd "$(dirname "$0")"
bundle=$(sed -n 's/.*PRODUCT_BUNDLE_IDENTIFIER = \(.*\);/\1/p' RawSlim.xcodeproj/project.pbxproj | grep -v tests | head -1)
job=$bundle.renew
plist="$HOME/Library/LaunchAgents/$job.plist"
work="$HOME/Library/Application Support/RawSlim"
day=86400

stop() { echo "$*" >&2; exit 1; }
devicectl() { xcrun devicectl --timeout 120 "$@"; }   # launchd starts no second job while one is still waiting
explain() { grep -i -m 3 "error:" "$work/build.log" >&2 || true; stop "$*"; }

mode=${1-install}
case $mode in
install) ;;
renew)
  left=$(($(cat "$work/ends") - $(date +%s)))
  [ $left -lt $((3 * day)) ] || exit 0
  exec > "$work/renew.log" 2>&1   # only the last try is kept
  date ;;
off)
  launchctl bootout "gui/$UID/$job" 2>/dev/null || true
  [ ! -f "$plist" ] || mv -f "$plist" "$work/"
  echo "This Mac no longer renews RawSlim."
  exit ;;
*) stop "Use ./install.sh, or ./install.sh off to stop renewing." ;;
esac

# While the screen is locked, macOS does not let Xcode read your account.
if ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then stop "Unlock this Mac first."; fi

# Without a match devicectl prints a sentence and reports success, so only take what looks like an identifier.
phone=$(devicectl list devices --filter "Platform = 'iOS' AND Fidelity = 'physical' AND NOT State BEGINSWITH 'unavailable'" \
  --hide-default-columns --columns Identifier --hide-headers | awk '$1 ~ /^[0-9A-F-]+$/ { print $1; exit }')
[ -n "$phone" ] || stop "Can't reach your iPhone. Unlock it and put it on the same Wi-Fi as this Mac, or plug it in."

if [ $mode = renew ]; then
  devicectl device info apps --device "$phone" --bundle-id "$bundle" | grep -qF "$bundle" ||
    stop "RawSlim is not on the iPhone any more, or the iPhone did not answer."
  # Installing ends the app, so don't do that to someone who is converting photos, unless it is the last day.
  if [ $left -gt $day ] && devicectl device info processes --device "$phone" | grep -q "/RawSlim.app/"; then stop "RawSlim is in use."; fi
else
  mkdir -p "$work" "$(dirname "$plist")"
  rsync -a --checksum --delete --exclude .git --exclude .build --exclude Samples --exclude docs ./ "$work/source/"
fi
cd "$work/source"

team=$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline 2>/dev/null |
  awk '/organizationalUnitName/ { print $3 }')
[ -n "$team" ] || stop "Open Xcode → Settings → Apple Accounts, sign in, and run RawSlim from Xcode once."

# Xcode keeps using a profile until it ends. Without one it fetches a new one, and the 7 days start over.
for profile in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision; do
  if grep -saqF "<string>$team.$bundle</string>" "$profile"; then mv -f "$profile" "$work/old.mobileprovision"; fi
done

echo "Building…"
xcodebuild build -project RawSlim.xcodeproj -scheme RawSlim -configuration Release -destination generic/platform=iOS \
  -derivedDataPath "$work/build" -allowProvisioningUpdates DEVELOPMENT_TEAM="$team" > "$work/build.log" 2>&1 ||
  explain "The build failed. If it is about your account, sign in again in Xcode → Settings → Apple Accounts. Details: $work/build.log"
app="$work/build/Build/Products/Release-iphoneos/RawSlim.app"

echo "Installing…"
devicectl device install app --device "$phone" "$app" >> "$work/build.log" 2>&1 ||
  explain "The iPhone did not take the app. Unlock it and try again. Details: $work/build.log"
ends=$(security cms -D -i "$app/embedded.mobileprovision" | plutil -extract ExpirationDate raw -o - -)
date -juf %FT%TZ "$ends" +%s > "$work/ends"

if [ $mode = install ]; then
  cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$job</string>
	<key>ProgramArguments</key><array><string>/bin/bash</string><string>$work/source/install.sh</string><string>renew</string></array>
	<key>StartInterval</key><integer>600</integer>
</dict>
</plist>
PLIST
  if launchctl bootout "gui/$UID/$job" 2>/dev/null; then sleep 1; fi
  launchctl bootstrap "gui/$UID" "$plist"
fi
echo "RawSlim is on your iPhone and opens until $(date -r "$(cat "$work/ends")" "+%A, %B %-d, %H:%M"). This Mac renews it before then."
