import SwiftUI
import LyricsCore

/// The chat thread theme, drawn for one moment in the song.
struct ChatThreadView: View {
    var track: Track?
    var features: SongFeatures
    var phase: AppModel.Phase
    var time: Double
    /// Bubbles only, for floating over the desktop.
    var overlay = false
    var wordByWord = true
    var maps: [String: MapScene] = [:]
    var showMaps = true
    /// Overlay text size in points.
    var textSize = 30.0
    /// Overlay space below the thread, as a fraction of the height.
    var lift = 0.1
    /// Received messages hug the left of the screen and sent ones the right.
    var spread = false
    /// Older bubbles fade toward the top of a desktop overlay.
    var fades = true
    var edge = HorizontalAlignment.trailing
    /// Pulse from a beat heard in the audio, used instead of tempo.
    var heard: Double?
    var wordEffects = true
    var cameraMotion = true
    /// 0 calm to 1 intense.
    var punch = 1.0
    /// Tempo estimated from heard beats, for songs with none listed.
    var heardTempo: Double?
    /// Bubbles pop up all over the screen.
    var playful = false
    var cover: NSImage?

    @Environment(\.colorScheme) private var scheme
    /// Bubbles then appear in place: no flying in, gliding or popping.
    @Environment(\.accessibilityReduceMotion) private var still

    private var dark: Bool { scheme == .dark }
    /// Everything about a bubble scales from the text size.
    private var unit: Double { overlay ? textSize : 17 }

    /// A steady colour per song (album art colours come later).
    private var accent: Color {
        let seed = (track.map { $0.artist + $0.album } ?? "").unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return Color(hue: Double(((seed % 360) + 360) % 360) / 360, saturation: 0.75, brightness: 0.58)
    }

    /// 1 on each beat, fading to 0. Rate only: beat position is unknown.
    /// The beat, felt only while words are being sung.
    private var pulse: Double {
        guard case .ready(let timeline) = phase else { return 0 }
        return (heard ?? Beat.pulse(at: time, tempo: features.tempo)) * timeline.singing(at: time)
    }

    private var newestID: Int? {
        if case .ready(let timeline) = phase { return timeline.visible(at: time + Pop.lead).last?.id }
        return nil
    }

    @ViewBuilder
    var body: some View {
        if overlay, playful { scattered } else if overlay { floating } else { phone }
    }

    /// Where bubbles land, as fractions of the screen: blue always on the right, gray on the left.
    private static let rightSpots = [CGPoint(x: 0.72, y: 0.75), CGPoint(x: 0.70, y: 0.47), CGPoint(x: 0.73, y: 0.20)]
    private static let leftSpots = [CGPoint(x: 0.28, y: 0.61), CGPoint(x: 0.27, y: 0.33), CGPoint(x: 0.29, y: 0.83)]

    private func spot(for bubble: Bubble, in timeline: ChatTimeline) -> CGPoint {
        let spots = bubble.isReply ? Self.leftSpots : Self.rightSpots
        return spots[timeline.turn(of: bubble) % spots.count]
    }

    /// The bubbles to show. A landing spot holds one thing: the newest bubble, or the typing dots.
    private func onStage(_ timeline: ChatTimeline) -> [Bubble] {
        var taken: [CGPoint] = timeline.typing(at: time).map { [spot(for: $0, in: timeline)] } ?? []
        var result: [Bubble] = []
        for bubble in timeline.visible(at: time + Pop.lead, limit: 4).reversed() {
            let place = spot(for: bubble, in: timeline)
            if !taken.contains(place) {
                taken.append(place)
                result.insert(bubble, at: 0)
            }
        }
        return result
    }

