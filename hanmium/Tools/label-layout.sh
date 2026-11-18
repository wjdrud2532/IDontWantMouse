#!/bin/sh
# 겹친 라벨 펼치기(Sources/Hanmium/LabelLayout.swift) 시험. 화면에 아무것도 띄우지 않는다. 1초 안쪽.
#   Tools/label-layout.sh              기본 시험
#   Tools/label-layout.sh 덤프.txt …   Hanmium --dump 출력(실제 앱 대상)으로 "안 겹친 라벨은 그대로"도 본다
set -e
cd "$(dirname "$0")/.."
mkdir -p .build/tools
swiftc -O Tools/LabelLayout/main.swift Sources/Hanmium/LabelLayout.swift -o .build/tools/LabelLayout
exec .build/tools/LabelLayout "$@"
