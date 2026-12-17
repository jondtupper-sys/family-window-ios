import SwiftUI

struct RootView: View {
    @StateObject private var signInBridge = SignInBridge()

    var body: some View {
        WebContainerView(signInBridge: signInBridge)
            .ignoresSafeArea(.container, edges: .bottom)
            .statusBarHidden(false)
    }
}
