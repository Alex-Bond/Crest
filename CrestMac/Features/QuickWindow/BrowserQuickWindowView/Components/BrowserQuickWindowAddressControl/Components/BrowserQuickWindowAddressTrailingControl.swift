import SwiftUI

struct BrowserQuickWindowAddressTrailingControl: View {
    // MARK: - Variables

    let page: BrowserPage?
    @Binding var addressText: String
    let isAddressEditing: Bool
    let perform: (BrowserCommand) -> Void

    @Environment(\.browserWindowCommands) private var windowCommands

    // MARK: - Actions - Presentation

    var body: some View {
        Group {
            if isAddressEditing, !addressText.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    addressText = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
            } else if let page {
                BrowserReloadControl(
                    isLoading: page.live.isLoading,
                    perform: perform,
                    canPerform: { windowCommands?.actions.canPerform($0) == true },
                    reloadControlSize: BrowserQuickWindowLayout.reloadControlSize
                )
            }
        }
    }
}
