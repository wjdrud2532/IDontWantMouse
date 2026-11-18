#!/bin/sh
# 스크롤 모드가 휠을 보낼 자리(WheelSpot)를 실행 중인 앱에서 확인한다. 키·휠을 보내지 않는다 (Tools/WheelSpots).
#   Tools/wheel-spots.sh                         앞 앱
#   Tools/wheel-spots.sh com.microsoft.VSCode    그 앱 (창이 지금 화면에 보여야 한다)
set -e
cd "$(dirname "$0")/.."
mkdir -p .build/tools
swiftc -O $(ls Sources/Hanmium/*.swift | grep -v '/main.swift$') Tools/WheelSpots/main.swift \
    -o .build/tools/WheelSpots 2> .build/tools/wheel-spots.log || { grep error .build/tools/wheel-spots.log; exit 2; }
exec .build/tools/WheelSpots "$@"
