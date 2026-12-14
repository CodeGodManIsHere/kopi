import Foundation
import CoreGraphics
import LyricsCore

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "ok   \(name)" : "FAIL \(name)")
    if !condition { failures += 1 }
}

let sample = """
[ar:Nobody]
[00:10.00]paper boats are sailing
[00:14.50][00:30.00]again

[00:20.00]
"""
let lines = LRCParser.parse(sample, trackDuration: 40)

check(lines.map(\.start) == [10, 14.5, 20, 30], "lines sorted, repeated tags expanded, metadata skipped")
check(lines[0].words.map(\.text) == ["paper", "boats", "are", "sailing"], "words split")
check(lines[0].words.first?.start == 10, "first word starts with its line")
check(lines[0].words.last!.end <= 14.5001, "words end before the next line")
check(zip(lines[0].words, lines[0].words.dropFirst()).allSatisfy { abs($0.end - $1.start) < 0.0001 },
      "words are contiguous")
check(lines[2].words.isEmpty, "empty line is a break")
check(LRCParser.parse("[offset:500]\n[00:10.00]hi", trackDuration: 20).first?.start == 9.5, "offset tag applied")
check(LRCParser.parse("just words", trackDuration: 20).isEmpty, "untimed text gives no lines")

check(Effect.tag(for: "Falling,") == .fall, "punctuation and case ignored")
check(Effect.tag(for: "fallin'") == .fall, "sung spelling understood")
check(Effect.tag(for: "rise") == .rise, "rise is not fall")
check(Effect.tag(for: "table") == nil, "ordinary words have no effect")

for effect in [Effect.fall, .rise, .shake, .grow] {
    check(Motion.of(effect, elapsed: -0.1) == .none && Motion.of(effect, elapsed: Motion.duration) == .none,
          "\(effect) is still outside its window")
    check(Motion.of(effect, elapsed: 0.4) != .none, "\(effect) moves during its window")
}
check(Motion.of(.fall, elapsed: 0.36).y > 60, "fall goes downward")
check(Motion.of(.rise, elapsed: 0.6).y < -40, "rise goes upward")

let thread = ChatTimeline(lines: Demo.lines)
check(thread.bubbles.count == 6, "breaks do not become bubbles")
check(thread.bubbles.map(\.isReply) == [false, false, true, false, false, true],
      "sides switch after two lines and after breaks")
check(thread.visible(at: 0).isEmpty, "thread starts empty")
check(thread.visible(at: 7.5).map(\.id) == [0, 1, 2], "bubbles arrive in time")
check(thread.visible(at: 21.5, limit: 2).map(\.id) == [4, 5], "old bubbles drop off")
check(thread.visible(at: 99).isEmpty, "thread clears after the song's last line")
let apart = ChatTimeline(lines: LRCParser.parse("[00:01.00]one two three\n[00:03.00]four five six\n[00:40.00]seven eight nine",
                                                trackDuration: 60))
check(!apart.visible(at: 6).isEmpty && apart.visible(at: 20).isEmpty && apart.visible(at: 40.2).map(\.id) == [2],
      "a long silence empties the thread and starts a new one")
check(thread.typing(at: 3.0)?.id == 1, "typing dots shortly before a line")
check(thread.typing(at: 10.2) == nil, "no dots in the middle of a break")
let falling = thread.bubbles[1].line.words.first { $0.effect == .fall }!
check(thread.motion(for: thread.bubbles[1], at: falling.start + 0.4).y > 0, "falling word moves its bubble")
check(thread.motion(for: thread.bubbles[1], at: falling.start - 0.1) == .none, "no motion before the word")

var clock = PlaybackClock()
let t0 = Date(timeIntervalSinceReferenceDate: 1000)
clock.report(position: 10, at: t0, playing: true)
check(abs(clock.position(at: t0 + 2) - 12) < 0.001, "clock advances while playing")
clock.report(position: 12.1, at: t0 + 2, playing: true)
check(clock.position(at: t0 + 2) > 12 && clock.position(at: t0 + 2) < 12.1, "small drift is smoothed")
clock.report(position: 40, at: t0 + 3, playing: true)
check(clock.position(at: t0 + 3) == 40, "a seek applies at once")
clock.report(position: 41, at: t0 + 4, playing: false)
check(clock.position(at: t0 + 9) == 41, "clock holds while paused")

