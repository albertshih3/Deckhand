import SwiftUI

/// Features announced on first launch and after updates, in the style of Apple's own apps.
struct WhatsNewRelease {
    struct Feature: Identifiable {
        let symbol: String
        let title: LocalizedStringKey
        let detail: LocalizedStringKey
        var id: String { symbol }
    }

    let version: String
    let features: [Feature]

    /// Shown as "Welcome to Deckhand" on first launch.
    static let current = WhatsNewRelease(version: "1.0", features: [
        Feature(symbol: "shippingbox.fill",
                title: "All Your Stacks",
                detail: "See every Dockge stack at a glance, then start, stop, restart or update it with a tap."),
        Feature(symbol: "arrow.down.circle.fill",
                title: "Update and Walk Away",
                detail: "Updates run on your server, so you can put your phone down while they finish."),
        Feature(symbol: "house.fill",
                title: "Home or Away",
                detail: "Uses your home address on your Wi-Fi and your remote address everywhere else, including behind Cloudflare Access."),
        Feature(symbol: "lock.shield.fill",
                title: "Private by Design",
                detail: "Deckhand talks directly to your server. Credentials stay in your Keychain."),
    ])
}

/// A feature row: large tinted symbol, bold title, secondary detail.
struct FeatureRow: View {
    let feature: WhatsNewRelease.Feature

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Image(systemName: feature.symbol)
                .font(.title)
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(feature.title)
                    .font(.headline)
                Text(feature.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The Apple-style welcome / what's-new layout: title, features, footnote, and a pinned Continue button.
struct WhatsNewLayout<Title: View>: View {
    let features: [WhatsNewRelease.Feature]
    let buttonTitle: LocalizedStringKey
    let action: () -> Void
    @ViewBuilder let title: Title

    var body: some View {
        ScrollView {
            VStack(spacing: 44) {
                title
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .padding(.top, 56)
                VStack(alignment: .leading, spacing: 28) {
                    ForEach(features) { FeatureRow(feature: $0) }
                }
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 20) {
                Label {
                    Text("Deckhand connects only to servers you add. Nothing passes through us.")
                } icon: {
                    Image(systemName: "person.badge.shield.checkmark.fill")
                        .foregroundStyle(.tint)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .labelStyle(StackedLabelStyle())

                Button(action: action) {
                    Text(buttonTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 12)
            .frame(maxWidth: 560)
        }
    }
}

/// Icon above title, centered (like Apple's privacy footnotes).
struct StackedLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 6) {
            configuration.icon.font(.title3)
            configuration.title
        }
    }
}

/// Shown after an update that adds features.
struct WhatsNewSheet: View {
    let release: WhatsNewRelease
    let onContinue: () -> Void

    var body: some View {
        WhatsNewLayout(features: release.features, buttonTitle: "Continue", action: onContinue) {
            Text("What's New in \(Text("Deckhand").foregroundStyle(.tint))")
        }
        .interactiveDismissDisabled()
    }
}

#Preview("What's New") {
    WhatsNewSheet(release: .current) {}
        .tint(.deckhandTeal)
}
