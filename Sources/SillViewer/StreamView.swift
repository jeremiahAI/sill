import AppKit
import AVFoundation
import SillClientCore
import StreamProtocol

final class StreamView: NSView, NSTextInputClient {
    let client: SillClient
    let video = AVSampleBufferDisplayLayer()
    let decoder = VideoDecoder()
    private let remoteCursor = CALayer()
    private var lastViewport: Viewport?
    private var videoSize = CGSize.zero
    private var cursor = NSCursor.arrow
    private var pointer: CGPoint?
    private var held = Set<UInt16>()
    private var pendingTextKey: NSEvent?
    private var composing = false
    private var markedSelection = NSRange(location: 0,length: 0)
    private var marked = NSAttributedString(string: "")
    private let banner = NSTextField(labelWithString: "")
    private var focusObserver: NSObjectProtocol?
    private var flushObserver: NSObjectProtocol?
    private var observer: NSObjectProtocol?
    private var recoveryTimer: Timer?
    private var recovery = KeyframeRecovery()
    var exact = false { willSet { if newValue != exact { releaseKeys() } } }
    var captureReleased: (() -> Void)?
    var captureWanted = false { didSet { if oldValue != captureWanted { updateCapture() } } }
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var monitor: Any?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    init(client: SillClient) {
        self.client = client
        super.init(frame: .zero)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor
        video.videoGravity = .resizeAspect; layer?.addSublayer(video)
        remoteCursor.zPosition = 10; layer?.addSublayer(remoteCursor)
        banner.textColor = .systemOrange; banner.isHidden = true; addSubview(banner)
        decoder.onSample = { [weak self] sample in
            guard let self else { return }
            if self.video.status == .failed || self.video.requiresFlushToResumeDecoding {
                self.video.flush(); self.decoder.interrupted(); return
            }
            self.video.enqueue(sample)
        }
        decoder.onSize = { [weak self] size in self?.videoSize = size; self?.client.reportVideoSize(size); self?.needsLayout = true }
        decoder.onFailure = { [weak self] in self?.recovery.interrupted(now: ProcessInfo.processInfo.systemUptime) }
        decoder.onPictureBack = { [weak self] in self?.recovery.pictureBack(now: ProcessInfo.processInfo.systemUptime, active: true) }
        client.onParameterSets = { [weak self] sets in DispatchQueue.main.async { self?.decoder.apply(sets) } }
        client.onFrame = { [weak self] data,key in DispatchQueue.main.async {
            self?.decoder.enqueue(data,keyframe: key)
        } }
        client.onBlank = { [weak self] in DispatchQueue.main.async { self?.video.flushAndRemoveImage(); self?.decoder.blank() } }
        client.onCursor = { [weak self] shape in
            guard let self else { return }
            let fallback = NSCursor.arrow
            let image = shape.flatMap { NSImage(data: $0.imageData) } ?? fallback.image
            let size = shape?.size ?? image.size
            let hotspot = shape?.hotspot ?? fallback.hotSpot
            image.size = size
            self.cursor = NSCursor(image: image,hotSpot: hotspot)
            self.remoteCursor.contents = image.cgImage(forProposedRect: nil,context: nil,hints: nil)
            self.remoteCursor.bounds.size = size
            if size.width > 0, size.height > 0 {
                self.remoteCursor.anchorPoint = CGPoint(x: hotspot.x/size.width,y: hotspot.y/size.height)
            }
            self.window?.invalidateCursorRects(for: self)
        }
        client.onPointer = { [weak self] p in self?.pointer = p; self?.needsLayout = true }
        observer = NotificationCenter.default.addObserver(forName: .AVSampleBufferDisplayLayerFailedToDecode,object: video,queue: .main) { [weak self] _ in
            self?.video.flush(); self?.decoder.interrupted()
        }
        flushObserver = NotificationCenter.default.addObserver(forName: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,object: video,queue: .main) { [weak self] _ in
            guard let self, self.video.requiresFlushToResumeDecoding else { return }
            self.video.flush(); self.decoder.interrupted()
        }
        recoveryTimer = Timer.scheduledTimer(withTimeInterval: 1,repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.captureWanted && self.tap == nil && AXIsProcessTrusted() { self.updateCapture() }
            let now = ProcessInfo.processInfo.systemUptime
            if case .askNow = self.recovery.consider(now: now, active: true, streaming: self.client.state.connected && self.client.state.activeSource != .none,
                wait: KeyframeRecovery.answerWait(worstRttMs: self.client.state.stats?.rttMaxMs)) { self.client.requestKeyframe() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.keyUp,.flagsChanged]) { [weak self] event in
            guard let self, self.captureWanted, self.window?.isKeyWindow == true, self.tap == nil else { return event }
            self.keyboard(event); return nil
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unsupported") }
    func stop() {
        releaseKeys(); removeTap(); recoveryTimer?.invalidate()
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }; focusObserver = nil
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil
        if let flushObserver { NotificationCenter.default.removeObserver(flushObserver) }; flushObserver = nil
        client.onFrame = nil; client.onParameterSets = nil; client.onBlank = nil; client.onCursor = nil; client.onPointer = nil
    }
    override func viewDidMoveToWindow() {
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,object: window,queue: .main) { [weak self] _ in self?.releaseKeys() }
        window?.acceptsMouseMovedEvents = true; window?.makeFirstResponder(self)
    }
    override func layout() {
        super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true)
        video.frame = bounds
        banner.frame = CGRect(x: 12,y: 12,width: max(0,bounds.width-24),height: 24)
        let rect = ViewerGeometry.rect(in: bounds,video: videoSize)
        remoteCursor.isHidden = pointer == nil
        if let p = pointer { remoteCursor.position = CGPoint(x: rect.minX+p.x*rect.width,y: rect.minY+p.y*rect.height) }
        CATransaction.commit()
        sendViewport()
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); sendViewport() }
    private func sendViewport() {
        let scale = window?.backingScaleFactor ?? 1
        let screenSize = window?.screen?.frame.size ?? bounds.size
        remoteCursor.contentsScale = scale
        if let viewport = ViewportBounds.held(Viewport(width: bounds.width,height: bounds.height,scale: nil,localCursor: true,fps: 60,
            screen: ViewportScreen(pixelWidth: Int(screenSize.width*scale),pixelHeight: Int(screenSize.height*scale),scale: scale,phone: false))) {
            guard viewport != lastViewport else { return }
            lastViewport = viewport
            client.sendViewport(viewport)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,options: [.activeInKeyWindow,.inVisibleRect,.mouseMoved,.cursorUpdate],owner: self,userInfo: nil))
    }
    override func resetCursorRects() { addCursorRect(ViewerGeometry.rect(in: bounds,video: videoSize),cursor: cursor) }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    private func point(_ event: NSEvent,clamp: Bool = false) -> CGPoint? {
        ViewerGeometry.fraction(convert(event.locationInWindow,from: nil),rect: ViewerGeometry.rect(in: bounds,video: videoSize),clamp: clamp)
    }
    private func mouse(_ event: NSEvent,_ action: PointerAction) {
        window?.makeFirstResponder(self)
        guard let p = point(event,clamp: action == .leftUp || action == .rightUp || event.type == .leftMouseDragged || event.type == .rightMouseDragged) else { return }
        client.sendInput(.pointer(action,x: p.x,y: p.y))
    }
    override func mouseMoved(with e: NSEvent) { mouse(e,.move) }
    override func mouseDragged(with e: NSEvent) { mouse(e,.move) }
    override func rightMouseDragged(with e: NSEvent) { mouse(e,.move) }
    override func mouseDown(with e: NSEvent) { mouse(e,.leftDown) }
    override func mouseUp(with e: NSEvent) { mouse(e,.leftUp) }
    override func rightMouseDown(with e: NSEvent) { mouse(e,.rightDown) }
    override func rightMouseUp(with e: NSEvent) { mouse(e,.rightUp) }
    override func scrollWheel(with e: NSEvent) {
        guard let p = point(e), videoSize.width > 0 else { return }
        let rect = ViewerGeometry.rect(in: bounds,video: videoSize)
        let phases = ViewerScroll.boundaries(phase: e.phase.rawValue,momentum: e.momentumPhase.rawValue)
        // A lift and momentum can share one NSEvent: end the fingers before starting momentum.
        let transitioning = phases.contains(.ended) && phases.contains(.momentumBegan)
        if transitioning { client.sendInput(.scrollGesture(.ended,x: p.x,y: p.y)) }
        for phase in phases where phase == .began || phase == .momentumBegan { client.sendInput(.scrollGesture(phase,x: p.x,y: p.y)) }
        let factor = ScrollDirection.factor(e.hasPreciseScrollingDeltas ? .trackpad : .wheel,reversed: false)
        client.sendInput(.scroll(x: p.x,y: p.y,dx: e.scrollingDeltaX/rect.width*factor,dy: e.scrollingDeltaY/rect.height*factor))
        for phase in phases where (phase == .ended && !transitioning) || phase == .momentumEnded { client.sendInput(.scrollGesture(phase,x: p.x,y: p.y)) }
    }
    override func keyDown(with e: NSEvent) { keyboard(e) }
    override func keyUp(with e: NSEvent) { keyboard(e) }
    override func flagsChanged(with e: NSEvent) { keyboard(e) }
    func keyboard(_ e: NSEvent) {
        if captureWanted, e.modifierFlags.contains([.control,.option]) {
            captureWanted = false; captureReleased?(); return
        }
        if e.type == .systemDefined {
            // Apple's auxiliary Mission Control/Launchpad keys arrive as NX_SYSDEFINED.
            let auxiliary = (e.data1 >> 16) & 0xffff
            let down = ((e.data1 >> 8) & 0xff) == 0xA
            if down {
                if auxiliary == 160 { client.missionControl() }
                if auxiliary == 131 { client.showApps() }
            }
            return
        }
        if e.keyCode == 160 || e.keyCode == 131 {
            if e.type == .keyDown {
                if e.keyCode == 160 { client.missionControl() } else { client.showApps() }
            }
            return
        }
        guard let usage = MacHID.usage(e.keyCode) else { return }
        let down: Bool
        if e.type == .flagsChanged {
            let bit = MacHID.modifierBit(usage)
            down = bit == 1 << 16 ? e.modifierFlags.contains(.capsLock) : !held.contains(usage) && UInt64(e.modifierFlags.rawValue) & bit != 0
        } else { down = e.type == .keyDown }
        // The text system must see the initial keystroke too: IMEs often start with ASCII.
        if e.type == .keyDown, !e.modifierFlags.contains(.command), !e.modifierFlags.contains(.control),
           hasMarkedText() || e.characters?.unicodeScalars.allSatisfy({ $0.value < 0xF700 || $0.value > 0xF8FF }) == true {
            pendingTextKey = e; composing = hasMarkedText()
            interpretKeyEvents([e]); pendingTextKey = nil; return
        }
        if !down && !held.contains(usage) && e.type != .flagsChanged { return }
        sendKey(usage, down: down, flags: UInt64(e.modifierFlags.rawValue))
    }
    private func sendKey(_ usage: UInt16, down: Bool, flags: UInt64) {
        if down { held.insert(usage) } else { held.remove(usage) }
        let mapped = ShortcutMap.key(usage,modifiers: flags,host: .init(rawValue: client.state.hostOS) ?? .macos,mode: exact ? .exact : .shortcuts)
        client.sendInput(.key(hidUsage: mapped.usage,down: down,modifiers: mapped.modifiers))
    }
    private func releaseKeys() {
        for usage in held {
            let mapped = ShortcutMap.key(usage,modifiers: 0,host: .init(rawValue: client.state.hostOS) ?? .macos,mode: exact ? .exact : .shortcuts)
            client.sendInput(.key(hidUsage: mapped.usage,down: false,modifiers: 0))
        }
        held.removeAll()
    }
    override func resignFirstResponder() -> Bool { releaseKeys(); return super.resignFirstResponder() }
    private func updateCapture() {
        removeTap()
        guard captureWanted else { releaseKeys(); banner.isHidden = true; return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { fallback(); return }
        let keyMask = [CGEventType.keyDown,.keyUp,.flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let mask = keyMask | (CGEventMask(1) << 14) // NX_SYSDEFINED has no public CGEventType case.
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap,place: .headInsertEventTap,options: .defaultTap,eventsOfInterest: mask,callback: { _,type,event,info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let view = Unmanaged<StreamView>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = view.tap { CGEvent.tapEnable(tap: tap,enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard view.captureWanted, view.window?.isKeyWindow == true else { return Unmanaged.passUnretained(event) }
            if let native = NSEvent(cgEvent: event) { view.keyboard(native) }
            return nil
        },userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { fallback(); return }
        tapSource = CFMachPortCreateRunLoopSource(nil,tap,0)
        CFRunLoopAddSource(CFRunLoopGetMain(),tapSource,.commonModes)
        CGEvent.tapEnable(tap: tap,enable: true); banner.isHidden = true
    }
    private func fallback() {
        banner.stringValue = "Allow Accessibility in System Settings to capture system shortcuts. Local keys only."
        banner.isHidden = false
    }
    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap,enable: false); CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(),tapSource,.commonModes) }
        tap = nil; tapSource = nil
    }
    func insertText(_ string: Any,replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String ?? "")
        if !composing, let event = pendingTextKey, let usage = MacHID.usage(event.keyCode) {
            sendKey(usage, down: true, flags: UInt64(event.modifierFlags.rawValue))
        } else { client.sendInput(.text(text)) }
        unmarkText()
    }
    func setMarkedText(_ string: Any,selectedRange: NSRange,replacementRange: NSRange) {
        composing = true
        markedSelection = selectedRange
        marked = (string as? NSAttributedString) ?? NSAttributedString(string: string as? String ?? "")
    }
    func unmarkText() { marked = NSAttributedString(string: "") }
    func selectedRange() -> NSRange { hasMarkedText() ? markedSelection : NSRange(location: 0,length: 0) }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0,length: marked.length) : NSRange(location: NSNotFound,length: 0) }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange,actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.location != NSNotFound, range.location <= marked.length,
              range.length <= marked.length-range.location else { return nil }
        actualRange?.pointee = range
        return marked.attributedSubstring(from: range)
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange,actualRange: NSRangePointer?) -> NSRect { window?.convertToScreen(convert(bounds,to: nil)) ?? .zero }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    override func doCommand(by selector: Selector) {
        if let event = pendingTextKey, let usage = MacHID.usage(event.keyCode) {
            sendKey(usage, down: true, flags: UInt64(event.modifierFlags.rawValue))
        }
    }
}
