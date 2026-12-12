import XCTest
import Testing
import AVFoundation
@testable import SillViewerKit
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
    func testZoomMapsEveryPointToTheRemotePixelUnderIt() {
        let bounds = CGRect(x: 0,y: 0,width: 800,height: 600)
        let video = CGSize(width: 1600,height: 900)  // letterboxed: fit is 800×450 at y 75
        let fit = ViewerGeometry.rect(in: bounds,video: video)
        var zoom = ViewerZoom()
        XCTAssertEqual(zoom.rect(fit: fit,bounds: bounds),fit)
        // The remote pixel under the fingers stays under them through a pinch.
        let fingers = CGPoint(x: 200,y: 150)
        let before = ViewerGeometry.fraction(fingers,rect: fit)!
        zoom.magnify(by: 1,at: fingers,fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.scale,2)
        let zoomed = zoom.rect(fit: fit,bounds: bounds)
        XCTAssertEqual(zoomed.size,CGSize(width: 1600,height: 900))
        let after = ViewerGeometry.fraction(fingers,rect: zoomed)!
        XCTAssertEqual(after.x,before.x,accuracy: 1e-9); XCTAssertEqual(after.y,before.y,accuracy: 1e-9)
        // A click maps to the remote pixel drawn under it: at 2× of a 2× fit every view point is one remote pixel.
        let click = CGPoint(x: 400,y: 300)
        let f = ViewerGeometry.fraction(click,rect: zoomed)!
        XCTAssertEqual(f.x*video.width,(click.x-zoomed.minX)*video.width/zoomed.width,accuracy: 1e-9)
        XCTAssertTrue(zoomed.contains(bounds),"zoomed in, the picture covers the view: no letterbox to click into")
        XCTAssertNotNil(ViewerGeometry.fraction(CGPoint(x: 1,y: 1),rect: zoomed))
    }
    func testZoomClampsScaleAndPan() {
        let bounds = CGRect(x: 0,y: 0,width: 400,height: 300)
        let fit = ViewerGeometry.rect(in: bounds,video: CGSize(width: 400,height: 300))
        var zoom = ViewerZoom()
        zoom.magnify(by: -0.5,at: .zero,fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.scale,1); XCTAssertFalse(zoom.zoomed)
        XCTAssertEqual(zoom.rect(fit: fit,bounds: bounds),fit,"no zooming out past fit")
        for _ in 0..<50 { zoom.magnify(by: 0.5,at: CGPoint(x: 200,y: 150),fit: fit,bounds: bounds) }
        XCTAssertEqual(zoom.scale,ViewerZoom.maxScale)
        // Panning stops at the picture's edges and is not stored past them.
        zoom.pan(dx: 10_000,dy: 10_000,fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.rect(fit: fit,bounds: bounds).origin,.zero)
        zoom.pan(dx: -100,dy: 0,fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.rect(fit: fit,bounds: bounds).minX,-100)
        zoom.pan(dx: -10_000,dy: -10_000,fit: fit,bounds: bounds)
        let r = zoom.rect(fit: fit,bounds: bounds)
        XCTAssertEqual(r.maxX,bounds.maxX); XCTAssertEqual(r.maxY,bounds.maxY)
        XCTAssertEqual(ViewerGeometry.fraction(CGPoint(x: 400,y: 300),rect: r,clamp: true),CGPoint(x: 1,y: 1),"the view's corner is the remote corner")
        // A two-finger double tap goes back to fit, and from fit to 2× about the fingers.
        zoom.toggle(at: .zero,fit: fit,bounds: bounds)
        XCTAssertEqual(zoom,ViewerZoom())
        zoom.toggle(at: CGPoint(x: 400,y: 300),fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.scale,2)
        XCTAssertEqual(zoom.rect(fit: fit,bounds: bounds),CGRect(x: -400,y: -300,width: 800,height: 600))
    }
    func testZoomKeepsAnUnfilledAxisCentred() {
        // A tall window on a wide picture: at 1.5× the picture is still shorter than the view, so it stays centred.
        let bounds = CGRect(x: 0,y: 0,width: 400,height: 800)
        let fit = ViewerGeometry.rect(in: bounds,video: CGSize(width: 400,height: 200))
        var zoom = ViewerZoom()
        zoom.magnify(by: 0.5,at: CGPoint(x: 0,y: 0),fit: fit,bounds: bounds)
        let r = zoom.rect(fit: fit,bounds: bounds)
        XCTAssertEqual(r.midY,bounds.midY); XCTAssertEqual(r.minX,0)
        zoom.pan(dx: 0,dy: 500,fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.rect(fit: fit,bounds: bounds).midY,bounds.midY)
        XCTAssertNil(ViewerGeometry.fraction(CGPoint(x: 10,y: 10),rect: r),"letterbox clicks are still refused")
    }
    func testZoomFollowsTheMouseAtAnEdge() {
        let bounds = CGRect(x: 0,y: 0,width: 400,height: 300)
        let fit = ViewerGeometry.rect(in: bounds,video: CGSize(width: 400,height: 300))
        var zoom = ViewerZoom()
        XCTAssertEqual(zoom.edgeVelocity(at: CGPoint(x: 1,y: 150),fit: fit,bounds: bounds),.zero,"at fit nothing follows")
        zoom.zoom(to: 2,at: CGPoint(x: 200,y: 150),fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.edgeVelocity(at: CGPoint(x: 200,y: 150),fit: fit,bounds: bounds),.zero,"the middle is still")
        // Deeper into the band is faster; the left edge moves the picture right, revealing its left.
        let shallow = zoom.edgeVelocity(at: CGPoint(x: 40,y: 150),fit: fit,bounds: bounds)
        let deep = zoom.edgeVelocity(at: CGPoint(x: 2,y: 150),fit: fit,bounds: bounds)
        XCTAssertGreaterThan(shallow.dx,0); XCTAssertGreaterThan(deep.dx,shallow.dx); XCTAssertEqual(deep.dy,0)
        let corner = zoom.edgeVelocity(at: CGPoint(x: 399,y: 299),fit: fit,bounds: bounds)
        XCTAssertLessThan(corner.dx,0); XCTAssertLessThan(corner.dy,0)
        // Pushing for long enough reaches the picture's edge, and there the push stops.
        for _ in 0..<600 { let v = zoom.edgeVelocity(at: CGPoint(x: 2,y: 150),fit: fit,bounds: bounds); zoom.pan(dx: v.dx/60,dy: v.dy/60,fit: fit,bounds: bounds) }
        XCTAssertEqual(zoom.rect(fit: fit,bounds: bounds).minX,0)
        XCTAssertEqual(zoom.edgeVelocity(at: CGPoint(x: 2,y: 150),fit: fit,bounds: bounds),.zero)
        // The mouse there now points at the picture's left edge: what the host's pointer is moved to.
        XCTAssertEqual(ViewerGeometry.fraction(CGPoint(x: 0,y: 150),rect: zoom.rect(fit: fit,bounds: bounds))?.x,0)
    }
    func testZoomGlidesAfterTheHostsPointer() {
        let bounds = CGRect(x: 0,y: 0,width: 400,height: 300)
        let fit = ViewerGeometry.rect(in: bounds,video: CGSize(width: 400,height: 300))
        var zoom = ViewerZoom()
        zoom.zoom(to: 2,at: CGPoint(x: 0,y: 0),fit: fit,bounds: bounds)  // shows the top-left quarter
        XCTAssertEqual(zoom.followOffset(for: CGPoint(x: 0.25,y: 0.25),fit: fit,bounds: bounds),.zero,"in sight: no pan")
        // The host moves its pointer to the bottom-right corner, out of sight.
        let target = CGPoint(x: 0.95,y: 0.9)
        let offset = zoom.followOffset(for: target,fit: fit,bounds: bounds)
        XCTAssertLessThan(offset.dx,0); XCTAssertLessThan(offset.dy,0)
        // Smoothly: a frame takes a part of the way, never all of it, and never overshoots.
        let step = ViewerZoom.easedStep(offset,dt: 1.0/60)
        XCTAssertLessThan(abs(step.dx),abs(offset.dx)); XCTAssertGreaterThan(abs(step.dx),0)
        var frames = 0
        while zoom.followOffset(for: target,fit: fit,bounds: bounds) != .zero && frames < 300 {
            let s = ViewerZoom.easedStep(zoom.followOffset(for: target,fit: fit,bounds: bounds),dt: 1.0/60)
            zoom.pan(dx: s.dx,dy: s.dy,fit: fit,bounds: bounds); frames += 1
        }
        XCTAssertGreaterThan(frames,3); XCTAssertLessThan(frames,120,"settles within two seconds")
        let r = zoom.rect(fit: fit,bounds: bounds)
        let q = CGPoint(x: r.minX+target.x*r.width,y: r.minY+target.y*r.height)
        XCTAssertTrue(bounds.contains(q),"the host's pointer is in sight")
        // At the picture's corner there is nothing more to show: the follow stops rather than chasing.
        zoom.pan(dx: -10_000,dy: -10_000,fit: fit,bounds: bounds)
        XCTAssertEqual(zoom.followOffset(for: CGPoint(x: 1,y: 1),fit: fit,bounds: bounds),.zero)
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
            let expected: SillLane = [0,1,44].contains(kind) ? .video : kind == 43 ? .audio : [3,4,5,34].contains(kind) ? .bulk : [8,26,28,45].contains(kind) ? .input : .control
            XCTAssertEqual(SillLane.routing(value), expected)
        }
    }
}

