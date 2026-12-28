import AinkradUI
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// The lock screen, laid out as the Mac's own: the time large at the top, the way in at the centre (sensor, a welcome,
/// the password field with the cursor in it, one line that guides or explains), and the reassurance at the foot.
/// Straight on the frosted desktop, no card; nothing to press first.
struct LockScreen: View {
    @Environment(LockModel.self) private var lock

    /// The clock reads across the room, as the Mac's lock screen does.
    private static let clockSize: CGFloat = 76

    var body: some View {
        ZStack {
            Rectangle().fill(GlassInk.adaptive(.black.opacity(0.32), day: .white.opacity(0.42)))
                .ignoresSafeArea().accessibilityHidden(true)
            VStack(spacing: 0) {
                clock.padding(.top, Space.s8 * 2)
                Spacer(minLength: Space.s6)
                wayIn
                Spacer(minLength: Space.s6)
                Text("Your AI Sessions keep working while Ainkrad is locked.")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    .padding(.bottom, Space.s8)
            }
        }
        .keepsFullScreenLights()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ainkrad is locked")
        // Touch ID listens while the lock shows and Ainkrad is in front; it starts again when Ainkrad comes back. Keyed
        // on `locked` (opening too), so an accepted read isn't cancelled while the lock lifts.
        .task(id: ListenKey(locked: lock.locked, inFront: lock.inFront, wakes: lock.wakes)) {
            guard lock.state == .locked, lock.inFront else { return }
            await lock.listen()
        }
    }

    private var clock: some View {
        TimelineView(.everyMinute) { context in
            VStack(spacing: Space.s1) {
                Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .coreFont(size: MacTextSize.large, weight: .medium).foregroundStyle(GlassInk.secondary)
                Text(context.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                    .coreFont(size: Self.clockSize, weight: .semibold).foregroundStyle(GlassInk.primary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var wayIn: some View {
        @Bindable var lock = lock
        return VStack(spacing: Space.s4) {
            CoreSensorTile(sensor, refusals: lock.refusedFingers, size: 112) {
                if lock.hasSensor {
                    SensorView(reader: lock.reader)
                } else {
                    Image(systemName: "lock")
                        .coreFont(size: 44, weight: .light).foregroundStyle(GlassInk.primary)
                }
            }
            .accessibilityLabel(lock.hasSensor ? "Touch ID: touch the sensor" : "Locked")
            .padding(.bottom, Space.s2)
            Text(ShellModel.firstName.map { "Welcome back, \($0)" } ?? "Welcome back")
                .coreFont(size: MacTextSize.greeting, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
            CorePasswordField("Password", text: $lock.password, refusals: lock.wrongPasswords) {
                Task { await lock.submit() }
            }
            .disabled(lock.state != .locked || lock.checking)
            Text(line).coreFont(size: MacTextSize.body)
                .foregroundStyle(lock.problem == nil ? GlassInk.secondary : GlassInk.amberInk)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
                .animation(Motion.out(Motion.ui), value: line)
        }
    }

    private var sensor: CoreSensorState {
        // Opened stays opened while the lock fades out: no flash back to the fingerprint.
        switch lock.state {
        case .opening, .open: .accepted
        case .locked where lock.problem == .notRecognised: .refused
        default: .listening
        }
    }

    /// One line under the field: how to get in, or what went wrong and what to do next.
    private var line: String {
        if lock.state != .locked { return "Opening Ainkrad…" }
        switch lock.problem {
        case .notRecognised: return "That fingerprint didn't match. Try again, or type your password."
        case .wrongPassword: return "That password didn't work. Give it another try."
        case .touchIDOff: return "Touch ID is resting. Type your password to continue."
        case nil:
            return lock.hasSensor
                ? "Touch the sensor, or type your Mac password." : "Type your Mac password to continue."
        }
    }
}

/// What restarts listening: the lock showing, Ainkrad coming to the front, the Mac waking.
private struct ListenKey: Hashable {
    let locked: Bool
    let inFront: Bool
    let wakes: Int
}

/// The fingerprint: ours until the system's view has had time to draw its own (it is blank for a moment after a read
/// starts, longer after the Mac wakes), then the system's, which reads the finger.
private struct SensorView: View {
    let reader: LAContext?
    @State private var systemShows = false

    var body: some View {
        ZStack {
            if let reader {
                TouchIDReader(context: reader).id(ObjectIdentifier(reader))
                    .opacity(systemShows ? 1 : 0.01)  // in the window from the start, so the read runs
            }
            Image(systemName: "touchid")
                .coreFont(size: 44, weight: .light).foregroundStyle(GlassInk.primary)
                .opacity(systemShows ? 0 : 1)
        }
        .task(id: reader.map(ObjectIdentifier.init)) {
            systemShows = false
            guard reader != nil else { return }
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(Motion.out(Motion.ui)) { systemShows = true }
        }
    }
}

/// The system's Touch ID view: the finger is read inside it, not in a sheet, while `context` is evaluated. It draws its
/// fingerprint edge to edge and asks for 128 points, so it sits in a holder that sets its frame: an eighth of the tile
/// is left free on each side.
private struct TouchIDReader: NSViewRepresentable {
    let context: LAContext
    func makeNSView(context: Context) -> Holder {
        Holder(LAAuthenticationView(context: self.context, controlSize: .large))
    }
    func updateNSView(_ nsView: Holder, context: Context) {}

    final class Holder: NSView {
        private let reader: NSView
        init(_ reader: NSView) {
            self.reader = reader
            super.init(frame: .zero)
            reader.translatesAutoresizingMaskIntoConstraints = true
            addSubview(reader)
        }
        required init?(coder: NSCoder) { nil }
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
        }
        override func layout() {
            super.layout()
            reader.frame = bounds.insetBy(dx: bounds.width * 0.12, dy: bounds.height * 0.12)
        }
    }
}