    /// The whole screen is the stage: the newest line is biggest, older ones shrink and fade.
    private var scattered: some View {
        GeometryReader { space in
            ZStack {
                if case .ready(let timeline) = phase {
                    let visible = onStage(timeline)
                    let newestStart = visible.last?.line.start ?? time
                    // The song introduces itself before the first line; later silences stay empty.
                    if visible.isEmpty, time < timeline.bubbles.first?.line.start ?? 0 {
                        // It fades out as the first line arrives.
                        songCard
                            .opacity(min(1, max(0, ((timeline.bubbles.first?.line.start ?? 0) - time - Pop.lead) / 0.5)))
                            .position(x: space.size.width / 2, y: space.size.height / 2)
                    }
                    ForEach(visible) { bubble in
                        scatteredBubble(bubble, timeline: timeline,
                                        age: (visible.last?.id ?? bubble.id) - bubble.id,
                                        newestStart: newestStart, in: space.size)
                            .opacity(timeline.clearing(at: time + Pop.lead))
                    }
                    if let next = timeline.typing(at: time) {
                        let spot = spot(for: next, in: timeline)
                        typingDots(sent: !next.isReply)
                            .position(x: spot.x * space.size.width, y: spot.y * space.size.height)
                            .transition(still ? .opacity : .scale.combined(with: .opacity))
                    }
                } else {
                    messages.frame(width: textSize * 19)
                        .position(x: space.size.width / 2, y: space.size.height * 0.8)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
    }

    private func scatteredBubble(_ bubble: Bubble, timeline: ChatTimeline, age: Int,
                                 newestStart: Double, in size: CGSize) -> some View {
        let spot = spot(for: bubble, in: timeline)
        let sent = !bubble.isReply
        let motion = wordEffects ? timeline.motion(for: bubble, at: time) : .none
        // A repeatable tilt and float for each bubble.
        let tilt = (WordTrack.noise(bubble.id * 7 + 3) - 0.5) * (4 + 8 * punch)
        let phaseShift = WordTrack.noise(bubble.id) * 6.28
        let drift = cameraMotion ? sin(time * (0.5 + 0.7 * punch) + phaseShift) * unit * (0.15 + 0.25 * punch) : 0
        // Smoothly shrink the previous newest bubble as the new line enters (no spring collision).
        let big = 1.45 + 0.3 * punch + (cameraMotion ? 0.07 * pulse * punch : 0)
        let target = max(0.85, 1.28 - 0.16 * Double(age))
        let shrinkProgress = still ? 1 : Bounce.arrival(time - (newestStart - Pop.lead), punch: 0)
        let size_: Double = age == 0 ? big
            : age == 1 ? big + (target - big) * shrinkProgress
            : target
        // Bubbles enter `onStage` at `time + Pop.lead`, so age starts at 0 at `line.start - Pop.lead`.
        let appearedAt = bubble.line.start - Pop.lead
        let arrived = still ? 1 : Bounce.arrival(time - appearedAt, punch: punch)

        // Built in steps: one long chain is too slow for the compiler to check.
        let width: CGFloat = min(unit * 13, size.width * 0.28)
        let away = 1 - arrived
        let grow: Double = size_ * (1 - (0.2 + 0.55 * punch) * away)
        let turn: Double = tilt + away * (sent ? 22 : -22) * punch
        let fadeIn: Double = min(1, max(0, (time - appearedAt + 0.02) / (0.32 - 0.2 * punch)))
        let alpha: Double = fadeIn * max(0.25, 1 - 0.24 * Double(age))
        // Flies in from its side of the screen.
        let slideX: CGFloat = away * (spot.x < 0.5 ? -1 : 1) * size.width * 0.12 * punch
        let slideY: CGFloat = drift + away * unit * 2
        let placed = scatteredContent(bubble, timeline)
            .modifier(look(bubble, timeline))
            .frame(maxWidth: width)
            .modifier(Moving(motion: motion.softened(punch), sent: sent))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
        return placed
            .scaleEffect(grow)
            .rotationEffect(.degrees(turn))
            .opacity(alpha)
            .offset(x: slideX, y: slideY)
            .position(x: spot.x * size.width, y: spot.y * size.height)
            .zIndex(Double(-age))
            .transition(still ? .opacity : .asymmetric(insertion: .identity, removal: .opacity))
    }

    @ViewBuilder
    private func scatteredContent(_ bubble: Bubble, _ timeline: ChatTimeline) -> some View {
        let sent = !bubble.isReply
        if showMaps, let place = bubble.place {
            mapCard(bubble, place, timeline.journey(for: bubble, tempo: features.tempo ?? heardTempo),
                    width: unit * 12)
        } else {
            words(of: bubble)
                .modifier(BubbleStyle(sent: sent, tail: true, fill: fill(sent: sent), unit: unit))
        }
    }

    /// Before the first line: the song itself, cover and all.
    private var songCard: some View {
        VStack(spacing: unit * 0.6) {
            if let cover {
                Image(nsImage: cover).resizable().frame(width: unit * 9, height: unit * 9)
                    .clipShape(RoundedRectangle(cornerRadius: unit * 0.8, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
            }
            VStack(spacing: 2) {
                Text(track?.title ?? "").font(Style.font.font(unit, .bold))
                Text(track?.artist ?? "").font(Style.font.font(unit * 0.7)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, unit).padding(.vertical, unit * 0.5)
            .background(Color.black.opacity(0.6), in: Capsule())
        }
        .scaleEffect(1 + (cameraMotion ? 0.03 * pulse * punch : 0))
        .rotationEffect(.degrees(sin(time * 0.8) * 2 * punch))
    }

    private var floating: some View {
        GeometryReader { space in
            Color.clear
                .overlay(alignment: .bottom) {
                    VStack(spacing: 0) { messages }
                        // Older bubbles glide up to make room.
                        .animation(still ? nil : .spring(response: 0.65 - 0.27 * punch, dampingFraction: 1 - 0.28 * punch), value: newestID)
                        .frame(width: spread ? max(0, space.size.width - 56)
                               : min(space.size.width - 56, textSize * 19))
                        .frame(maxWidth: .infinity,
                               alignment: Alignment(horizontal: edge, vertical: .center))
                        .padding(.horizontal, 28)
                        .padding(.bottom, max(90, space.size.height * lift))
                        .fixedSize(horizontal: false, vertical: true)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                        .scaleEffect(1 + (cameraMotion ? 0.018 * pulse * punch : 0), anchor: .bottom)
                        // Calm songs drift slowly and barely turn.
                        .rotation3DEffect(.degrees(cameraMotion ? sin(time * (0.35 + 0.55 * punch)) * (1.2 + 5.8 * punch) : 0),
                                          axis: (x: 0.15, y: 1, z: 0), anchor: .bottom, perspective: 0.45)
                        .offset(y: cameraMotion ? sin(time * (0.5 + 0.8 * punch)) * textSize * (0.06 + 0.12 * punch) : 0)
                }
        }
            // Older bubbles fade out toward the top of the screen.
            .mask(LinearGradient(stops: [.init(color: fades ? .clear : .black, location: fades ? 0.2 : 0),
                                         .init(color: .black, location: 0.55)],
                                 startPoint: .top, endPoint: .bottom))
    }

    private var phone: some View {
        VStack(spacing: 0) {
            header
            Divider()
            thread
        }
        .background(dark ? Color(white: 0.07) : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous)
            .strokeBorder(Color.gray.opacity(0.35), lineWidth: 1))
    }

    private var header: some View {
        VStack(spacing: 4) {
            Circle().fill(accent.gradient)
                .frame(width: 44, height: 44)
                .overlay(Text(String(track?.artist.prefix(1) ?? "♪")).font(.title3.bold()).foregroundStyle(.white))
            Text(track?.title ?? "kopi").font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private var subtitle: String {
        guard let track else { return "Nothing playing" }
        guard let tempo = features.tempo else { return track.artist }
        return "\(track.artist) · \(Int(tempo.rounded())) BPM"
    }

    @ViewBuilder
    private var thread: some View {
        // Older bubbles overflow past the top and are clipped.
        Color.clear
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    messages
                }
                .animation(still ? nil : .spring(response: 0.65 - 0.27 * punch, dampingFraction: 1 - 0.28 * punch), value: newestID)
                .padding([.horizontal, .top], 14)
                // Room under the newest bubble, so a falling one stays in view.
                .padding(.bottom, 84)
                .fixedSize(horizontal: false, vertical: true)
            }
            .clipped()
    }

    @ViewBuilder
    private var messages: some View {
        switch phase {
        case .idle:
            // Nothing floats over the desktop while no music plays.
            if !overlay { notice("Play a song in Spotify or Music") }
        case .denied(let player):
            notice("Allow kopi to read \(player): System Settings > Privacy & Security > Automation")
        case .loading:
            notice("Looking for lyrics")
        case .message(let text):
            notice(text)
        case .ready(let timeline):
            let visible = timeline.visible(at: time + Pop.lead, limit: overlay ? 7 : 12)
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, bubble in
                // Lines from one side stack tightly, and only the last of them has a tail.
                let startsGroup = index == 0 || visible[index - 1].isReply != bubble.isReply
                let following = index + 1 < visible.count ? visible[index + 1] : timeline.typing(at: time)
                let endsGroup = following?.isReply != bubble.isReply
                let sent = !bubble.isReply
                let motion = wordEffects ? timeline.motion(for: bubble, at: time) : .none
                row(sent: sent) {
                    Group {
                        if showMaps, let place = bubble.place {
                            mapCard(bubble, place, timeline.journey(for: bubble, tempo: features.tempo ?? heardTempo))
                        } else {
                            words(of: bubble)
                                .modifier(BubbleStyle(sent: sent, tail: endsGroup, fill: fill(sent: sent), unit: unit))
                        }
                    }
                    // On the bubble itself, so flames and pieces match its size.
                    .modifier(look(bubble, timeline))
                    .scaleEffect(index == visible.count - 1 ? 1 + 0.04 * pulse * punch : 1)
                    .overlay {
                        let age = time - bubble.line.start + Pop.lead
                        if cameraMotion, punch > 0.55, age >= 0, age < 0.4 {
                            RoundedRectangle(cornerRadius: unit * 1.2, style: .continuous)
                                .stroke(Color.white.opacity(0.6 * (1 - age / 0.4)), lineWidth: unit * 0.08)
                                .padding(-unit * (0.1 + age * 1.6))
                        }
                    }
                    // A new bubble swings in on intense songs and glides in on calm ones.
                    .scaleEffect(1 - (0.12 + 0.43 * punch) * (1 - landed(bubble)),
                                 anchor: sent ? .bottomTrailing : .bottomLeading)
                    .rotation3DEffect(
                        .degrees((1 - landed(bubble)) * 38 * punch),
                        axis: (x: 1, y: sent ? -0.35 : 0.35, z: 0), perspective: 0.6)
                    .offset(y: (1 - landed(bubble)) * unit * (0.7 + 1.1 * punch))
                    .modifier(EntryBlur(radius: max(0, 1 - (time - bubble.line.start + Pop.lead) / 0.18) * unit * 0.3 * punch))
                    .opacity(min(1, max(0, (time - bubble.line.start + Pop.lead) / (0.4 - 0.3 * punch))))
                }
                .opacity(timeline.clearing(at: time + Pop.lead))
                .modifier(Moving(motion: motion.softened(punch), sent: sent))
                .padding(.top, startsGroup ? unit * 0.5 : unit * 0.12)
                // A moving bubble passes over its neighbours.
                .zIndex(motion == .none && timeline.effect(for: bubble, at: time) == nil ? 0 : 1)
            }
            if let next = timeline.typing(at: time) {
                row(sent: !next.isReply) { typingDots(sent: !next.isReply) }
                    .padding(.top, visible.last?.isReply == next.isReply ? 2 : 10)
            }
        }
    }

    /// The drawn effect on a bubble, if effects are on.
    private func look(_ bubble: Bubble, _ timeline: ChatTimeline) -> EffectLook {
        let playing = wordEffects ? timeline.effect(for: bubble, at: time) : nil
        return EffectLook(effect: playing?.effect, elapsed: playing?.elapsed ?? 0, punch: punch, unit: unit)
    }

    private func landed(_ bubble: Bubble) -> Double {
        still ? 1 : Bounce.arrival(time - bubble.line.start + Pop.lead, punch: punch)
    }

    @ViewBuilder
    private func notice(_ text: String) -> some View {
        if overlay {
            row(sent: true) {
                Text(text)
                    .font(.system(size: textSize * 0.65))
                    .foregroundStyle(.white)
                    .modifier(BubbleStyle(sent: true, tail: true, fill: fill(sent: true), unit: unit))
            }
        } else {
            plainNotice(text)
        }
    }

    private func plainNotice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 20)
    }

    /// Sent messages sit on the right in blue; received ones on the left in gray.
    private func row<Content: View>(sent: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) {
            if sent { Spacer(minLength: unit * 3) }
            if spread {
                // Long lines wrap instead of stretching across a wide screen.
                content().frame(maxWidth: unit * 18, alignment: sent ? .trailing : .leading)
            } else {
                content()
            }
            if !sent { Spacer(minLength: unit * 3) }
        }
    }

    private func fill(sent: Bool) -> AnyShapeStyle {
        if let own = Style.custom(sent ? "sentHex" : "receivedHex") {
            return AnyShapeStyle(own.gradient)
        }
        if sent {
            return AnyShapeStyle(LinearGradient(
                colors: [Color(red: 0.12, green: 0.56, blue: 1), Color(red: 0.0, green: 0.45, blue: 0.98)],
                startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(dark ? Color(red: 0.15, green: 0.15, blue: 0.16)
                                  : Color(red: 0.91, green: 0.91, blue: 0.92))
    }

    /// The line arrives as a shared location: a moving map on top, lyric and place name below.
    private func mapCard(_ bubble: Bubble, _ place: Place, _ journey: Journey,
                         width: Double? = nil) -> some View {
        let width = width ?? unit * 15
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if let scene = maps[place.name] {
                    MovingMap(scene: scene, journey: journey,
                              time: min(time, journey.start + journey.duration + 1.5), punch: punch)
                        .equatable()
                } else {
                    LinearGradient(colors: [Color(white: 0.24), Color(white: 0.16)],
                                   startPoint: .top, endPoint: .bottom)
                        .overlay(Image(systemName: "map").font(.title).foregroundStyle(.gray))
                }
            }
            .frame(width: width, height: width * 0.62)
            .clipped()
            VStack(alignment: .leading, spacing: 4) {
                words(of: bubble, color: .white, weight: .semibold)
                Label(place.name, systemImage: "location.fill")
                    .font(.system(size: unit * 0.7))
                    .foregroundStyle(Color(white: 0.65))
                    .lineLimit(1)
            }
            .padding(.horizontal, unit * 0.8)
            .padding(.vertical, unit * 0.6)
            .frame(width: width, alignment: .leading)
            .background(Color(red: 0.15, green: 0.15, blue: 0.16))
        }
        .clipShape(RoundedRectangle(cornerRadius: unit * 1.1, style: .continuous))
    }

    private func words(of bubble: Bubble, color: Color? = nil, weight: Font.Weight = .regular) -> some View {
        let base: Color = color ?? (!bubble.isReply || dark ? .white : .black)
        return LineWords(words: bubble.line.words,
                         time: LineWords.settled(time, words: bubble.line.words),
                         color: base, unit: unit, weight: weight, font: Style.font,
                         animated: wordByWord, punch: punch)
            .equatable()
    }

    private func typingDots(sent: Bool) -> some View {
        let beats = time * (features.tempo ?? 90) / 60
        return HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(sent ? Color.white : Color.gray)
                    .frame(width: 8, height: 8)
                    .opacity(0.35 + 0.65 * max(0, sin((beats - Double(index) * 0.2) * 2 * .pi)))
            }
        }
        .frame(height: 20)
        .modifier(BubbleStyle(sent: sent, tail: true, fill: fill(sent: sent), unit: unit))
    }
}

