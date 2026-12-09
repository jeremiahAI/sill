import XCTest
import StreamProtocol
import SillClientCore

final class ViewerInputTests: XCTestCase {
    func testPhysicalKeys() {
        let expected: [UInt16: UInt16] = [0:4,8:6,12:20,13:26,14:8,15:21,16:28,17:23,18:30,19:31,20:32,21:33,22:35,23:34,24:46,25:38,26:36,27:45,28:37,29:39,30:48,33:47,36:40,42:49,48:43,49:44,50:53,51:42,53:41,54:231,55:227,56:225,58:226,59:224,60:229,61:230,62:228,64:108,76:88,82:98,96:62,122:58,123:80,124:79,125:81,126:82]
        for (code, usage) in expected { XCTAssertEqual(MacHID.usage(code), usage, "key \(code)") }
        XCTAssertNil(MacHID.usage(255))
        XCTAssertEqual(Set(MacHID.table.values).count, MacHID.table.count)
    }
    func testEveryFunctionKeyAndModifier() {
        let codes: [UInt16] = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
        for (i, code) in codes.enumerated() { XCTAssertEqual(MacHID.usage(code), UInt16(i < 12 ? 58+i : 104+i-12)) }
        for (code, usage): (UInt16, UInt16) in [(59,224),(56,225),(58,226),(55,227),(62,228),(60,229),(61,230),(54,231)] {
            XCTAssertEqual(MacHID.usage(code),usage)
            XCTAssertNotEqual(MacHID.modifierBit(usage),0)
        }
    }
    func testShortcutCombinations() {
        for client in ShortcutMap.OS.allCases { for host in ShortcutMap.OS.allCases { for mode in ShortcutMap.Mode.allCases {
            let swap = client != host && mode == .shortcuts
            let control: UInt64 = 1 << 18, gui: UInt64 = 1 << 20
            for (flags, swapped) in [(control,gui),(gui,control),(control|gui,control|gui),(UInt64(1 << 19),UInt64(1 << 19)),(UInt64((1 << 16)|(1 << 17)),UInt64((1 << 16)|(1 << 17)))] {
                XCTAssertEqual(ShortcutMap.key(6,modifiers: flags,client: client,host: host,mode: mode).modifiers,swap ? swapped : flags)
            }
            for (usage, other): (UInt16, UInt16) in [(0xE0,0xE3),(0xE4,0xE7),(0xE3,0xE0),(0xE7,0xE4),(0xE2,0xE2),(6,6)] {
                let result = ShortcutMap.key(usage, modifiers: (1 << 20) | (1 << 19), client: client, host: host, mode: mode)
                XCTAssertEqual(result.usage, swap ? other : usage)
                XCTAssertEqual(result.modifiers, (swap ? 1 << 18 : 1 << 20) | (1 << 19))
            }
        } } }
    }
    func testLetterbox() {
        let rect = ViewerGeometry.rect(in: CGRect(x: 0,y: 0,width: 100,height: 100), video: CGSize(width: 200,height: 100))
        XCTAssertEqual(rect, CGRect(x: 0,y: 25,width: 100,height: 50))
        XCTAssertNil(ViewerGeometry.fraction(CGPoint(x: 50,y: 10), rect: rect))
        XCTAssertEqual(ViewerGeometry.fraction(CGPoint(x: 25,y: 62.5), rect: rect), CGPoint(x: 0.25,y: 0.75))
        XCTAssertEqual(ViewerGeometry.fraction(CGPoint(x: 120,y: 100), rect: rect, clamp: true), CGPoint(x: 1,y: 1))
        let portrait = ViewerGeometry.rect(in: CGRect(x: 10,y: 20,width: 200,height: 100),video: CGSize(width: 100,height: 200))
        XCTAssertEqual(portrait,CGRect(x: 85,y: 20,width: 50,height: 100))
        XCTAssertNil(ViewerGeometry.fraction(CGPoint(x: 20,y: 50),rect: portrait))
        XCTAssertEqual(ViewerGeometry.fraction(CGPoint(x: 110,y: 70),rect: portrait),CGPoint(x: 0.5,y: 0.5))
        XCTAssertNil(ViewerGeometry.fraction(.zero,rect: .zero))
    }
    func testScroll() {
        XCTAssertEqual(ViewerScroll.boundaries(phase: 0,momentum: 0), [])
        XCTAssertEqual(ViewerScroll.boundaries(phase: 1,momentum: 0), [.began])
        XCTAssertEqual(ViewerScroll.boundaries(phase: 4,momentum: 4), [])
        XCTAssertEqual(ViewerScroll.boundaries(phase: 8,momentum: 1), [.ended,.momentumBegan])
        XCTAssertEqual(ViewerScroll.boundaries(phase: 16,momentum: 16), [.ended,.momentumEnded])
        XCTAssertEqual(ScrollDirection.factor(.trackpad,reversed: true), 1)
    }
    func testLanes() {
        for kind in UInt8(0)...UInt8(255) {
            guard let value = StreamMessageKind(rawValue: kind) else { continue }
            let expected: SillLane = [0,1,44].contains(kind) ? .video : kind == 43 ? .audio : (2...5).contains(kind) ? .bulk : [8,26,27,28].contains(kind) ? .input : .control
            XCTAssertEqual(SillLane.routing(value), expected)
        }
    }
}
