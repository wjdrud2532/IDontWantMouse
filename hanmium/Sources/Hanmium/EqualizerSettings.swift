import AppKit
import SwiftUI

/// 설정 › 이퀄라이저. 메뉴 막대 jk 아이콘 자리에 소리를 대역별 막대로 보인다.
struct EqualizerSettingsView: View {
    @AppStorage("equalizerEnabled", store: Config.defaults) private var enabled = false
    @AppStorage("equalizerSource", store: Config.defaults)
    private var source = (Equalizer.systemSupported ? EqualizerSource.system : .mic).rawValue
    @AppStorage("equalizerBars", store: Config.defaults) private var bars = Config.defaultEqualizerBars
    @AppStorage("equalizerFPS", store: Config.defaults) private var fps = Config.defaultEqualizerFPS
    @AppStorage("equalizerSplit", store: Config.defaults) private var split = EqualizerSplit.double.rawValue
    @AppStorage("equalizerColor", store: Config.defaults) private var color = EqualizerColor.mono.rawValue
    @AppStorage("equalizerSystemColor", store: Config.defaults) private var systemColor = Config.defaultEqualizerSystemColor
    @AppStorage("equalizerMicColor", store: Config.defaults) private var micColor = Config.defaultEqualizerMicColor
    @AppStorage("equalizerBassBoost", store: Config.defaults) private var bassBoost = 0
    @AppStorage("equalizerTrebleBoost", store: Config.defaults) private var trebleBoost = 0
    /// 권한·장치 문제는 Equalizer 가 알려 준다. 바뀌면 다시 그린다.
    @StateObject private var status = EqualizerStatus()

    private var both: Bool { source == EqualizerSource.both.rawValue }
    private var usesMic: Bool { source != EqualizerSource.system.rawValue }
    private static let boostSteps = ["끔", "약", "중", "강"]

