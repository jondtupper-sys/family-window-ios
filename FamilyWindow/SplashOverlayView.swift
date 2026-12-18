import SwiftUI

/// The SwiftUI half of the launch screen (brief: "a short launch screen... a native overlay
/// with the icon and 'Family Window' that fades out (~300ms) as soon as the web view's first
/// navigation finishes... or after an 8s maximum"). Same fixed terracotta as the static
/// UILaunchScreen (project.yml) so the handoff between the two has no visible seam — unlike the
/// rest of the app, this is deliberately NOT the adaptive GoldenHour.accent: a launch screen is
/// a fixed brand moment, not a themed one, same reasoning as UILaunchScreen itself only ever
/// supporting one static colour/image.
struct SplashOverlayView: View {
    var body: some View {
        ZStack {
            Color("LaunchBackground").ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "photo")
                    .font(.system(size: 64, weight: .medium))
                    .foregroundStyle(.white)
                Text("Family Window")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
    }
}
