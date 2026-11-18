#!/bin/sh
# 스크롤 모드 휠 자리 시험 (Tools/NestedWheel). 시험용 Chrome(프로필 따로)을 뒤에서 띄워 대화 안 작은 스크롤 상자 페이지에
# 창으로 직접 휠을 보낸다. 커서·키보드는 쓰지 않는다. 시험 창이 다른 창에 가려지면 AX 가 자리를 알려 주지 않아 실패할 수 있다.
set -e
cd "$(dirname "$0")/.."
mkdir -p .build/tools
swiftc -O $(ls Sources/Hanmium/*.swift | grep -v '/main.swift$') Tools/NestedWheel/main.swift \
    -o .build/tools/NestedWheel 2> .build/tools/nested-wheel.log || { grep error .build/tools/nested-wheel.log; exit 2; }
exec .build/tools/NestedWheel "$PWD"
