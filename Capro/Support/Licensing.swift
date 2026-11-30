import AppKit
import Foundation
import SwiftUI

/// Capro pricing: a 7-day free trial with everything, then one plan, $19 lifetime (pay once, no subscription).
///
/// The trial start is kept in the Keychain (it survives deleting and reinstalling the app) and in the app's
/// settings; the earliest of the two wins. Moving the Mac's clock backwards does not add trial days.
@MainActor
final class Licensing: ObservableObject {
    static let shared = Licensing()

    static let trialDays = 7
    static let price = "$19"

    /// The checkout page. nil = real payments are not connected yet: the Buy button then opens the
    /// pricing section of the website, which says buying opens soon.
    static let checkoutURL: URL? = nil
    static let pricingURL = URL(string: "https://fazinflo28.github.io/capro/#pricing")!

    /// The app only locks after the trial once people can actually pay. Locking with no way to buy would
    /// leave everyone stuck. This turns on by itself as soon as `checkoutURL` is set.
    static var enforcesLock: Bool { checkoutURL != nil }

    @Published private(set) var isLicensed: Bool
    @Published private(set) var trialStart: Date
    @Published private(set) var now = Date()
    @Published var activationMessage: String?
    @Published var activating = false

    private static let startKey = "license.trialStart"
    private static let seenKey = "license.lastSeen"
    private static let licenseKey = "license.key"
    private var timer: Timer?

    private init() {
        let defaults = UserDefaults.standard
        let fromKeychain = Keychain.get(Self.startKey).flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        let fromDefaults = (defaults.object(forKey: Self.startKey) as? Double).map(Date.init(timeIntervalSince1970:))
        let start = [fromKeychain, fromDefaults].compactMap { $0 }.min() ?? Date()
        trialStart = start
        isLicensed = Keychain.get(Self.licenseKey)?.isEmpty == false
        Keychain.set(String(start.timeIntervalSince1970), for: Self.startKey)
        defaults.set(start.timeIntervalSince1970, forKey: Self.startKey)
        tick()
        // Re-check every 10 minutes so a trial that ends while Capro is open is noticed.
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in
            Task { @MainActor in Licensing.shared.tick() }
        }
    }

    /// Current time, never earlier than the last time Capro saw (clock moved back = no extra days).
    private func tick() {
        let defaults = UserDefaults.standard
        let lastSeen = (defaults.object(forKey: Self.seenKey) as? Double).map(Date.init(timeIntervalSince1970:)) ?? .distantPast
        let current = max(Date(), lastSeen)
        defaults.set(current.timeIntervalSince1970, forKey: Self.seenKey)
        now = current
    }

    var trialEnd: Date { trialStart.addingTimeInterval(Double(Self.trialDays) * 86_400) }

    /// Whole days left in the trial (rounded up, so the first day shows 7).
    var daysLeft: Int {
        let seconds = trialEnd.timeIntervalSince(now)
        return seconds <= 0 ? 0 : Int((seconds / 86_400).rounded(.up))
    }

    var trialExpired: Bool { now >= trialEnd }

    /// True when Capro must ask you to buy before recording or editing.
    var isLocked: Bool { !isLicensed && trialExpired && Self.enforcesLock }

    /// Opens the checkout (or the website's pricing section while payments are not connected).
    func openBuyPage() {
        NSWorkspace.shared.open(Self.checkoutURL ?? Self.pricingURL)
    }

    /// Checks a license key from the purchase email.
    func activate(key: String) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activationMessage = "Paste the license key from your purchase email."
            return
        }
        guard Self.checkoutURL != nil else {
            activationMessage = "Buying Capro opens very soon. Until then you can keep using it."
            return
        }
        // Connected to the payment provider together with `checkoutURL` (see the project README).
        activationMessage = "This license key could not be checked. Please try again, or contact support."
    }
}

/// Small strip in the main window: trial days left and the Buy button.
struct TrialBanner: View {
    @ObservedObject var licensing = Licensing.shared
    @State private var showKey = false

    var body: some View {
        if !licensing.isLicensed {
            HStack(spacing: 10) {
                Image(systemName: licensing.trialExpired ? "clock.badge.exclamationmark" : "gift")
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Text("Then \(Licensing.price) once. Yours forever, no subscription.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Button("Buy \(Licensing.price)") { licensing.openBuyPage() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.small)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.08)))
            .contextMenu { Button("Enter license key…") { showKey = true } }
            .onTapGesture(count: 2) { showKey = true }
            .sheet(isPresented: $showKey) { LicenseView(asSheet: true) }
        }
    }

    private var title: String {
        if licensing.trialExpired { return "Your free trial has ended" }
        return licensing.daysLeft == 1 ? "Free trial: last day" : "Free trial: \(licensing.daysLeft) days left"
    }
}

/// The "buy Capro" screen: shown over every window once the trial has ended (or as a sheet to enter a key).
struct LicenseView: View {
    var asSheet = false
    @ObservedObject var licensing = Licensing.shared
    @State private var key = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            VStack(spacing: 6) {
                Text(asSheet ? "Activate Capro" : "Your 7-day free trial has ended")
                    .font(Theme.logo(24))
                Text("Buy Capro once for \(Licensing.price) and keep every feature forever. No subscription.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button {
                licensing.openBuyPage()
            } label: {
                Text("Buy lifetime for \(Licensing.price)").font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large)

            VStack(alignment: .leading, spacing: 6) {
                Text("Already bought it? Paste your license key:").font(.system(size: 12)).foregroundStyle(.secondary)
                HStack {
                    TextField("License key", text: $key).textFieldStyle(.roundedBorder)
                    Button(licensing.activating ? "Checking…" : "Activate") {
                        Task { await licensing.activate(key: key) }
                    }
                    .disabled(licensing.activating)
                }
                if let message = licensing.activationMessage {
                    Text(message).font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            HStack {
                if asSheet {
                    Button("Close") { dismiss() }
                } else {
                    Button("Quit Capro") { NSApp.terminate(nil) }
                }
            }
            .buttonStyle(.borderless).font(.system(size: 12))
        }
        .padding(32)
        .frame(width: 420)
        .background(asSheet ? AnyShapeStyle(.background) : AnyShapeStyle(.ultraThinMaterial),
                    in: RoundedRectangle(cornerRadius: 18))
        .preferredColorScheme(.dark)
    }
}

/// Covers a window with the buy screen when the trial has ended (and payments are connected).
struct LicenseGate: ViewModifier {
    @ObservedObject var licensing = Licensing.shared

    func body(content: Content) -> some View {
        content
            .disabled(licensing.isLocked)
            .overlay {
                if licensing.isLocked {
                    ZStack {
                        Color.black.opacity(0.6).ignoresSafeArea()
                        LicenseView()
                    }
                }
            }
    }
}

extension View {
    func licenseGate() -> some View { modifier(LicenseGate()) }
}