@Test func heldKeysKeepSentMapping() {
    var keys = ViewerKeys()
    #expect(keys.key(0xE3, down: true, flags: 0, host: .macos, mode: .shortcuts) == [.key(hidUsage: 0xE3, down: true, modifiers: 0)])
    #expect(keys.key(0xE3, down: false, flags: 0, host: .windows, mode: .shortcuts) == [.key(hidUsage: 0xE3, down: false, modifiers: 0)])
    _ = keys.key(0xE3, down: true, flags: 0, host: .windows, mode: .shortcuts)
    #expect(keys.release() == [.key(hidUsage: 0xE0, down: false, modifiers: 0)])
    #expect(keys.release().isEmpty)
}

@Test func sideModifiersAfterRelease() {
    var keys = ViewerKeys()
    _ = keys.flagsChanged(0xE1, flags: 0x20002, host: .macos, mode: .exact)
    _ = keys.release()
    #expect(keys.flagsChanged(0xE5, flags: 0x20006, host: .macos, mode: .exact) == [.key(hidUsage: 0xE5, down: true, modifiers: 0x20000)])
    #expect(keys.flagsChanged(0xE1, flags: 0x20004, host: .macos, mode: .exact).isEmpty)
    #expect(keys.flagsChanged(0xE5, flags: 0, host: .macos, mode: .exact) == [.key(hidUsage: 0xE5, down: false, modifiers: 0)])
    #expect(keys.release().isEmpty)
}

