import CoreGraphics
import XCTest
@testable import NanopicCore

final class PressureCurveTests: XCTestCase {
    private let presets: [PressureCurve] = [.soft, .standard, .linear, .hard]

    /// どのカーブも 3 点を通り、途中で下がらず、0...1 に収まること
    func testCurvePassesPointsAndNeverFalls() {
        var curves = presets
        for x in stride(from: -0.2, through: 1.2, by: 0.2) {
            for y in stride(from: -0.2, through: 1.2, by: 0.2) {
                for c in presets {
                    for i in 0..<3 { curves.append(c.moving(i, toX: x, y: y)) }
                }
            }
        }
        for c in curves {
            XCTAssertNotNil(PressureCurve(points: c.points), "動かした点も正しい並びのまま: \(c)")
            for p in c.points { XCTAssertEqual(c.value(at: p.x), p.y, accuracy: 1e-9) }
            var last = 0.0
            for k in 0...200 {
                let v = c.value(at: Double(k) / 200)
                XCTAssertGreaterThanOrEqual(v, last - 1e-12)
                XCTAssertLessThanOrEqual(v, 1)
                last = v
            }
        }
    }

    /// 設定していないとき（リニア）は、筆圧を 1 ビットも変えないこと
    func testLinearLeavesPressureAlone() {
        for k in 0...1000 {
            let p = Double(k) / 1000
            XCTAssertEqual(PressureCurve.linear.apply(to: p), p)
            XCTAssertEqual(PressureCurve.linear.value(at: p), p, accuracy: 1e-9)
        }
    }

    /// 0 はペンが離れた合図なので 0 のまま、触れている間は 0 にしない
    func testContactIsKept() {
        for c in presets {
            XCTAssertEqual(c.apply(to: 0), 0)
            XCTAssertGreaterThan(c.apply(to: 0.001), 0)
        }
    }

    func testSaveAndLoad() throws {
        let name = "PressureCurveTests.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertEqual(PressureCurve.load(from: d), .linear)
        let c = PressureCurve.standard.moving(1, toX: 0.3, y: 0.7)
        c.save(to: d)
        XCTAssertEqual(PressureCurve.load(from: d), c)
        // 壊れた設定は使わない
        d.set(Data(#"[{"x":0.9,"y":0},{"x":0.1,"y":5},{"x":0,"y":0}]"#.utf8), forKey: PressureCurve.defaultsKey)
        XCTAssertEqual(PressureCurve.load(from: d), .linear)
    }

    /// 試し描き: やわらかいカーブほどインクが多く、マウスの線はカーブで変わらないこと
    func testTrialShowsCurve() throws {
        var brush = BrushSettings(name: "test")
        brush.size = 12
        func ink(_ curve: PressureCurve, isPen: Bool = true) throws -> Double {
            var s = BrushPreview.trialSample(width: 240, height: 180)
            s.isPen = isPen
            let image = try XCTUnwrap(BrushPreview.trial(brush, strokes: [s], curve: curve, tips: [], width: 240, height: 180, scale: 1,
                                                         color: SIMD3(0, 0, 0)))
            var px = [UInt8](repeating: 255, count: image.width * image.height * 4)
            let ctx = try XCTUnwrap(CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            let r = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            ctx.fill(r)
            ctx.draw(image, in: r)
            return stride(from: 0, to: px.count, by: 4).reduce(0) { $0 + Double(255 - px[$1]) }
        }
        let soft = try ink(.soft), linear = try ink(.linear), hard = try ink(.hard)
        XCTAssertGreaterThan(soft, linear)
        XCTAssertGreaterThan(linear, hard)
        XCTAssertGreaterThan(hard, 0)
        XCTAssertEqual(try ink(.soft, isPen: false), try ink(.hard, isPen: false))
    }
}
