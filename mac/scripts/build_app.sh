#!/bin/zsh
set -euo pipefail

script_dir="${0:A:h}"
project_dir="${script_dir:h}"
app_dir="${project_dir}/build/MacCallHaAgent.app"
contents_dir="${app_dir}/Contents"

rm -rf "${app_dir}"
mkdir -p "${contents_dir}/MacOS"
cp "${project_dir}/Info.plist" "${contents_dir}/Info.plist"

swiftc -O -parse-as-library -framework AppKit -framework CoreAudio -framework CoreLocation -framework CoreMediaIO -framework CoreWLAN -framework Foundation \
  "${project_dir}/Sources/MacCallHaAgent/main.swift" \
  -o "${contents_dir}/MacOS/MacCallHaAgent"

echo "Built ${app_dir}"
