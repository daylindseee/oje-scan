import SwiftUI
import RoomPlan
import UIKit
import simd

// OJE Scan v0.3 — LiDAR 방 스캔 → 평면 DXF(mm) + 3D USDZ 내보내기
// 레이어: A-WALL(벽), A-DOOR(문), A-WIND(창), A-OPEN(개구부), A-FURN(가구), A-TEXT(벽길이)

enum ScanPhase { case idle, scanning, processed }

@MainActor
final class ScanModel: ObservableObject {
    @Published var phase: ScanPhase = .idle
    @Published var files: [URL] = []
    @Published var showShare = false
    @Published var summary = ""
    var captureView: RoomCaptureView?

    func start() {
        files = []
        summary = ""
        phase = .scanning
    }

    func stop() {
        captureView?.captureSession.stop()
    }

    func processed(_ room: CapturedRoom) {
        phase = .processed
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmm"
        let stamp = f.string(from: Date())
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]  // 파일 앱 > 나의 iPhone > OJE Scan 에도 저장됨
        let dxfURL = dir.appendingPathComponent("OJE_scan_\(stamp).dxf")
        let usdzURL = dir.appendingPathComponent("OJE_scan_\(stamp).usdz")

        var out: [URL] = []
        do {
            try PlanDXF.make(from: room).write(to: dxfURL, atomically: true, encoding: .utf8)
            out.append(dxfURL)
        } catch {
            summary = "DXF 저장 실패: \(error.localizedDescription)"
        }
        do {
            try room.export(to: usdzURL)
            out.append(usdzURL)
        } catch {
            // USDZ는 실패해도 DXF만 내보냄
        }
        files = out
        if summary.isEmpty {
            summary = "벽 \(room.walls.count) · 문 \(room.doors.count) · 창 \(room.windows.count) · 가구 \(room.objects.count)"
        }
    }
}

struct ContentView: View {
    @StateObject private var model = ScanModel()

    var body: some View {
        ZStack {
            if model.phase == .idle {
                VStack(spacing: 24) {
                    Text("OJE Scan").font(.largeTitle.bold())
                    if RoomCaptureSession.isSupported {
                        Button("스캔 시작") { model.start() }
                            .font(.title2.bold())
                            .buttonStyle(.borderedProminent)
                    } else {
                        Text("이 기기는 LiDAR 스캔을 지원하지 않음")
                            .foregroundStyle(.red)
                    }
                    Text("방 안을 천천히 한 바퀴 돌면서 벽·문·창을 비춰줘")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                RoomCaptureRepresentable(model: model)
                    .ignoresSafeArea()

                VStack {
                    Spacer()
                    if model.phase == .scanning {
                        Button("스캔 완료") { model.stop() }
                            .font(.title2.bold())
                            .buttonStyle(.borderedProminent)
                    } else {
                        VStack(spacing: 12) {
                            Text(model.summary)
                                .font(.headline)
                                .padding(8)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                            HStack(spacing: 16) {
                                Button("DXF·USDZ 내보내기") { model.showShare = true }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(model.files.isEmpty)
                                Button("다시 스캔") { model.phase = .idle }
                                    .buttonStyle(.bordered)
                            }
                            .font(.title3.bold())
                        }
                    }
                }
                .padding(.bottom, 40)
            }
        }
        .sheet(isPresented: $model.showShare) {
            ShareSheet(items: model.files)
        }
    }
}

// MARK: - RoomPlan 캡처 화면

struct RoomCaptureRepresentable: UIViewRepresentable {
    let model: ScanModel

    func makeCoordinator() -> ScanCoordinator { ScanCoordinator(model: model) }

    func makeUIView(context: Context) -> RoomCaptureView {
        let view = RoomCaptureView(frame: .zero)
        view.delegate = context.coordinator
        model.captureView = view
        view.captureSession.run(configuration: RoomCaptureSession.Configuration())
        return view
    }

    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

@MainActor
final class ScanCoordinator: NSObject, @preconcurrency RoomCaptureViewDelegate {
    let model: ScanModel?