    var body: some View {
        Form {
            Section {
                Toggle("메뉴 막대에 이퀄라이저 보이기", isOn: $enabled)
                note("켜져 있는 동안 메뉴 막대의 jk 아이콘 자리에 지금 나는 소리를 저음(왼쪽)부터 고음(오른쪽)까지 막대로 보입니다. "
                    + "누르면 지금처럼 Hanmium 메뉴가 열립니다. 끄면 소리를 받지 않고 jk 아이콘으로 돌아갑니다. "
                    + "받는 동안 macOS 가 메뉴 막대에 녹음 표시(노트북 소리는 보라색, 마이크는 주황색 점)를 띄웁니다. "
                    + "소리는 막대 높이를 계산하는 데만 쓰고 어디에도 저장하지 않습니다.")
                ForEach(status.problems, id: \.text) { problem in
                    HStack(alignment: .firstTextBaseline) {
                        Text("⚠︎ " + problem.text).font(.callout).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if let link = problem.settings, let url = URL(string: link) {
                            Button("설정 열기") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            }
            Section("입력") {
                Picker("입력", selection: $source) {
                    ForEach(EqualizerSource.allCases, id: \.rawValue) { s in
                        Text(s.title).tag(s.rawValue)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if !Equalizer.systemSupported {
                    note("노트북 소리는 macOS 14.2 이상에서만 받을 수 있습니다.")
                }
                note("노트북 소리는 재생 중인 모든 앱의 소리입니다(시스템 오디오 녹음 권한). "
                    + "마이크는 macOS 기본 입력 장치를 쓰고 크기에 맞춰 감도를 자동으로 맞춥니다(마이크 권한). "
                    + "블루투스 이어폰 마이크를 쓰면 그 이어폰이 통화 모드로 바뀌어 재생 음질이 떨어집니다.")
            }
            Section("막대") {
                Picker("칸 수", selection: $bars) {
                    ForEach(Config.equalizerBarChoices, id: \.self) { n in
                        Text("\(n)칸 (폭 \(points(EqualizerLayout.width(bars: n, lanes: 1, split: .double))))").tag(n)
                    }
                }
                if both {
                    Picker("둘 다일 때", selection: $split) {
                        Text("폭 두 배, 소스마다 \(bars)칸 (폭 \(points(EqualizerLayout.width(bars: bars, lanes: 2, split: .double))))")
                            .tag(EqualizerSplit.double.rawValue)
                        Text("폭 그대로, 소스마다 \(EqualizerLayout.barsPerLane(bars: bars, lanes: 2, split: .half))칸 "
                            + "(폭 \(points(EqualizerLayout.width(bars: bars, lanes: 2, split: .half))))")
                            .tag(EqualizerSplit.half.rawValue)
                    }
                    .pickerStyle(.radioGroup)
                }
                note("칸 수와 상관없이 20Hz~20kHz 전체를 로그 간격으로 나눕니다. 칸이 많을수록 메뉴 막대에서 자리를 더 차지합니다. "
                    + "메뉴 막대가 붐비면 macOS 가 넓은 항목을 노치 뒤로 숨기는데, 그러면 Hanmium 메뉴도 열 수 없으니 그때는 칸을 줄이세요.")
                Picker("초당 프레임", selection: $fps) {
                    ForEach(Config.equalizerFPSChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                note("막대를 초에 몇 번 새로 그릴지입니다. 높을수록 부드럽고 CPU 를 조금 더 씁니다. "
                    + "메뉴 막대가 숨어 있거나 조용할 때는 이 값과 상관없이 거의 쉬고, 메뉴 막대가 내려오고 올라갈 때는 막대 자리만 화면에 맞춰 따라갑니다.")
            }
            Section("색") {
                Picker("색", selection: $color) {
                    Text("메뉴 막대 글자색 (흑백)").tag(EqualizerColor.mono.rawValue)
                    Text("소스별 한 색").tag(EqualizerColor.source.rawValue)
                    Text("시스템 강조 색").tag(EqualizerColor.accent.rawValue)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if color == EqualizerColor.source.rawValue {
                    ColorPicker("노트북 소리", selection: colorBinding($systemColor, fallback: Config.defaultEqualizerSystemColor),
                                supportsOpacity: false)
                    ColorPicker("마이크", selection: colorBinding($micColor, fallback: Config.defaultEqualizerMicColor),
                                supportsOpacity: false)
                }
            }
            Section("증폭 (막대 표시만)") {
                Picker("저음", selection: $bassBoost) {
                    ForEach(0..<4) { Text(Self.boostSteps[$0]).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("고음", selection: $trebleBoost) {
                    ForEach(0..<4) { Text(Self.boostSteps[$0]).tag($0) }
                }
                .pickerStyle(.segmented)
                note("저음은 약 250Hz 아래, 고음은 약 4kHz 위 막대를 한 단계에 3dB 씩(강은 9dB) 부드럽게 키워 보입니다. "
                    + "보통 음악은 고음 막대가 낮게 나와서 고음을 키우면 고르게 보입니다. 들리는 소리는 바뀌지 않습니다.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: usesMic) { _ in status.refresh() }
    }

    private func points(_ w: CGFloat) -> String { "\(Int(w.rounded()))pt" }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func colorBinding(_ hex: Binding<String>, fallback: String) -> Binding<Color> {
        Binding(get: { Color(nsColor: NSColor(hex: hex.wrappedValue) ?? NSColor(hex: fallback)!) },
                set: { hex.wrappedValue = NSColor($0).hexString ?? fallback })
    }
}

/// 설정 창이 Equalizer 의 문제 목록을 따라 그리도록
final class EqualizerStatus: ObservableObject {
    @Published var problems: [Equalizer.Problem] = []
    private var observer: NSObjectProtocol?

    init() {
        refresh()
        observer = NotificationCenter.default.addObserver(forName: Equalizer.problemsChanged, object: nil, queue: .main) {
            [weak self] _ in self?.refresh()
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func refresh() { problems = Config.equalizerEnabled ? Equalizer.shared.problems : [] }
}
