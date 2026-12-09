#!/bin/sh
# 메뉴 막대 이퀄라이저 분석(Spectrum) 회귀 시험 (Tools/SpectrumFixtures). 소리 장치·권한 없이 합성 신호만 쓴다.
set -e
cd "$(dirname "$0")/.."
mkdir -p .build/tools
swiftc -O Sources/Hanmium/Spectrum.swift Tools/SpectrumFixtures/main.swift \
    -o .build/tools/SpectrumCheck 2> .build/tools/spectrum-fixtures.log || { grep error .build/tools/spectrum-fixtures.log; exit 2; }
.build/tools/SpectrumCheck
