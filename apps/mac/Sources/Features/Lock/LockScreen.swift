import AinkradUI
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// The lock screen (mockup `Designs/rebuild/lock/index.html` v2, variant B): straight on the frosted desktop, no card.
/// The date, the sensor (Touch ID reads in it), "Ainkrad is locked", the password field with the cursor in it, and one
/// line of reassurance. Nothing to press first.
struct LockScreen: View {
    @Environment(LockModel.self) private var lock

    var body: some View {
        @Bindable var lock = lock
        ZStack {
            Rectangle().fill(GlassInk.adaptive(.black.opacity(0.32), day: .white.opacity(0.42)))
                .ignoresSafeArea().accessibilityHidden(true)
            VStack(spacing: Space.s5) {
                TimelineView(.everyMinute) { context in
                    Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()))
                        .coreFont(size: MacTextSize.row).foregroundStyle(GlassInk.secondary)
                }
                CoreSensorTile(sensor, refusals: lock.refusedFingers) {
                    if lock.hasSensor, let reader = lock.reader {
                        TouchIDReader(context: reader).id(ObjectIdentifier(reader))
                    } else {
                        Image(systemName: lock.hasSensor ? "touchid" : "lock")
                            .coreFont(size: 52, weight: .light).foregroundStyle(GlassInk.primary)
                    }
                }
                .accessibilityLabel(lock.hasSensor ? "Touch ID: touch the sensor" : "Locked")
                Text(lock.state == .opening ? "Welcome back" : "Ainkrad is locked")
                    .coreFont(size: MacTextSize.greeting, weight: .bold)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
                CorePasswordField(placeholder, text: $lock.password, refusals: lock.wrongPasswords) {
                    Task { await lock.submit() }
                }
                .disabled(lock.state != .locked)
                Text(message ?? " ").coreFont(size: MacTextSize.detail)
                    .foregroundStyle(message == nil ? .clear : GlassInk.amberInk)
                    .contentTransition(.opacity)
                Label("Your AI Sessions keep running while it's locked.", systemImage: "clock")
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
            .offset(y: -Space.s8)
            .opacity(lock.state == .opening ? 0 : 1)
            .animation(Motion.out(Motion.move).delay(0.35), value: lock.state)
        }
        .keepsFullScreenLights()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ainkrad is locked")
        // Touch ID listens while the lock shows and Ainkrad is in front; it starts again when Ainkrad comes back. Keyed
        // on `locked` (opening too), so an accepted read isn't cancelled while the lock lifts.
        .task(id: lock.locked && lock.inFront) {
            guard lock.state == .locked, lock.inFront else { return }
            await lock.listen()
        }
    }

    private var sensor: CoreSensorState {
        switch lock.state {
        case .opening: .accepted
        case .locked where lock.problem == .notRecognised: .refused
        default: .listening
        }
    }

    private var placeholder: String { lock.hasSensor ? "Touch ID or enter your password" : "Enter your password" }

    private var message: String? {
        switch lock.problem {
        case .notRecognised: "Not recognised. Try again or enter your password."
        case .wrongPassword: "Wrong password."
        case .touchIDOff: "Touch ID is off until you enter your password."
        case nil: nil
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
