import SwiftUI

public enum ConnectionState: Sendable, Hashable {
    case offline, reconnecting, loading
    case error(String)

    var tone: Tone {
        switch self {
        case .offline, .reconnecting: .caution
        case .loading: .accent
        case .error: .critical
        }
    }
    var title: String {
        switch self {
        case .offline: "You are offline"
        case .reconnecting: "Reconnecting"
        case .loading: "Loading"
        case .error: "Something went wrong"
        }
    }
    var detail: String {
        switch self {
        case .offline: "Changes wait here until the connection is back."
        case .reconnecting: "Trying to reach your Core again."
        case .loading: "Getting the latest from your Core."
        case .error(let message): message
        }
    }
    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .reconnecting: "arrow.triangle.2.circlepath"
        case .loading: "hourglass"
        case .error: "exclamationmark.triangle"
        }
    }
}

/// Connection banner: offline, reconnecting, loading, error. A word and a symbol carry the state; the tint backs them up.
public struct ConnectionBanner: View {
    let state: ConnectionState
    let retry: (() -> Void)?
    @Environment(\.corePalette) private var palette

    public init(_ state: ConnectionState, retry: (() -> Void)? = nil) {
        self.state = state
        self.retry = retry
    }

    public var body: some View {
        let ink = palette.tone(state.tone)
        BannerRow(title: state.title) {
            if state == .loading || state == .reconnecting {
                ProgressView().controlSize(.small).frame(width: ToneGlyph.banner, height: ToneGlyph.banner)
                    .accessibilityHidden(true)
            } else {
                ToneGlyph(symbol: state.symbol, ink: ink, size: ToneGlyph.banner)
            }
        } detail: {
            Text(state.detail).coreFont(size: MacTextSize.body).foregroundStyle(palette.text2)
        } action: {
            if let retry, state != .loading {
                Button("Retry", action: retry).buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
        }
        .foregroundStyle(GlassInk.primary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(state.title). \(state.detail)")
        .accessibilityAddTraits(state == .loading || state == .reconnecting ? .updatesFrequently : [])
    }
}