    init(model: ScanModel) {
        self.model = model
        super.init()
    }

    required init?(coder: NSCoder) {
        self.model = nil
        super.init()
    }

    func encode(with coder: NSCoder) {}

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        model?.processed(processedResult)
    }
}

// MARK: - 공유 시트 (파일 앱 저장 / 에어드롭 / 메일)

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 평면 DXF 생성 (R12, 단위 mm, 위에서 내려다본 평면)

enum PlanDXF {
    static func make(from room: CapturedRoom) -> String {
        var d = DXFWriter()

        for w in room.walls {
            let (a, b) = ends(w.transform, w.dimensions.x)
            d.line(a, b, layer: "A-WALL", color: 7)
            let mid = (a + b) / 2
            let len = Int((w.dimensions.x * 1000).rounded())
            let ang = atan2(b.y - a.y, b.x - a.x) * 180 / Float.pi
            d.text("\(len)", at: mid + SIMD2<Float>(0, 60), height: 100, rotation: normalized(ang), layer: "A-TEXT", color: 2)
        }
        for s in room.doors {
            let (a, b) = ends(s.transform, s.dimensions.x)
            d.line(a, b, layer: "A-DOOR", color: 1)
        }
        for s in room.windows {
            let (a, b) = ends(s.transform, s.dimensions.x)
            d.line(a, b, layer: "A-WIND", color: 4)
        }
        for s in room.openings {
            let (a, b) = ends(s.transform, s.dimensions.x)
            d.line(a, b, layer: "A-OPEN", color: 3)
        }
        for o in room.objects {
            let c = footprint(o.transform, o.dimensions)
            for i in 0..<4 {
                d.line(c[i], c[(i + 1) % 4], layer: "A-FURN", color: 8)
            }
        }
        return d.finish()
    }

    // RoomPlan: y가 위쪽. 평면 = x는 그대로, 도면 y = -z, m→mm
    static func plan(_ p: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2<Float>(p.x, -p.z) * 1000
    }

    static func ends(_ t: simd_float4x4, _ width: Float) -> (SIMD2<Float>, SIMD2<Float>) {
        let c = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let x = SIMD3<Float>(t.columns.0.x, t.columns.0.y, t.columns.0.z)
        let h = width / 2
        return (plan(c - x * h), plan(c + x * h))
    }

    static func footprint(_ t: simd_float4x4, _ dim: SIMD3<Float>) -> [SIMD2<Float>] {
        let c = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let x = SIMD3<Float>(t.columns.0.x, t.columns.0.y, t.columns.0.z) * (dim.x / 2)
        let z = SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z) * (dim.z / 2)
        return [plan(c - x - z), plan(c + x - z), plan(c + x + z), plan(c - x + z)]
    }

    // 글자가 뒤집히지 않게 -90~90도로
    static func normalized(_ a: Float) -> Float {
        var r = a
        if r > 90 { r -= 180 }
        if r < -90 { r += 180 }
        return r
    }
}

struct DXFWriter {
    var s: String = "0\nSECTION\n2\nENTITIES\n"

    func f(_ v: Float) -> String { String(format: "%.1f", Double(v)) }

    mutating func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>, layer: String, color: Int) {
        s += "0\nLINE\n8\n\(layer)\n62\n\(color)\n"
        s += "10\n\(f(a.x))\n20\n\(f(a.y))\n30\n0.0\n"
        s += "11\n\(f(b.x))\n21\n\(f(b.y))\n31\n0.0\n"
    }

    mutating func text(_ str: String, at p: SIMD2<Float>, height: Float, rotation: Float, layer: String, color: Int) {
        s += "0\nTEXT\n8\n\(layer)\n62\n\(color)\n"
        s += "10\n\(f(p.x))\n20\n\(f(p.y))\n30\n0.0\n"
        s += "40\n\(f(height))\n1\n\(str)\n50\n\(f(rotation))\n"
    }

    func finish() -> String { s + "0\nENDSEC\n0\nEOF\n" }
}
