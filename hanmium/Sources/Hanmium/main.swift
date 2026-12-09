import AppKit

// Hanmium — 키보드만으로 화면의 UI 요소를 클릭/스크롤하는 메뉴 막대 없는 상주 앱.
//
//   Hanmium                 상주 실행 (단축키 대기)
//   Hanmium --dump [번들ID] 앞 앱(또는 지정 앱)의 클릭 대상·스크롤 영역을 출력하고 종료
//   Hanmium --check [번들ID]
//                           실행 중인 앱(또는 지정 앱)이 Hanmium 과 잘 맞는지 점검. 경고가 있으면 종료 코드 1
//   Hanmium --click | --search | --scroll
//                           실행 1초 뒤 해당 모드를 바로 띄움 (테스트용)
//   Hanmium --settings      실행하면서 설정 창을 띄움
//   Hanmium --eq-selftest [폴더 [render]]
//                           메뉴 막대 이퀄라이저의 노트북 소리 받기를 스피커로 소리 내지 않고 확인하고 끝냄
//                           (권한이 같도록 open -n -W build/Hanmium.app --args --eq-selftest 로 띄운다)
//                           폴더를 주면 막대 그림을 저장한다. render 를 붙이면 그림만 저장하고 소리 장치는 건드리지 않는다.
//                           demo [초] 를 붙이면 스피커로 나가지 않는 시험 음악을 재생한다(메뉴 막대 이퀄라이저가 움직이는지 보기)
//                           locate 를 붙이면 실행 중인 Hanmium 의 jk 아이콘이 화면 어디에 보이는지 찾아 알린다

setvbuf(stdout, nil, _IOLBF, 0)  // 파일·파이프로 보내도 로그가 바로 보이게
let args = Array(CommandLine.arguments.dropFirst())

// 모르는 옵션이면 상주 앱으로 뜨지 않고 끝낸다. 뜨면 실행 중인 Hanmium 을 대신해 버린다(단일 실행).
let knownFlags: Set<String> = ["--dump", "--check", "--click", "--search", "--scroll", "--settings", "--eq-selftest"]
if let unknown = args.first(where: { $0.hasPrefix("--") && !knownFlags.contains($0) }) {
    print("알 수 없는 옵션: \(unknown)\n쓸 수 있는 옵션: \(knownFlags.sorted().joined(separator: " "))")
    exit(2)
}

if let i = args.firstIndex(of: "--dump") {
    Dump.run(bundleID: args.count > i + 1 ? args[i + 1] : nil)
    exit(0)
}

if let i = args.firstIndex(of: "--eq-selftest") {
    let mode = args.count > i + 2 ? args[i + 2] : ""
    if mode == "locate" { exit(EqualizerSelfTest.locate()) }
    exit(EqualizerSelfTest.run(outputDir: args.count > i + 1 ? args[i + 1] : nil, renderOnly: mode == "render",
                               demoSeconds: mode == "demo" ? Double(args.count > i + 3 ? args[i + 3] : "") ?? 20 : nil))
}

if let i = args.firstIndex(of: "--check") {
    exit(Diagnostics.runCLI(bundleID: args.count > i + 1 ? args[i + 1] : nil))
}

let launchMode: ModeKind? =
    args.contains("--click") ? .labels :
    args.contains("--search") ? .search :
    args.contains("--scroll") ? .scroll : nil

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate(launchMode: launchMode, openSettings: args.contains("--settings"))
app.delegate = delegate
app.run()
