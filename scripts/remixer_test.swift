// Remixers read from titles, tidied across the library, and the user's own (no audio).
// Run with scripts/remixer_test.sh (builds first).
import Foundation
import TJCore

var failures = 0
func check(_ label: String, _ got: String?, _ want: String?) {
    let ok = got == want
    if !ok { failures += 1 }
    print("  \(ok ? "ok  " : "FAIL") \(label)\(ok ? "" : ": got \(got ?? "nil"), want \(want ?? "nil")")")
}

print("One title")
let cases: [(String, String?)] = [
    ("One By One (Stephen Jusko & DJ Blacklow Remix)", "Stephen Jusko & DJ Blacklow"),
    ("Brand New Chanel$ (Stephen Jusko & DJ Blacklow Extended Remix)", "Stephen Jusko & DJ Blacklow"),
    ("Nicole Kidman (Stephen Jusko & DJ Blacklow Tech House Remix)", "Stephen Jusko & DJ Blacklow"),
    ("Slow (Stephen Jusko & DJ Blacklow Slut-House Mix)", "Stephen Jusko & DJ Blacklow"),
    ("One By One (Stephen Jusko & DJ Blacklow 30th Anniversary Remix)", "Stephen Jusko & DJ Blacklow"),
    ("Texas Hold 'Em (DJ Blacklow Future House Edit)", "DJ Blacklow"),
    ("Defying Gravity (DJ Blacklow vs. Ligotti Edit)", "DJ Blacklow vs. Ligotti"),
    ("Levels (Extended Mix)", nil), ("Levels (Original Mix)", nil), ("Song [Radio Edit]", nil),
    ("In the Dark (Club Dub Mix)", nil), ("Song (Instrumental Radio Edit)", nil), ("Song (Electro radio edit)", nil),
    ("Song (Dream Version)", nil), ("Song", nil), ("Song (Remix)", nil),
    ("Music Sounds Better With You [Bob Sinclar Remix]", "Bob Sinclar"),
    ("Love Is Gone (Eddie Thoneick’s Ruff mix)", "Eddie Thoneick"),
    ("Alone Tonight (Above & Beyond's nasty dub)", "Above & Beyond"),
    ("Satellite (original Above & Beyond mix)", "Above & Beyond"),
    ("Sun & Moon (7 Skies remix)", "7 Skies"),
    ("Satisfaction (B. Deep remix)", "B. Deep"),
    ("My Enemy (Super8 & Tab 2021 Remix)", "Super8 & Tab"),
    ("Love Is Gone (Fred Rister & Joachim Garraud radio edit remix)", "Fred Rister & Joachim Garraud"),
    ("Sexy Bitch (Koen Groeneveld Remix David Guetta Vocal Re-Edit)", "Koen Groeneveld"),
    ("Singularity (Monoloc Edit 02)", "Monoloc"),
    ("Song (Dub Pistols Remix)", "Dub Pistols"),
    ("Renaissance (The White Lotus) (Joe Maz Remix)", "Joe Maz"),
    ("Unforgiven (The Presets Remix)", "The Presets"),
]
for (title, want) in cases { check(title, Remixer.candidate(in: title), want) }

print("Across the library")
let names = Remixer.names([
    "/a": "Pink Pony Club (Stephen Jusko & DJ Blacklow Down In West Hollywood Remix)",
    "/b": "You Oughta Know (Stephen Jusko & DJ Blacklow Remix)",
    "/c": "Play Hard (Maurizio Gubellini Remix)",
    "/d": "Play Hard (Maurizio Gubellini & Delayers Remix)",
    "/e": "Hold Me (Tale Of Us Remix)",
])
check("a longer name is a known remixer's", names["/a"], "Stephen Jusko & DJ Blacklow")
check("unless it goes on with another remixer", names["/d"], "Maurizio Gubellini & Delayers")
check("an only name stays", names["/e"], "Tale Of Us")

print("Artist and remixer the same")
func untangle(_ artist: String, _ title: String) -> String {
    let u = Remixer.untangle(artist: artist, title: title, remixer: Remixer.candidate(in: title) ?? "")
    return "\(u.artist) | \(u.title) | \(u.remixer ?? "-")"
}
check("the title's artist", untangle("Marc Stout", "The Beatles - Eleanor Rigby (Marc Stout Remix)"),
      "The Beatles | Eleanor Rigby (Marc Stout Remix) | Marc Stout")
check("several artists in the title", untangle("Bassjackers", "Dimitri Vegas, Steve Aoki - White Lotus Theme (Aloha) (Bassjackers Remix)"),
      "Dimitri Vegas, Steve Aoki | White Lotus Theme (Aloha) (Bassjackers Remix) | Bassjackers")
check("an uploader named after the artist", untangle("VandeluxMusicRemixes", "Vandelux - Piper No (White Lotus Remix)"),
      "Vandelux | Piper No (White Lotus Remix) | White Lotus")
check("no artist in the title: not shown twice", untangle("Felix Desero", "White Lotus Theme (Felix Desero Remix)"),
      "Felix Desero | White Lotus Theme (Felix Desero Remix) | -")
check("a different artist stays", untangle("Cher", "One By One (Stephen Jusko & DJ Blacklow Remix)"),
      "Cher | One By One (Stephen Jusko & DJ Blacklow Remix) | Stephen Jusko & DJ Blacklow")
check("a dash in a different artist's title stays", untangle("Purple Disco Machine", "In the Dark - Live (Kungs Remix)"),
      "Purple Disco Machine | In the Dark - Live (Kungs Remix) | Kungs")
check("a self-remix shows once", untangle("Massano", "Drown (Massano remix)"), "Massano | Drown (Massano remix) | -")

print("The user's own")
var d = DetailOverrides()
// The memberwise init is internal to TJCore: decode one instead.
let t = try! JSONDecoder().decode(LibraryTrack.self, from: Data(#"{"path":"/x.flac","title":"T","artist":"A","album":"","duration":0,"modified":0}"#.utf8))
d.set(DetailOverrides.Details(remixer: "  Someone  "), for: "/x.flac")
check("an override sets it", d.apply(t).remixer, "Someone")
d.set(DetailOverrides.Details(remixer: "-"), for: "/x.flac")
var r = t; r.remixer = "Found"
check("\"-\" clears it", d.apply(r).remixer, nil)
d.set(DetailOverrides.Details(remixer: " "), for: "/x.flac")
check("a blank one is no override", d.details(for: "/x.flac")?.remixer, nil)

print(failures == 0 ? "All passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
