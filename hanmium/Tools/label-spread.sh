#!/bin/sh
# 겹친 라벨 펼치기를 실제 웹 페이지(Tools/WebHints/dense.html, 시험용 Chrome 이 뒤에 뜸)로 시험한다. 10초쯤.
# 결과 그림: .build/tools/label-spread.png (화면을 찍지 않고 Hanmium 그리기 코드로 그린 것)
set -e
cd "$(dirname "$0")/.."
mkdir -p .build/tools
swiftc -O $(ls Sources/Hanmium/*.swift | grep -v '/main.swift$') Tools/LabelSpread/main.swift -o .build/tools/LabelSpread
exec .build/tools/LabelSpread "$PWD"
