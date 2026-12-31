import SwiftUI

/// How photos and videos are shown. Opened from Settings and from the viewer itself.
struct ViewerSettings: View {
    @AppStorage(Prefs.fitVideos) private var fitVideos = true
    @AppStorage(Prefs.fitPhotos) private var fitPhotos = true
    @AppStorage(Prefs.clearBars) private var clearBars = true
    @AppStorage(Prefs.showsStrip) private var showsStrip = true
    @AppStorage(Prefs.muted) private var muted = true
    @AppStorage(Prefs.autoplay) private var autoplay = true
    @AppStorage(Prefs.loop) private var loop = true
    @AppStorage(Prefs.resumes) private var resumes = true
    @AppStorage(Prefs.skipSeconds) private var skipSeconds = 10
    @AppStorage(Prefs.slideSeconds) private var slideSeconds = 4
    @AppStorage(Prefs.slideShuffle) private var slideShuffle = false
    @AppStorage(Prefs.slideRepeat) private var slideRepeat = false

    var body: some View {
        Form {
            Section {
                Toggle("Shrink Videos", isOn: $fitVideos)
                Toggle("Shrink Photos", isOn: $fitPhotos)
                Toggle("Transparent Bars", isOn: $clearBars)
                Toggle("Thumbnail Strip", isOn: $showsStrip)
            } header: { Text("Controls") } footer: {
                Text("Shrinking keeps the whole picture visible while the buttons are showing. Tap the picture to hide them and fill the screen.")
            }
            Section {
                Toggle("Play Automatically", isOn: $autoplay)
                Toggle("Loop", isOn: $loop)
                Toggle("Muted", isOn: $muted)
                Toggle("Continue Long Videos", isOn: $resumes)
                Picker("Double-Tap Skips", selection: $skipSeconds) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            } header: { Text("Videos") } footer: {
                Text("Videos of a minute or more start where you left them.")
            }
            Section("Slideshow") {
                Picker("Each Photo", selection: $slideSeconds) {
                    ForEach([2, 3, 4, 6, 10, 20], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Toggle("Shuffle", isOn: $slideShuffle)
                Toggle("Repeat", isOn: $slideRepeat)
            }
        }
        .navigationTitle("Viewer")
        .navigationBarTitleDisplayMode(.inline)
    }
}