/// A rounded message bubble, optionally with a curled tail at its lower outer corner.
private struct BubbleShape: Shape {
    var sent: Bool
    var tail: Bool
    var unit: Double

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = min(unit * 1.1, h / 2)
        // The tail was drawn for 17-point text.
        let k = unit / 17
        guard tail else { return Path(roundedRect: rect, cornerRadius: r, style: .circular) }
        // Drawn with the tail on the right, then mirrored for received messages.
        var path = Path()
        path.move(to: CGPoint(x: r, y: 0))
        path.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: h), radius: r)
        path.addLine(to: CGPoint(x: w, y: h - 11 * k))
        path.addCurve(to: CGPoint(x: w + 6 * k, y: h),
                      control1: CGPoint(x: w, y: h - 5 * k), control2: CGPoint(x: w + 2.5 * k, y: h - 1.5 * k))
        path.addCurve(to: CGPoint(x: w - 9 * k, y: h - 3.5 * k),
                      control1: CGPoint(x: w + 0.5 * k, y: h + k), control2: CGPoint(x: w - 5 * k, y: h - 0.5 * k))
        path.addCurve(to: CGPoint(x: w - max(r, 15 * k), y: h),
                      control1: CGPoint(x: w - 12 * k, y: h - k), control2: CGPoint(x: w - 15 * k, y: h))
        path.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: 0), radius: r)
        path.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: w, y: 0), radius: r)
        path.closeSubpath()
        return sent ? path : path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0))
    }
}

private struct BubbleStyle: ViewModifier {
    var sent: Bool
    var tail: Bool
    var fill: AnyShapeStyle
    var unit: Double

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, unit * 0.8)
            .padding(.vertical, unit * 0.5)
            .background(BubbleShape(sent: sent, tail: tail, unit: unit).fill(fill))
    }
}

private struct Moving: ViewModifier {
    var motion: Motion
    var sent: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(motion.scale, anchor: sent ? .trailing : .leading)
            .offset(x: motion.x, y: motion.y)
    }
}

/// Blurs only while there is something to blur.
private struct EntryBlur: ViewModifier {
    var radius: Double

    func body(content: Content) -> some View {
        if radius > 0.05 { content.blur(radius: radius) } else { content }
    }
}
