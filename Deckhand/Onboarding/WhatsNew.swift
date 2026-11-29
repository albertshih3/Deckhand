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
                detail: "Set up local and remote connections to access your Dockge instance at home or on the go."),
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
struct WhatsNewLayout<Title: View, Footer: View>: View {
    let features: [WhatsNewRelease.Feature]
    let buttonTitle: LocalizedStringKey
    let action: () -> Void
    @ViewBuilder let title: Title
    @ViewBuilder let footer: Footer

    init(features: [WhatsNewRelease.Feature], buttonTitle: LocalizedStringKey, action: @escaping () -> Void,
         @ViewBuilder title: () -> Title, @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.features = features
        self.buttonTitle = buttonTitle
        self.action = action
        self.title = title()
        self.footer = footer()
    }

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
                footer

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

/// How Deckhand connects, and the choice to sync credentials with iCloud Keychain.
struct PrivacyNote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Label {
                Text("Deckhand connects directly to your Dockge server at the addresses you enter. Nothing passes through us. Optionally, you can sync your credentials to your other devices with iCloud Keychain.")
            } icon: {
                Image(systemName: "person.badge.shield.checkmark.fill")
                    .foregroundStyle(.tint)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .labelStyle(StackedLabelStyle())

            Toggle(isOn: Binding(get: { model.iCloudSync }, set: { model.iCloudSync = $0 })) {
                Label("Sync with iCloud Keychain", systemImage: "key.icloud")
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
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
