#!/bin/zsh
set -euo pipefail

script_dir="${0:A:h}"
project_dir="${script_dir:h}"
app_name="MacCallHaAgent.app"
app_source="${project_dir}/build/${app_name}"
app_destination="${HOME}/Applications/${app_name}"
support_dir="${HOME}/Library/Application Support/MacCallHaAgent"
launch_agent="${HOME}/Library/LaunchAgents/com.techaldia.mac-call-ha-agent.plist"

"${script_dir}/build_app.sh"
mkdir -p "${HOME}/Applications" "${support_dir}" "${HOME}/Library/LaunchAgents"

rm -rf "${app_destination}"
cp -R "${app_source}" "${app_destination}"

cat > "${launch_agent}" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.techaldia.mac-call-ha-agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-W</string>
    <string>-a</string>
    <string>${app_destination}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)" "${launch_agent}" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "${launch_agent}"
echo "Installed and started ${app_destination}"