@Test func capsLockPulsesAcrossFocusLoss() {
    var keys = ViewerKeys()
    for flags: UInt64 in [0x10000, 0] {
        #expect(keys.flagsChanged(57, flags: flags, host: .macos, mode: .exact) == [
            .key(hidUsage: 57, down: true, modifiers: flags), .key(hidUsage: 57, down: false, modifiers: flags)])
        #expect(keys.release().isEmpty)
    }
}

@Test func modifierMasking() {
    #expect(ShortcutMap.key(4, modifiers: .max, host: .macos, mode: .exact).modifiers == 0x1F0000)
    #expect(ShortcutMap.key(4, modifiers: 0x100108, host: .windows, mode: .shortcuts).modifiers == 0x40000)
}

@Test func scrollScalingAndZeroSuppression() {
    let size = CGSize(width: 100, height: 200)
    #expect(ViewerScroll.delta(dx: 0, dy: 0, precise: true, size: size) == nil)
    #expect(ViewerScroll.delta(dx: 1, dy: -1, precise: false, size: size) == CGPoint(x: 0.2, y: -0.1))
    #expect(ViewerScroll.delta(dx: 1, dy: -1, precise: true, size: size) == CGPoint(x: 0.01, y: -0.005))
    #expect(ViewerScroll.boundaries(phase: 32, momentum: 0).isEmpty)
}

@Test func headlessDecoderRecreatesSessionAfterError() throws {
    var creations = 0, invalidations = 0, attempts = 0, pictures = 0
    var image: CVPixelBuffer?
    #expect(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &image) == noErr)
    let decoder = VideoDecoder(makeSession: { _ in
        creations += 1
        return VideoDecoder.Session(decode: { _ in
            attempts += 1
            return (attempts > 1, attempts > 1 ? image : nil)
        }, invalidate: { invalidations += 1 })
    })
    decoder.headless = true
    decoder.onPictureBack = { pictures += 1 }
    var format: CMVideoFormatDescription?
    #expect(CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 16, height: 16, extensions: nil, formatDescriptionOut: &format) == noErr)
    decoder.applyFormat(try #require(format))
    decoder.enqueue(Data([0,0,0,1,1]), keyframe: true)
    #expect(invalidations == 1)
    decoder.enqueue(Data([0,0,0,1,1]), keyframe: false)
    #expect(attempts == 1)
    decoder.enqueue(Data([0,0,0,1,1]), keyframe: true)
    #expect(creations == 2 && attempts == 2 && pictures == 1)
    decoder.apply(ParameterSets(nalUnitHeaderLength: 4, sets: []))
    #expect(decoder.format == nil)
}

@Test(arguments: [(UInt16(0xE0), UInt64(0x1)), (0xE1, 0x2), (0xE5, 0x4),
                  (0xE3, 0x8), (0xE7, 0x10), (0xE2, 0x20), (0xE6, 0x40), (0xE4, 0x2000)])
func deviceModifierSides(pair: (UInt16, UInt64)) {
    var keys = ViewerKeys()
    let (usage, mask) = pair
    let aggregate = MacHID.modifierBit(usage)
    #expect(keys.flagsChanged(usage, flags: aggregate | mask, host: .macos, mode: .exact) == [
        .key(hidUsage: usage, down: true, modifiers: aggregate)])
    // The other side can keep the aggregate flag set after this side is released.
    #expect(keys.flagsChanged(usage, flags: aggregate, host: .macos, mode: .exact) == [
        .key(hidUsage: usage, down: false, modifiers: aggregate)])
    #expect(keys.release().isEmpty)
}

@Test func rejectedParameterSetsClearStaleFormat() throws {
    let decoder = VideoDecoder()
    var format: CMVideoFormatDescription?
    #expect(CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 16, height: 16, extensions: nil, formatDescriptionOut: &format) == noErr)
    decoder.applyFormat(try #require(format))
    var failures = 0
    decoder.onFailure = { failures += 1 }
    // Pass the structural checks, but fail CoreMedia's parameter-set parser.
    decoder.apply(ParameterSets(nalUnitHeaderLength: 4, sets: [Data([1]), Data([2]), Data([3])]))
    #expect(decoder.format == nil && failures == 1)
}
