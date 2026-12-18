import SwiftUI

/// Brief: "If the first load fails or the page hasn't rendered within ~10s, show a friendly
/// native error screen ... instead of a blank colour." Replaces today's silent stuck-brown-
/// screen outcome — WebContainerView.Coordinator triggers this via onLoadFailure on
/// didFail/didFailProvisionalNavigation or its own ~10s watchdog.
struct LoadErrorView: View {
    let onRetry: () -> Void

    var body: some View {
        ZStack {
            GoldenHour.bg.ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 48))
                    .foregroundStyle(GoldenHour.accent)
                Text("Couldn't reach Family Window")
                    .font(.title2.bold())
                    .foregroundStyle(GoldenHour.ink)
                    .multilineTextAlignment(.center)
                Text("Check your connection and try again.")
                    .font(.body)
                    .foregroundStyle(GoldenHour.muted)
                    .multilineTextAlignment(.center)
                Button(action: onRetry) {
                    Text("Try again")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(GoldenHour.accent)
                        .foregroundStyle(GoldenHour.onAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .padding(.horizontal, 32)
                .padding(.top, 8)
            }
            .padding()
        }
    }
}
