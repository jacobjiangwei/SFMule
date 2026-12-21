import SwiftUI

struct ContentView: View {
    @Bindable var store: AppStore

    var body: some View {
        MainWindowView(store: store)
    }
}
