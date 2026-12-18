import SwiftUI

/// The NS Analytics page before this phone is registered: what NS Analytics
/// is and the two steps to connect. Workspaces are created and managed on the
/// web; the app only registers with a code from one. Sections for the
/// settings `Form`.
struct NSAnalyticsIntroSections: View {
    @Binding var scanning: Bool
    var note: String?

    var body: some View {
        Group {
            Section {
                VStack(spacing: Theme.Spacing.m) {
                    NSAnalyticsIcon(size: 64)
                    Text("NS Analytics")
                        .font(Theme.Fonts.screenTitle)
                        .foregroundStyle(Theme.Colors.ink)
                    Text("The web companion for Network Survey. Each registered phone uploads its surveys to your workspace.")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.ink2)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.s)
                benefit("map", "See every phone's surveys on one map")
                benefit("chart.bar.xaxis", "An analysis page for each record type, and export when you need the raw records")
                benefit("icloud.and.arrow.up", "Records upload from the field, so nobody copies files off phones")
            } footer: {
                Text("Uploading is optional. Everything else in Network Survey works without it.")
            }

            Section {
                step(1, "Get a registration code",
                     "Go to \(Links.nsAnalyticsHost), open Devices and choose Register Device. No workspace yet? Create one there first.") {
                    EmptyView()
                }
                step(2, "Scan the code or paste the link", "That registers this phone with the workspace. No password to type. Opened the Devices page on this iPhone? Tap Copy Link on that page, then paste the link here.") {
                    HStack(spacing: Theme.Spacing.m) {
                        Button {
                            scanning = true
                        } label: {
                            HStack(spacing: Theme.Spacing.xs) {
                                Image(systemName: "qrcode.viewfinder")
                                Text("Scan QR code")
                            }
                            .foregroundStyle(Theme.Colors.onAccent)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("nsa.scan")
                        PasteLinkButton()
                    }
                }
                RegistrationLinkField()
            } header: {
                Text("How to register")
            } footer: {
                if let note { Text(note) } else {
                    Text("Only records from surveys that send to NS Analytics are uploaded, and only to this workspace.")
                }
            }
        }
    }

    private func benefit(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(Theme.Colors.accentInk)
        }
    }

    private func step<Actions: View>(
        _ number: Int, _ title: String, _ detail: String, @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Text("\(number)")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.onAccent)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.Colors.accent))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text(title)
                    .font(Theme.Fonts.rowTitle.weight(.medium))
                    .foregroundStyle(Theme.Colors.ink)
                Text(detail)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                actions()
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number): \(title)")
    }
}