var coarseClock = PlaybackClock()
coarseClock.report(position: 100, at: t0, playing: true, reset: true, coarse: true)
coarseClock.report(position: 100, at: t0 + 0.5, playing: true, coarse: true)
check(abs(coarseClock.position(at: t0 + 0.5) - 100.5) < 0.001, "coarse clock does not snap back mid-second")
coarseClock.report(position: 105, at: t0 + 1.0, playing: true, coarse: true)
check(coarseClock.position(at: t0 + 1.0) == 105, "coarse clock snaps on real seek")
coarseClock.report(position: 105, at: t0 + 1.0, playing: false, coarse: true)
check(coarseClock.position(at: t0 + 4.0) == 105, "coarse clock holds immediately on pause")

check(LyricOffset.defaultValue == 0.1, "default offset is 0.1s earlier")
check(LyricOffset.normalized(0.1 + 0.1 + 0.1) == 0.3, "offset rounds cleanly to tenths")
check(LyricOffset.normalized(-0.01) == 0 && LyricOffset.label(for: -0.01) == "As the song has it", "zero offset formatted cleanly")
check(LyricOffset.label(for: 0.1) == "0.1 s earlier" && LyricOffset.label(for: -0.2) == "0.2 s later", "offset labels match sign")

let sonoraV1 = Data(#"{"state":"playing","position":42,"track":{"id":"abc","title":"Song","artists":["A","B"],"album":"Alb","cover":"https://example.com/c.jpg","duration":180}}"#.utf8)
let parsedV1 = SonoraParser.parseCurrent(sonoraV1)
check(parsedV1?.isPlaying == true && parsedV1?.position == 42 && parsedV1?.track.artist == "A, B" && parsedV1?.track.duration == 180, "sonora current v1 schema parsed")
let sonoraFuture = Data(#"{"status":"Paused","position_ms":12550,"item":{"track_id":99,"name":"Next","artists":[{"name":"X"}],"album":{"title":"LP"},"artwork_url":"https://example.com/n.jpg","duration_ms":200000}}"#.utf8)
let parsedFuture = SonoraParser.parseCurrent(sonoraFuture)
check(parsedFuture?.isPlaying == false && parsedFuture?.position == 12.55 && parsedFuture?.track.id == "Sonora:99" && parsedFuture?.track.artist == "X" && parsedFuture?.track.album == "LP" && parsedFuture?.track.duration == 200, "sonora future schema variants parsed")
check(SonoraParser.parseCurrent(Data(#"{"state":"stopped"}"#.utf8)) == nil, "sonora stopped returns nil")
let sonoraQueue = Data(#"{"upcoming":[{"track":{"id":"q1","title":"Later","artist":"Solo","duration":120}}]}"#.utf8)
check(SonoraParser.parseUpcoming(sonoraQueue)?.id == "Sonora:q1", "sonora upcoming queue parsed")
let sonoraQueueAlt = Data(#"{"next":[{"id":"q2","name":"Alt","artist":"Duo","duration_ms":90000}]}"#.utf8)
check(SonoraParser.parseUpcoming(sonoraQueueAlt)?.duration == 90, "sonora future queue schema parsed")

let sonoraLrcJSON = Data(#"{"state":"ready","synced":true,"lines":[{"start_ms":270,"text":"Hello"},{"start_ms":65500,"text":"World"}]}"#.utf8)
check(SonoraParser.parseLyricsAsLRC(sonoraLrcJSON) == "[00:00.270]Hello\n[01:05.500]World", "sonora built-in lyrics converted to LRC")

let karalyrSample = Data(#"{"karalyr":{"has_word_timing":true,"payload":{"lines":[{"start_ms":1000,"words":[{"text":"H","start_ms":1000,"end_ms":1100},{"text":"i","start_ms":1100,"end_ms":1200},{"text":" y","start_ms":1250,"end_ms":1350},{"text":"o","start_ms":1350,"end_ms":1450},{"text":"u\n","start_ms":1450,"end_ms":1600}]}]}}}"#.utf8)
let kp = KaralyrParser.parse(karalyrSample)
check(kp.count == 1 && kp[0].words.map(\.text) == ["Hi", "you"] && abs(kp[0].words[1].end - 1.6) < 0.001, "karalyr char tokens grouped into words")

let amllLine = Data("{\"metadata\":[[\"artists\",[\"Taylor Swift\",\"Ed Sheeran\"]],[\"musicName\",[\"End Game\"]]],\"rawLyricFile\":\"abc.ttml\"}\n".utf8)
let amllMap = AMLLIndex.parseIndex(amllLine)
check(amllMap["endgame"]?.first?.file == "abc.ttml", "amll raw lyrics index parsed")

let yrc = YRCParser.parse("""
{"t":0,"c":[{"tx":"credit"}]}
[1000,2000](1000,300,0)pa(1300,300,0)per (1600,400,0)boats (2000,500,0)fall
[12000,1000](12000,500,0)纸(12500,500,0)船
""")
check(yrc.map(\.text) == ["paper boats fall", "", "纸船"], "yrc: syllables joined, credits skipped, break added")
check(yrc[0].words.map(\.start) == [1.0, 1.6, 2.0], "yrc: real word times kept")
check(yrc[0].words.last?.effect == .fall, "yrc: effects tagged")
check(yrc[2].words.count == 2 && yrc[2].words[1].spaceBefore == false, "yrc: wide characters stay separate")

let ttml = TTMLParser.parse(Data("""
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
<p begin="00:01.000" end="00:03.000"><span begin="00:01.000" end="00:01.300">pa</span><span begin="00:01.300" end="00:01.600">per</span> <span begin="00:01.600" end="00:02.000">kites</span><span ttm:role="x-bg"><span begin="00:02.000" end="00:02.400">echo</span></span><span ttm:role="x-translation">other</span></p>
</div></body></tt>
""".utf8))
check(ttml.map(\.text) == ["paper kites"], "ttml: syllables joined, extras skipped")
check(ttml.first?.words.map(\.start) == [1.0, 1.6], "ttml: real word times kept")

let wanted = Track(id: "x", title: "Paper Kites - Remastered", artist: "The Folders", album: "", duration: 200)
func song(_ name: String, _ artist: String, _ ms: Double) -> NetEaseSong {
    NetEaseSong(id: 1, name: name, artists: [.init(name: artist)], duration: ms)
}
check(song("Paper Kites (Live)", "the folders", 201_000).matches(wanted), "netease: same song accepted")
check(!song("Paper Kites", "Someone Else", 200_000).matches(wanted), "netease: other artist refused")
check(!song("Paper Kites", "The Folders", 230_000).matches(wanted), "netease: other length refused")
check(!song("Paper Boats", "The Folders", 200_000).matches(wanted), "netease: other title refused")

check(Places.named(in: "driving through new york, tonight")?.name == "New York", "city found in a line")
check(Places.named(in: "parish bells") == nil, "part of a word is not a city")
func timed(_ lrc: String) -> ChatTimeline { ChatTimeline(lines: LRCParser.parse(lrc, trackDuration: 200)) }
check(Places.about("ooh yeah, oh the road") == nil, "filler lines get no map")
check(Places.about("the paper is blue today") == nil, "lines about nowhere get no map")
check(Places.about("we drive all night")?.name == "Lombard Street, San Francisco", "theme picks the scenery")
let cards = timed("[00:01.00]ooh ooh\n[00:05.00]we drive all night\n[00:12.00]back to my house\n[00:20.00]we reach Tokyo\n[00:50.00]drive that road again\n[01:20.00]walking through the crowd")
check(cards.bubbles.map { $0.place != nil } == [false, true, false, true, false, true],
      "cards follow meaning, spacing and no repeats")


let held = LRCParser.parse("[00:10.00]stay with me\n[00:15.00]next", trackDuration: 20)[0].words
check(held[0].end - held[0].start < 0.4, "early words keep a normal pace")
check(held[2].end - held[2].start > 3, "last word is held into the gap")
let long = LRCParser.parse("[00:10.00]stay\n[00:40.00]next", trackDuration: 50)[0].words
check(long[0].end - long[0].start <= 4.31, "a long gap is not one endless note")

let trip = timed("[00:01.00]we drive all night\n[00:04.00]and on\n[00:07.00]and on\n[00:10.00]and on\n[00:13.00]done")
let journey = trip.journey(for: trip.bubbles[0])
check(journey.start == 1 && abs(journey.duration - 3.8) < 0.001, "journey spans the card's line")
check(journey.progress(at: 0) == 0 && journey.progress(at: 99) == 1, "progress runs from 0 to 1")
check(journey.progress(at: 3) > journey.progress(at: 1), "dot moves along")
let onBeat = trip.journey(for: trip.bubbles[0], tempo: 100)
check(onBeat.steps.count >= 5 && zip(onBeat.steps, onBeat.steps.dropFirst()).allSatisfy { abs($1 - $0 - 0.6) < 0.001 },
      "hops follow the tempo")
let step = onBeat.steps[2]
check(onBeat.progress(at: step + 0.3) == onBeat.progress(at: step + 0.55), "dot rests between beats")
check(onBeat.progress(at: step + 0.16) - onBeat.progress(at: step) > 0.1, "dot jumps on the beat")
check(abs(onBeat.progress(at: 99) - 1) < 0.0001, "dot arrives")
check(Pop.at(-0.1).opacity == 0, "unsung words are hidden")
check(Pop.at(0.13).scale > 1.15 && Pop.at(0.04).drop > 0.1, "word jumps up past full size")
check(Pop.at(1) == Pop(), "word settles")
let path = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)]
check(Route.walked(path, fraction: 0.75).last == CGPoint(x: 10, y: 5), "route walked by distance")
check(Route.walked(path, fraction: 0).last == path[0] && Route.walked(path, fraction: 1).last == path[2], "route ends")
check([0.1, 0.4, 0.6].allSatisfy { Array(Route.walked(path, fraction: 0.9).prefix(Route.walked(path, fraction: $0).count - 1))
    == Array(Route.walked(path, fraction: $0).dropLast()) }, "the walked trail keeps its shape as it grows")
check(Bounce.arrival(0) == 0 && Bounce.arrival(2) == 1 && Bounce.arrival(0.25) > 1, "arrival springs past and settles")

let sky = LRCParser.parse("[00:01.00]stars in the night sky\n[00:05.00]the moon and stars", trackDuration: 10)
check(Theme.automatic(features: SongFeatures(), lines: sky) == .constellation, "sky songs get constellations")
check([.flight, .lens].contains(Theme.automatic(features: SongFeatures(tempo: 150, energy: 0.95), lines: Demo.lines)), "loud songs get kinetic type")
check(Theme.automatic(features: SongFeatures(tempo: 90), lines: Demo.lines) == .messages, "others get messages")
let track = WordTrack(lines: Demo.lines)
check(track.words.count == Demo.lines.flatMap(\.words).count, "every word kept")
check(track.stars.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }, "stars inside the sky")
check(Dictionary(grouping: track.stars, by: \.section).values.allSatisfy { sky in
    sky.count <= WordTrack.starsPerSection && sky.indices.allSatisfy { i in
        sky.indices.allSatisfy { j in i == j || hypot(sky[i].x - sky[j].x, sky[i].y - sky[j].y) > 0.08 }
    }
}, "skies are small and stars apart")
check(track.index(at: 0) == nil && track.index(at: 999) == track.words.count - 1, "latest word found")
check(Beat.pulse(at: 0, tempo: 120) == 1 && Beat.pulse(at: 0.49, tempo: 120) < 0.01 && Beat.pulse(at: 1, tempo: nil) == 0,
      "beat pulse")
check(WordIcon.symbol(for: "Car,") == "car.fill" && WordIcon.symbol(for: "the") == nil, "icons for concrete words")

func detect(_ signal: [Float]) -> [Double] {
    var detector = BeatDetector(sampleRate: 48_000)
    var found: [Double] = []
    var from = 0
    while from < signal.count {
        let to = min(signal.count, from + 480)
        signal[from..<to].withContiguousStorageIfAvailable { chunk in
            if let ago = detector.process(chunk).beat { found.append(Double(to) / 48_000 - ago) }
        }
        from = to
    }
    return found
}
// Six seconds of quiet tone with a short 60 Hz thump twice a second.
let drums: [Float] = (0..<288_000).map { i in
    let t = Double(i) / 48_000, since = t.truncatingRemainder(dividingBy: 0.5)
    let kick = since < 0.08 ? 0.8 * sin(2 * .pi * 60 * since) * exp(-since * 30) : 0
    return Float(kick + 0.02 * sin(2 * .pi * 440 * t))
}
let beats = detect(drums)
check(beats.count >= 9 && beats.count <= 12, "thumps heard (\(beats.count) of about 11)")
check(beats.allSatisfy { $0.truncatingRemainder(dividingBy: 0.5) < 0.06 }, "beats land on the thumps")
check(detect([Float](repeating: 0, count: 96_000)).isEmpty, "silence has no beats")
check(detect((0..<192_000).map { Float(0.3 * sin(2 * .pi * 60 * Double($0) / 48_000)) }).count <= 1,
      "a steady tone has no beats")

let slow = LRCParser.parse("[00:01.00]so slow\n[00:07.00]and low\n[00:13.00]we go\n[00:19.00]end", trackDuration: 25)
let fast = LRCParser.parse("[00:01.00]a b c d e f g h\n[00:03.00]a b c d e f g h\n[00:05.00]a b c d e f g h\n[00:07.00]end", trackDuration: 9)
check(Intensity.of(features: SongFeatures(), lines: slow) < 0.1, "slow words feel calm")
check(Intensity.of(features: SongFeatures(), lines: fast) > 0.9, "rapid words feel intense")
check(Intensity.of(features: SongFeatures(tempo: 170, energy: 0.3), lines: slow) < 0.15, "double-time ballad stays calm")
check(Intensity.of(features: SongFeatures(tempo: 128, energy: 0.85), lines: fast) > 0.85, "energetic song is intense")
check(Intensity.of(features: SongFeatures(), lines: []) == 0.35, "unknown songs lean calm")
check(Pop.at(0.13, punch: 0).scale == 1 && Pop.at(0.13, punch: 1) == Pop.at(0.13), "calm words do not jump")
check(stride(from: 0.0, to: 1.0, by: 0.02).allSatisfy { Bounce.arrival($0, punch: 0) <= 1 }, "calm arrival never overshoots")

let mostlyRed = Array(repeating: (0.7, 0.1, 0.1), count: 400) + Array(repeating: (0.1, 0.1, 0.1), count: 100)
    + Array(repeating: (0.1, 0.2, 0.8), count: 76)
check(Palette.accent(of: mostlyRed).map { $0.hue < 0.03 || $0.hue > 0.97 } == true, "main color found")
check(Palette.accent(of: Array(repeating: (0.5, 0.5, 0.5), count: 576)) == nil, "gray covers give no color")

check(thread.bubbles.map { thread.turn(of: $0) } == [0, 1, 0, 2, 3, 1], "each side counts its own turns")

let guess = LRCParser.parse("[00:10.00]one two three\n[00:14.00]four five\n[00:20.00]six", trackDuration: 25)
var taps = TapSession(lines: guess, unit: .words, from: 0)
check(taps.targets.count == 6 && taps.next == .init(line: 0, word: 0), "every word is a target")
for t in [10.5, 11.5, 12.9] { taps.tap(at: t + TapSession.reaction) }
var timed = taps.result()
check(timed[0].words.map { ($0.start * 10).rounded() / 10 } == [10.5, 11.5, 12.9], "tapped times used")
check(timed[0].words[0].end == timed[0].words[1].start, "a word lasts until the next")
check(timed[0].start == timed[0].words[0].start, "line starts with its first word")
check(timed[1].start > guess[1].start + 0.5, "later lines move by the latest correction")
let ordered = timed.flatMap { $0.words.map(\.start) }
check(zip(ordered, ordered.dropFirst()).allSatisfy { $0 < $1 }, "time keeps moving forward")
taps.undo()
check(taps.done == 2 && taps.next == .init(line: 0, word: 2), "undo steps back")
taps.tap(at: 1)
check(taps.times[2] > taps.times[1], "an early tap cannot go backward")
let middle = TapSession(lines: guess, unit: .words, from: 13.9)
check(middle.next == .init(line: 1, word: 0), "starts where the song is")
check(middle.result() == guess, "no taps change nothing")
var byLine = TapSession(lines: guess, unit: .lines, from: 0)
byLine.tap(at: 11 + TapSession.reaction); byLine.tap(at: 16 + TapSession.reaction)
timed = byLine.result()
check(byLine.targets.count == 3 && abs(timed[0].start - 11) < 0.001 && abs(timed[1].start - 16) < 0.001, "line taps set line starts")
check(timed[0].words.last!.end <= 16.001 && timed[0].words.count == 3, "words fill the tapped line")
let scratch = TimingStore(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kopi-check"))
let song1 = Track(id: "t", title: "Practice", artist: "Nobody", album: "", duration: 100)
try scratch.save(timed, for: song1)
check(scratch.lines(for: song1) == timed, "timing saved and read back")
scratch.remove(for: song1)
check(scratch.lines(for: song1) == nil, "timing removed")

let credited = LyricsStore.withoutCredits("[00:00.00] 作词 : someone\n[00:01.00]曲：someone\n[00:02.00]Produced by: x\n[00:10.00]paper boats\n[00:12.00]词不达意")
check(LRCParser.parse(credited, trackDuration: 20).map(\.text) == ["paper boats", "词不达意"], "netease credit lines dropped")

let sungOnce = ChatTimeline(lines: LRCParser.parse("[00:10.00]stay here\n[00:30.00]again", trackDuration: 40))
check(sungOnce.singing(at: 9) == 0, "no bumping before the first line")
check(sungOnce.singing(at: 10.3) == 1, "bumping while sung")
check(sungOnce.singing(at: 14) == 0 && sungOnce.singing(at: 25) == 0, "still during a held tail and a break")
check(sungOnce.singing(at: 30.1) == 1, "bumping returns with the next line")
check(sungOnce.presence(at: 5) == 0 && sungOnce.presence(at: 11) == 1, "styles appear with the first line")
check(sungOnce.presence(at: 22) == 0 && sungOnce.presence(at: 30) == 1, "styles leave through a long pause and return")
check(sungOnce.presence(at: 200) == 0, "styles leave after the last line")

let noted = LineTidy.prepare(LRCParser.parse(
    "[00:01.00]paper kites\n[00:04.00]( Transition to Part II )\n[00:08.00][Verse 2]\n[00:12.00](paper kites)\n[00:16.00]glass will break",
    trackDuration: 20))
check(noted.map(\.words.isEmpty) == [false, true, true, false, false], "section notes become breaks, sung asides stay")
check(noted.filter { !$0.words.isEmpty }.allSatisfy { line in line.words.contains { $0.effect != nil } }, "every line has an effect")
check(noted[4].words.compactMap(\.effect) == [.shatter] && LineTidy.prepare(noted) == noted, "real effect words are left alone")
check(sungOnce.clearing(at: 11) == 1 && sungOnce.clearing(at: 17.2) > 0 && sungOnce.clearing(at: 17.2) < 1, "messages fade before clearing")

let later = LRCParser.parse("[00:10.00]stay here", trackDuration: 20)[0].moved(by: -1.5)
check(later.start == 8.5 && later.words.first?.start == 8.5, "a correction moves a line and its words")

// Untrusted numbers and text from lyric sources.
check(LRCParser.parse("[offset:nan]\n[00:10.00]hi", trackDuration: 20).first?.start == 10, "a non-number offset is ignored")
check(LRCParser.parse("[00:nan]hi\n[00:05.00]there", trackDuration: 20).map(\.start) == [5], "a non-number time is dropped")
check(TTMLParser.parse(Data(#"<tt><body><div><p><span begin="nan" end="1e999">hi</span></p></div></body></tt>"#.utf8)).isEmpty,
      "non-finite word times are dropped")
let endless = ChatTimeline(lines: LRCParser.parse("[00:01.00]paper kites", trackDuration: 20))
check(endless.journey(for: endless.bubbles[0], tempo: 1e12).steps.count < 100, "an impossible tempo cannot run away")
check(!NetEaseSong(id: 1, name: "Kite", artists: [.init(name: "Someone")], duration: 20_000)
    .matches(Track(id: "x", title: "Kite", artist: "", album: "", duration: 20)), "no artist, no match")
let hostileStart = Date()
_ = NetEaseSong(id: 2, name: String(repeating: "(", count: 200_000), artists: [], duration: 20_000)
    .matches(Track(id: "x", title: "Kite", artist: "Someone", album: "", duration: 20))
check(Date().timeIntervalSince(hostileStart) < 1, "a hostile title is quick to compare")

check(Effect.tag(for: "Breaking") == .shatter && Effect.tag(for: "love") == .love && Effect.tag(for: "shake") == .shake,
      "break shatters, love gets hearts")
let breaking = ChatTimeline(lines: LRCParser.parse("[00:01.00]glass will break", trackDuration: 8))
let crack = breaking.bubbles[0].line.words[2].start
check(breaking.effect(for: breaking.bubbles[0], at: crack - 0.1) == nil, "no effect before the word")
check(breaking.effect(for: breaking.bubbles[0], at: crack + 0.5)?.effect == .shatter, "effect plays on the word")
check(breaking.effect(for: breaking.bubbles[0], at: crack + 2) == nil, "effect ends")

check(WordIcon.symbol(for: "wait") == "hourglass" && WordIcon.symbol(for: "minute") == "clock.fill", "icons for waiting and time")
check(WordTrack(lines: Demo.lines).section(at: 0) == nil && (WordTrack(lines: Demo.lines).section(at: 2)?.shown.count ?? 0) > 0,
      "section grows as words are sung")

let sungTimes = (0..<14).map { Double($0) * 2 + 1 }
let times = Flight.arrivals(sungTimes)
func view(_ t: Double, _ at: [Double], energy: Double = 1) -> Flight.Camera {
    Flight.camera(at: t, arrivals: at, travel: 0.5, energy: energy)
}
let facing = Flight.project(Flight.station(3).point, view(times[3] + 0.1, times))!
check(abs(facing.x) < 0.001 && abs(facing.y) < 0.001, "camera faces its word")
check(view(times[3] + 0.1, times) != view(times[3] + 0.9, times), "camera keeps moving around a held word")
let flown = times.map { view($0, times).position }
func spread(_ values: [Double]) -> Double { values.max()! - values.min()! }
check(spread(flown.map(\.x)) > 10 && spread(flown.map(\.y)) > 8 && spread(flown.map(\.z)) > 20,
      "camera travels in all three directions")
check(view(times[6] - 0.25, times).range > Flight.distance + 2, "pulls out mid flight")
// Words arriving unevenly, some almost on top of each other: nothing may jump between frames.
var uneven: [Double] = [], clock0 = 0.5
for i in 0..<60 { clock0 += [0.03, 0.09, 0.2, 0.45, 1.3, 2.5][i % 6]; uneven.append(clock0) }
let grouped = Flight.stops(uneven)
check(grouped.words.count == uneven.count && zip(grouped.times, grouped.times.dropFirst()).allSatisfy { $1 - $0 >= Flight.hold },
      "words gather into phrases held long enough")
let unevenArrivals = Flight.arrivals(grouped.times)
var worstStep = 0.0, worstTurn = 0.0
var previous = view(0, unevenArrivals)
for frame in 1...Int((clock0 + 2) * 240) {
    let next = view(Double(frame) / 240, unevenArrivals)
    let a = previous.position, b = next.position
    worstStep = max(worstStep, ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y) + (b.z - a.z) * (b.z - a.z)).squareRoot())
    worstTurn = max(worstTurn, abs(next.yaw - previous.yaw) + abs(next.pitch - previous.pitch) + abs(next.roll - previous.roll))
    previous = next
}
// At 240 samples a second, even the fastest whip moves well under this per sample.
let real = Flight.arrivals(grouped.times, lag: Flight.travel(energy: 1) - Flight.lead)
var easedStep = 0.0
var easedLast = Flight.camera(at: 0, arrivals: real, travel: Flight.travel(energy: 1), energy: 1).position
for frame in 1...Int((clock0 + 2) * 240) {
    let next = Flight.camera(at: Double(frame) / 240, arrivals: real, travel: Flight.travel(energy: 1), energy: 1).position
    easedStep = max(easedStep, ((next.x - easedLast.x) * (next.x - easedLast.x) + (next.y - easedLast.y) * (next.y - easedLast.y)
                      + (next.z - easedLast.z) * (next.z - easedLast.z)).squareRoot())
    easedLast = next
}
check(easedStep < 0.6, "the eased camera never jumps (step \(String(format: "%.2f", easedStep)))")
let still = Flight.camera(at: times[3] - Flight.lead - 0.05, arrivals: Flight.arrivals(sungTimes, lag: 0.7), travel: 1, energy: 0)
let leaving = Flight.camera(at: times[3] - 0.05, arrivals: Flight.arrivals(sungTimes, lag: 0.7), travel: 1, energy: 0)
check(Flight.ease(0) == 0 && Flight.ease(1) == 1 && Flight.ease(0.5) == 0.5 && still.target != leaving.target,
      "the camera sets off before the word")
check(zip(unevenArrivals, grouped.times).allSatisfy { $0 - $1 <= Flight.lag + 0.01 }, "camera never falls behind")
check((1...6).map { Flight.move(into: $0) } == [.right, .drop, .deeper, .drop, .left, .deeper]
      && Flight.station(2).point.y > Flight.station(1).point.y, "moves go across, down and deeper")
check(worstStep < 0.6 && worstTurn < 0.1, "camera never jumps (step \(String(format: "%.2f", worstStep)), turn \(String(format: "%.3f", worstTurn)))")

let combo = Shortcut(keyCode: 37, modifiers: Shortcut.command | Shortcut.option, key: "L")
check(combo.label == "⌥⌘L" && combo.isUsable, "shortcut written like a menu")
check(!Shortcut(keyCode: 37, modifiers: Shortcut.shift, key: "L").isUsable
      && Shortcut(keyCode: 96, modifiers: 0, key: "F5").isUsable, "plain letters refused, function keys allowed")
check(Shortcut.name(keyCode: 49, characters: " ") == "Space" && Shortcut.name(keyCode: 37, characters: "l") == "L", "key names")
let scratchName = "kopi-check-shortcuts"
UserDefaults.standard.removePersistentDomain(forName: scratchName)
let shortcuts = ShortcutStore(defaults: UserDefaults(suiteName: scratchName)!)
shortcuts.set(combo, for: .lyrics)
check(shortcuts.shortcut(for: .lyrics) == combo && shortcuts.shortcut(for: .maps) == nil, "shortcut saved")
shortcuts.set(combo, for: .maps)
check(shortcuts.shortcut(for: .maps) == combo && shortcuts.shortcut(for: .lyrics) == nil, "keys move to the newest action")
shortcuts.set(nil, for: .maps)
check(shortcuts.shortcut(for: .maps) == nil, "shortcut removed")
UserDefaults.standard.removePersistentDomain(forName: scratchName)

let published = Data("""
{"tag_name":"v1.10.0","assets":[{"name":"Kopi-1.10.0.dmg",
 "browser_download_url":"https://github.com/amnotpopichu/kopi/releases/download/v1.10.0/Kopi-1.10.0.dmg",
 "digest":"sha256:\(String(repeating: "a", count: 64))"}]}
""".utf8)
let release = Release.read(published)
check(release?.version == "1.10.0" && release?.isNewer(than: "1.9.3") == true
      && release?.isNewer(than: "1.10.0") == false && release?.isNewer(than: "2.0.0") == false, "newer releases noticed")
let elsewhere = String(decoding: published, as: UTF8.self).replacingOccurrences(of: "amnotpopichu/kopi", with: "someone/else")
check(Release.read(Data(elsewhere.utf8)) == nil
      && Release.read(Data(String(decoding: published, as: UTF8.self).replacingOccurrences(of: "digest", with: "x").utf8)) == nil,
      "releases from elsewhere or without a checksum refused")

var patience = Patience(seconds: 10)
let began = Date(timeIntervalSince1970: 0)
check(patience.keepWaiting(at: began) && patience.keepWaiting(at: began + 9), "a short player silence is waited out")
check(!patience.keepWaiting(at: began + 10), "a long player silence is given up on")
patience.answered()
check(patience.keepWaiting(at: began + 60), "an answer starts the wait afresh")

// Optional network check: LyricsChecks <title> <artist> <seconds> [spotify id]. Prints no lyrics.
let args = Array(CommandLine.arguments.dropFirst())
if args.count >= 3, let duration = Double(args[2]) {
    let track = Track(id: "check", title: args[0], artist: args[1], album: "", duration: duration,
                      spotifyID: args.count > 3 ? args[3] : nil)
    do {
        switch try await LyricsStore().lyrics(for: track) {
        case .synced(let found, let source):
            let words = found.reduce(0) { $0 + $1.words.count }
            print("network: \(source.rawValue), \(found.count) lines, \(words) words")
        case let other: print("network: \(other)")
        }
    } catch {
        print("network: failed, \(error.localizedDescription)")
        failures += 1
    }
    print("network: \(await FeatureStore().features(for: track))")
}

print(failures == 0 ? "all checks passed" : "\(failures) checks failed")
exit(failures == 0 ? 0 : 1)
