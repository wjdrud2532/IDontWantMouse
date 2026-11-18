#!/bin/sh
# Chrome 페이지 대상 찾기(ChromeJS: Vimium 규칙) 시험. 시험용 Chrome(프로필 따로)을 뒤에서 띄워 Tools/WebHints/hard.html 의
# 까다로운 경우(칸 안 단추, 투명 체크박스, 숨긴 링크, 겹친 링크·단추, iframe, shadow DOM 등)를 보고 그 Chrome 만 끈다. 10초쯤.
# 지금 쓰는 Chrome 은 건드리지 않는다. 처음 한 번 macOS 가 "Chrome 제어" 허락을 묻는다(터미널 앱 이름으로).
set -e
cd "$(dirname "$0")/.."
mkdir -p .build/tools
swiftc -O Tools/WebHints/main.swift Sources/Hanmium/ChromeJS.swift -o .build/tools/WebHints 2> .build/tools/web-hints.log \
  || { grep error .build/tools/web-hints.log; exit 2; }
exec .build/tools/WebHints "$PWD"
