//! Scenario catalog and runner. Each scenario places the survivor somewhere real, stages
//! zombies through the server fixture, starts ZedWatch the way a player would (manually or by
//! leaving the survivor busy, seated or idle) and scores the run: any zombie damage or death
//! fails it. Results are written incrementally to report.json and report.md.

use crate::session::Session;
use anyhow::{Context, Result};
use serde::Serialize;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

#[derive(Clone, Copy)]
pub enum Start {
    /// The player presses the ZedWatch key.
    Manual,
    /// The survivor is in a long stationary action ZedWatch has never heard of.
    Busy,
    /// The survivor sits on the ground.
    Sitting,
    /// Nobody touches the keyboard; ZedWatch should notice the player is away.
    Away,
    /// The survivor is in one of the game's own long actions ("read": a book, "eat": food it carries).
    Act(&'static str),
    /// The survivor sits in a car at rest, its engine off, beside it (`seat`: 0 the driver's, 1 the front
    /// passenger's), the seat's door shut ("shut"), left open ("door") or its window broken ("window").
    Car { seat: u8, stage: &'static str },
}

#[derive(Clone, Copy)]
pub struct Spawn {
    pub dx: f32,
    pub dy: f32,
    /// Floors from the survivor's (0: on its floor).
    pub dz: i32,
    pub count: u32,
    pub speed: &'static str,
    pub spread: f32,
}

const fn s(dx: f32, dy: f32, count: u32, speed: &'static str, spread: f32) -> Spawn {
    Spawn { dx, dy, dz: 0, count, speed, spread }
}

/// As `s`, `dz` floors from the survivor's.
const fn sz(dx: f32, dy: f32, dz: i32, count: u32, speed: &'static str, spread: f32) -> Spawn {
    Spawn { dx, dy, dz, count, speed, spread }
}

pub struct Scenario {
    pub name: &'static str,
    pub summary: &'static str,
    pub place: (f32, f32),
    /// Floor the survivor starts on.
    pub floor: i32,
    pub spawns: Vec<Spawn>,
    /// Make every zombie notice the survivor immediately (worst case).
    pub aggro: bool,
    pub start: Start,
    pub seconds: u64,
    /// Extra fixture setup commands run before zombies appear.
    pub setup: Vec<&'static str>,
    /// ZedWatch option overrides as (key, value).
    pub options: Vec<(&'static str, &'static str)>,
    /// The scenario only counts if ZedWatch actually took control.
    pub expect_engage: bool,
    /// Inverted check: ZedWatch must never take control (survival is not scored).
    pub expect_hands_off: bool,
    /// Real key presses on the game window: (seconds after start, xdotool key, hold ms).
    pub keys: Vec<(f32, &'static str, u64)>,
    /// ZedWatch mode required when the run ends ("engaged" or "armed").
    pub expect_final_mode: Option<&'static str>,
    /// Reinforcements: (seconds after start, spawn relative to the survivor at that moment).
    /// Every wave is put on alert as it arrives.
    pub waves: Vec<(f32, Spawn)>,
    /// The run only passes with at least this many kills near the survivor.
    pub expect_kills: u32,
    /// Items the survivor carries, created on the server (inventories are authoritative
    /// there): (full type, count, "equip" | "wear" | "carry").
    pub items: Vec<(&'static str, u32, &'static str)>,
    /// The run only passes if ZedWatch used this tactic at some point.
    pub expect_tactic: Option<&'static str>,
    /// Later rounds turn the layout about the survivor; not where the place decides it (a fence).
    pub turns: bool,
    /// The run fails if ZedWatch used this tactic at any point.
    pub never_tactic: Option<&'static str>,
    /// The run only passes if the survivor ends it carrying an item of this full type.
    pub expect_carries: Option<&'static str>,
    /// The run only passes if the survivor ends it carrying no item of this full type.
    pub expect_without: Option<&'static str>,
}

/// Named places in Muldraugh, KY (Build 42), chosen with the fixture's terrain survey.
pub mod place {
    pub const FIELD: (f32, f32) = (10700.5, 10652.5);
    pub const TOWN: (f32, f32) = (10721.5, 10600.5);
    pub const FOREST: (f32, f32) = (10560.5, 10440.5);
    pub const INDOOR: (f32, f32) = (10721.5, 10630.5);
    /// The south end of that house's yard, seven tiles wide and open to the north: a tall fence runs south of it at
    /// y = 10642 (its gate, at x = 10732, locked) and east of it at x = 10735.
    pub const YARD: (f32, f32) = (10731.5, 10639.5);
    /// Beside a two-storey house in town: its upstairs window at (10747, 10592) opens over
    /// the open ground at (10746, 10592), where the lab hangs a sheet rope.
    pub const ROPE_GROUND: (f32, f32) = (10744.5, 10592.5);
    pub const ROPE_UPSTAIRS: (f32, f32) = (10749.5, 10592.5);
    pub const ROPE_UPSTAIRS_BY_WINDOW: (f32, f32) = (10748.5, 10592.5);
    /// Straight roads found with the lab's road survey (fixture terrain probe):
    /// east-west with fences on both sides; north-south with open ground on both sides;
    /// north-south through woods on both sides.
    pub const ROAD_FENCED: (f32, f32) = (10891.5, 10091.5);
    pub const ROAD_OPEN: (f32, f32) = (10815.5, 9900.5);
    pub const ROAD_FOREST: (f32, f32) = (10521.5, 9712.5);
    /// East-west, a crop field (corn tiles, vegetation_farming_01_77/78) on the south side only.
    pub const ROAD_CROPS: (f32, f32) = (10440.5, 10050.5);
    /// East of a long low fence (a hop) running north and south at x = 10799, open ground on both sides.
    pub const FENCE: (f32, f32) = (10802.5, 9907.5);
    /// Beside a railroad car with a ladder at (10718, 10544): its roof is out of reach.
    pub const LADDER: (f32, f32) = (10716.5, 10546.5);
    /// Upstairs, a bedroom of the flat over a bar's garage: its one door (10751, 10543) opens on the flat's hall,
    /// whose door (10751, 10548) opens on the landing of the outside stair down to the street (10747, 10549-10551);
    /// its windows (10747, 10543) and (10748, 10542) look west and north over open ground a floor below.
    pub const BAR_BEDROOM: (f32, f32) = (10748.5, 10543.5);
    /// In the police station's basement, its archive (nine tiles by four): one door (10641, 10399) onto the
    /// basement's corridor and no window; the stair up to the station's ground floor is at the corridor's far end
    /// (10645-10647, 10414).
    pub const POLICE_ARCHIVE: (f32, f32) = (10643.5, 10396.5);
}

fn base(name: &'static str, summary: &'static str, at: (f32, f32), spawns: Vec<Spawn>) -> Scenario {
    Scenario {
        name, summary, place: at, floor: 0, spawns, aggro: true, start: Start::Manual, seconds: 70,
        setup: vec![], options: vec![("afkSeconds", "100000")], expect_engage: true,
        expect_hands_off: false, keys: vec![], expect_final_mode: None, waves: vec![], expect_kills: 0,
        expect_tactic: None, items: vec![], turns: true, never_tactic: None, expect_carries: None, expect_without: None,
    }
}

pub fn catalog() -> Vec<Scenario> {
    use place::*;
    let ring = |r: f32, n: u32, speed: &'static str| -> Vec<Spawn> {
        (0..n)
            .map(|i| {
                let a = i as f32 * std::f32::consts::TAU / n as f32;
                s(a.cos() * r, a.sin() * r, 1, speed, 1.0)
            })
            .collect()
    };
    let mut list = vec![
        base("field-shamblers", "Six shamblers closing in on open ground: walking should do",
            FIELD, vec![s(13.0, 0.0, 3, "shambler", 2.0), s(-12.0, 4.0, 3, "shambler", 2.0)]),
        base("field-fast-ring", "Eight fast shamblers in a ring at 10 tiles",
            FIELD, ring(10.0, 8, "fast")),
        base("field-sprinter", "One sprinter charging from 20 tiles",
            FIELD, vec![s(20.0, 0.0, 1, "sprinter", 0.0)]),
        base("field-sprinter-pack", "Three sprinters from one side",
            FIELD, vec![s(18.0, 2.0, 3, "sprinter", 2.0)]),
        base("field-sprinter-ring", "Eight sprinters in a ring at 17 tiles, on open ground",
            FIELD, ring(17.0, 8, "sprinter")),
        base("field-sprinter-horde", "Ten sprinters from one side and six from another, on open ground",
            FIELD, vec![s(24.0, 0.0, 10, "sprinter", 3.0), s(-6.0, 22.0, 6, "sprinter", 3.0)]),
        base("horde-surround", "A loose ring of 30 shamblers and fast shamblers, 8-14 tiles out",
            FIELD, [ring(9.0, 10, "shambler"), ring(13.0, 12, "shambler"), ring(11.0, 8, "fast"),
                vec![s(5.0, 3.0, 1, "crawler", 0.0), s(-4.0, -5.0, 1, "crawler", 0.0)]].concat()),
        base("horde-center", "Dropped inside a 40-zombie crowd",
            FIELD, vec![s(8.0, 8.0, 10, "shambler", 4.0), s(-9.0, 6.0, 10, "shambler", 4.0),
                s(-7.0, -9.0, 10, "shambler", 4.0), s(9.0, -8.0, 10, "fast", 4.0)]),
        base("horde-with-sprinters", "Twenty-five shamblers with two sprinters mixed in",
            FIELD, vec![s(12.0, 0.0, 12, "shambler", 5.0), s(-12.0, 0.0, 13, "shambler", 5.0),
                s(0.0, 16.0, 2, "sprinter", 2.0)]),
        base("town-mixed", "Town street: ten fast and fifteen shamblers among houses",
            TOWN, vec![s(10.0, 5.0, 10, "fast", 4.0), s(-10.0, -6.0, 15, "shambler", 5.0), s(5.0, -6.0, 2, "crawler", 1.0)]),
        base("indoor-start", "Inside a house with twelve fast shamblers gathering outside",
            INDOOR, vec![s(12.0, 0.0, 6, "fast", 3.0), s(-12.0, 3.0, 6, "fast", 3.0), s(8.0, -6.0, 1, "crawler", 0.0)]),
        base("forest-few", "In the woods with four fast shamblers",
            FOREST, vec![s(10.0, 2.0, 2, "fast", 2.0), s(-9.0, -4.0, 2, "fast", 2.0)]),
        base("forest-horde", "In the woods with a twenty-zombie mixed group",
            FOREST, vec![s(11.0, 0.0, 10, "shambler", 4.0), s(-10.0, 5.0, 8, "fast", 4.0),
                s(0.0, -14.0, 2, "fast", 2.0), s(-5.0, -5.0, 2, "crawler", 1.0)]),
        base("close-emergency", "Three fast shamblers already three tiles away",
            FIELD, vec![s(3.0, 0.0, 1, "fast", 0.0), s(-2.0, 2.5, 1, "fast", 0.0), s(0.0, -3.0, 1, "fast", 0.0)]),
        base("sprinter-close", "A sprinter six tiles away",
            FIELD, vec![s(6.0, 0.0, 1, "sprinter", 0.0)]),
        base("horde-massive", "A 120-zombie horde in four groups around the survivor",
            FIELD, vec![s(16.0, 0.0, 30, "shambler", 6.0), s(-16.0, 0.0, 30, "shambler", 6.0),
                s(0.0, 18.0, 30, "fast", 6.0), s(0.0, -20.0, 30, "shambler", 6.0), s(7.0, 7.0, 4, "crawler", 3.0)]),
        base("crawlers-and-shamblers", "Crawlers underfoot with shamblers behind",
            FIELD, vec![s(4.0, 2.0, 3, "crawler", 1.0), s(10.0, -4.0, 5, "shambler", 3.0)]),
    ];
    let mut busy = base("busy-autotrigger", "Busy with a long unknown task when fast shamblers approach",
        FIELD, vec![s(18.0, 0.0, 2, "fast", 2.0), s(-16.0, 6.0, 2, "fast", 2.0)]);
    busy.start = Start::Busy;
    let mut sitting = base("sitting-autotrigger", "Sitting on the ground when a mixed group approaches",
        FIELD, vec![s(16.0, 4.0, 3, "shambler", 2.0), s(-15.0, -2.0, 1, "fast", 1.0)]);
    sitting.start = Start::Sitting;
    let mut away = base("away-autotrigger", "Nobody at the keyboard while fast shamblers approach",
        FIELD, vec![s(16.0, -5.0, 3, "fast", 2.0)]);
    away.start = Start::Away;
    away.options = vec![("afkSeconds", "5")];
    let mut stealth = base("stealth-unaware", "Unaware zombies wander nearby: slip away without being noticed",
        FIELD, vec![s(9.0, 3.0, 3, "fast", 2.0), s(-10.0, -2.0, 3, "shambler", 2.0)]);
    stealth.aggro = false;
    stealth.expect_engage = true;
    let mut heavy = base("encumbered", "Over-encumbered with a backpack while fast shamblers approach",
        FIELD, vec![s(18.0, 0.0, 4, "fast", 3.0)]);
    // A worn backpack with room, and seven planks (3 kg each) loose in the main inventory.
    heavy.items = vec![("Base.Bag_Schoolbag", 1, "wear"), ("Base.Plank", 7, "carry")];
    let mut hands = base("encumbered-no-bag", "Over-encumbered with no bag: hold the heaviest item in the free hand",
        FIELD, vec![s(18.0, 0.0, 2, "shambler", 2.0)]);
    hands.items = vec![("Base.Plank", 4, "carry")];
    hands.expect_tactic = Some("organize");
    let mut tired = base("low-endurance-sprinters", "Exhausted survivor against two sprinters",
        FIELD, vec![s(22.0, 0.0, 2, "sprinter", 2.0)]);
    tired.setup = vec!["endurance 0.15"];
    let mut yard = base("yard-fast", "The end of a fenced yard, eight fast shamblers coming down it", YARD, vec![s(0.0, -10.0, 8, "fast", 2.5)]);
    yard.turns = false;
    list.push(yard);
    let breach = base("indoor-breach", "Inside a house that fast shamblers have already entered",
        INDOOR, vec![s(2.0, 1.0, 2, "fast", 0.5), s(-11.0, 0.0, 6, "fast", 3.0)]);
    let mut fighting = base("fighting-stays-manual", "Aiming at approaching zombies: ZedWatch only warns",
        FIELD, vec![s(12.0, 0.0, 3, "shambler", 2.0)]);
    fighting.start = Start::Away;
    fighting.setup = vec!["aim on", "fight on"];
    fighting.expect_engage = false;
    fighting.expect_hands_off = true;
    fighting.seconds = 30;
    // Taking control back must be deliberate: a tap is ignored, a held key releases.
    let mut tap = base("reclaim-tap-ignored", "A brief movement key tap while ZedWatch evades: it keeps control",
        FIELD, vec![s(14.0, 0.0, 3, "shambler", 2.0)]);
    tap.keys = vec![(6.0, "w", 300)];
    tap.seconds = 18;
    tap.expect_final_mode = Some("engaged");
    let mut hold = base("reclaim-hold-releases", "Holding a movement key gives control back",
        FIELD, vec![s(16.0, 0.0, 2, "shambler", 2.0)]);
    hold.keys = vec![(6.0, "w", 2500)];
    hold.seconds = 16;
    hold.expect_final_mode = Some("armed");
    let mut key_on = base("toggle-key", "The ZedWatch key takes control (Insert)",
        FIELD, vec![s(18.0, 0.0, 2, "shambler", 2.0)]);
    key_on.start = Start::Away;
    key_on.keys = vec![(3.0, "Insert", 150)];
    key_on.seconds = 12;
    key_on.expect_final_mode = Some("engaged");
    list.extend([busy, sitting, away, stealth, heavy, hands, tired, breach, fighting, tap, hold, key_on]);
    // What the survivor is at when they come: busy, sitting or at one of the game's own actions, with them far off or on
    // top of it already.
    let at = |name, summary, start, spawns, items: Vec<(&'static str, u32, &'static str)>| {
        let mut sc = base(name, summary, FIELD, spawns);
        sc.start = start;
        sc.items = items;
        sc
    };
    list.extend([
        at("busy-far", "Busy with a long unknown task while shamblers come from far off", Start::Busy,
            vec![s(-34.0, 0.0, 4, "shambler", 3.0)], vec![]),
        at("busy-on-top", "Busy with a long unknown task as a fast shambler reaches its back, an axe at hand", Start::Busy,
            vec![s(-2.0, 0.0, 1, "fast", 0.0)], vec![("Base.Axe", 1, "carry")]),
        at("sitting-on-top", "Sitting on the ground as a fast shambler reaches it, an axe at hand", Start::Sitting,
            vec![s(2.5, 0.0, 1, "fast", 0.0)], vec![("Base.Axe", 1, "carry")]),
        at("reading-near", "Reading a book as fast shamblers come", Start::Act("read"),
            vec![s(14.0, 2.0, 2, "fast", 2.0)], vec![("Base.Book", 1, "carry")]),
        at("eating-far", "Eating as shamblers come from far off", Start::Act("eat"),
            vec![s(-30.0, 4.0, 3, "shambler", 3.0)], vec![("Base.Apple", 1, "carry")]),
    ]);
    // In a car at rest (any seat, its engine off): when to get out, and when not to.
    let car = |name, summary, seat, stage, spawns, items: Vec<(&'static str, u32, &'static str)>| {
        let mut sc = base(name, summary, FIELD, spawns);
        sc.start = Start::Car { seat, stage };
        sc.items = items;
        sc.turns = false;
        sc
    };
    list.extend([
        car("car-far", "In a car's passenger seat, shamblers coming from far off", 1, "shut",
            vec![s(-30.0, 0.0, 4, "shambler", 3.0)], vec![]),
        car("car-near", "In a car's passenger seat, fast shamblers coming, an axe at hand", 1, "shut",
            vec![s(-12.0, 3.0, 3, "fast", 2.0)], vec![("Base.Axe", 1, "carry")]),
        car("car-on-top", "In a car's passenger seat with fast shamblers all about it", 1, "shut",
            vec![s(0.0, 3.0, 2, "fast", 1.0), s(0.0, -3.0, 2, "fast", 1.0)], vec![("Base.Axe", 1, "carry")]),
        car("car-door-open", "In a car whose door was left open, shamblers coming", 1, "door",
            vec![s(-14.0, 0.0, 3, "shambler", 2.0)], vec![]),
        car("car-window-broken", "In a car with its window broken, fast shamblers coming, an axe at hand", 1, "window",
            vec![s(-14.0, 0.0, 2, "fast", 2.0)], vec![("Base.Axe", 1, "carry")]),
        car("car-driver-parked", "In the driver's seat of a car at rest, its engine off, fast shamblers coming", 0, "shut",
            vec![s(-14.0, 0.0, 3, "fast", 2.0)], vec![]),
    ]);
    list.extend(fights());
    list.extend(trapped());
    list.extend(explosives());
    list
}

/// Shut in a room with zombies at its door and more coming all along: the building's own alarm rings (the game's
/// `doAlarm`), and waves come from where it draws them, up the stair to the door.
fn trapped() -> Vec<Scenario> {
    use place::*;
    // Every 15 s from 12 s on, three at a time, shamblers and fast shamblers by turns, from `from` in turn.
    let coming = |from: &[(f32, f32)], dz: i32| -> Vec<(f32, Spawn)> {
        (0..8u32).map(|k| {
            let (dx, dy) = from[k as usize % from.len()];
            (12.0 + 15.0 * k as f32, sz(dx, dy, dz, 3, if k % 2 == 0 { "shambler" } else { "fast" }, 2.0))
        }).collect()
    };
    let room = |name, summary, at, floor, spawns, waves, setup: Vec<&'static str>, items: Vec<(&'static str, u32, &'static str)>| {
        let mut sc = base(name, summary, at, spawns);
        sc.floor = floor;
        sc.waves = waves;
        sc.setup = setup;
        sc.items = items;
        sc.seconds = 150;
        sc.turns = false;
        // Zombies two tiles off through a wall, being placed and not yet hunting, would have ZedWatch take over at
        // once and walk off among them: it starts with the round, by the key (run p36).
        sc.options.push(("autoLevel", "0"));
        sc
    };
    // Upstairs: the flat's hall and the landing outside it, then the street below, where the stair comes down.
    // (The hall's two west columns: its bathroom and kitchen, behind their own doors, start at x = 10753.)
    let flat = || vec![s(3.5, 0.0, 4, "fast", 0.4), s(3.5, 2.5, 3, "shambler", 0.4), s(1.0, 5.0, 2, "fast", 0.4)];
    let street = || coming(&[(-4.0, 12.0), (4.0, 13.0), (-8.0, 3.0), (-2.5, 16.5)], -1);
    let shut_in = || vec!["server:door 10751 10548 1 open", "server:door 10751 10543 1 lock", "server:window 10747 10543 1",
        "server:window 10748 10542 1", "server:alarm 10748 10543 1"];
    let mut rope = room("trapped-upstairs-rope", "Locked in an upstairs bedroom, the flat full of zombies and an alarm drawing more: sheet ropes, a hammer and nails",
        BAR_BEDROOM, 1, flat(), street(), shut_in(), vec![("Base.SheetRope", 2, "carry"), ("Base.Hammer", 1, "carry"), ("Base.Nails", 4, "carry")]);
    rope.expect_tactic = Some("climb");
    vec![
        room("trapped-upstairs-axe", "Locked in an upstairs bedroom, the flat full of zombies and an alarm drawing more, with an axe",
            BAR_BEDROOM, 1, flat(), street(), shut_in(), vec![("Base.Axe", 1, "equip")]),
        rope,
        room("trapped-upstairs-bare", "Locked in an upstairs bedroom, the flat full of zombies and an alarm drawing more, with nothing",
            BAR_BEDROOM, 1, flat(), street(), shut_in(), vec![]),
        // In the basement: the corridor outside the archive's door, then the station's ground floor by the stair down.
        room("trapped-basement-axe", "Locked in a basement archive, zombies in the corridor and an alarm drawing more down the stair, with an axe",
            POLICE_ARCHIVE, -1, vec![s(-2.0, 4.0, 4, "fast", 1.0), s(3.0, 4.0, 3, "shambler", 1.0)],
            coming(&[(-0.5, 15.5), (1.5, 14.5)], 1), vec!["server:door 10641 10399 -1 lock", "server:alarm 10643 10396 -1"],
            vec![("Base.Axe", 1, "equip")]),
    ]
}

/// What the survivor can throw: a horde on open ground with pipe bombs in the bag (and a bat), which a throw at it
/// removes more of than anything else could; and with molotovs, whose fire kills a zombie only after minutes (the
/// engine's burn rate), so none is thrown and the round is won some other way.
fn explosives() -> Vec<Scenario> {
    use place::*;
    let horde = || vec![s(15.0, 0.0, 10, "shambler", 3.0), s(17.0, 4.0, 6, "shambler", 3.0), s(19.0, -3.0, 4, "fast", 2.0)];
    let mut bombs = base("pipebomb-horde-field", "A horde of twenty coming over open ground, a bat in hand and two pipe bombs in the bag",
        FIELD, horde());
    bombs.items = vec![("Base.BaseballBat", 1, "equip"), ("Base.PipeBomb", 2, "carry")];
    bombs.seconds = 120;
    bombs.expect_tactic = Some("throw");
    let mut fire = base("molotov-horde-field", "The same horde, with two molotovs in the bag instead: fire kills too slowly to be worth a throw",
        FIELD, horde());
    fire.items = vec![("Base.BaseballBat", 1, "equip"), ("Base.Molotov", 2, "carry")];
    fire.seconds = 120;
    fire.never_tactic = Some("throw");
    vec![bombs, fire]
}

/// Reinforcements arriving every `every` seconds from a new side each time (golden-angle
/// steps), `count` at a time, alternating shamblers and fast shamblers.
/// Every third wave also drops a crawler closer in (crawlers are slow and low, and bite
/// whoever stands over them).
fn waves(first: f32, every: f32, n: u32, dist: f32, count: u32) -> Vec<(f32, Spawn)> {
    let mut out = Vec::new();
    for k in 0..n {
        let a = k as f32 * 2.399_963;
        let at = first + k as f32 * every;
        let speed = if k % 2 == 0 { "shambler" } else { "fast" };
        out.push((at, s(a.cos() * dist, a.sin() * dist, count, speed, 2.0)));
        if k % 3 == 1 {
            let b = a + 1.3;
            out.push((at, s(b.cos() * 8.0, b.sin() * 8.0, 1, "crawler", 1.0)));
        }
        // Every fourth wave brings a sprinter from farther out.
        if k % 4 == 3 {
            let c = a - 1.9;
            out.push((at, s(c.cos() * 24.0, c.sin() * 24.0, 1, "sprinter", 0.0)));
        }
    }
    out
}

/// A horde building up on a road: groups up-road and down-road and in the fields on both
/// sides to begin with, then ever larger waves from up-road, down-road and both sides,
/// mostly shamblers with fast shamblers, crawlers and the odd sprinter mixed in.
/// `along_x`: the road runs east-west (along x) rather than north-south.
fn road_horde(along_x: bool) -> (Vec<Spawn>, Vec<(f32, Spawn)>) {
    // (along the road, across it) -> (dx, dy)
    let at = |along: f32, across: f32| if along_x { (along, across) } else { (across, along) };
    let place = |along: f32, across: f32, n: u32, speed: &'static str, spread: f32| {
        let (dx, dy) = at(along, across);
        s(dx, dy, n, speed, spread)
    };
    let start = vec![
        place(18.0, 0.0, 4, "shambler", 2.0), place(-18.0, 0.0, 4, "shambler", 2.0),
        place(4.0, 12.0, 2, "shambler", 2.0), place(-4.0, -12.0, 2, "fast", 2.0),
        place(9.0, -6.0, 1, "crawler", 0.0),
    ];
    let mut waves = Vec::new();
    for k in 0..11u32 {
        let t = 15.0 + 20.0 * k as f32;
        let n = 4 + k;
        let (along, across) = match k % 4 {
            0 => (22.0, 0.0),
            1 => (-22.0, 0.0),
            2 => (3.0, 16.0),
            _ => (-3.0, -16.0),
        };
        let speed = if k % 3 == 2 { "fast" } else { "shambler" };
        waves.push((t, place(along, across, n, speed, 3.0)));
        if k % 4 == 1 { waves.push((t, place(-along * 0.4, 8.0, 1, "crawler", 1.0))); }
        if k == 5 || k == 9 { waves.push((t, place(-along * 1.2, 0.0, 1, "sprinter", 0.0))); }
    }
    (start, waves)
}

/// Fighting back: winnable fights must be won, and sustained pressure from every side must
/// be survived for minutes, killing what can be killed safely.
fn fights() -> Vec<Scenario> {
    use place::*;
    let fight = |name, summary, at, spawns, weapon: Option<&'static str>, kills: u32, seconds: u64| {
        let mut sc = base(name, summary, at, spawns);
        if let Some(w) = weapon {
            sc.items = vec![(w, 1, "equip")];
        }
        sc.expect_kills = kills;
        sc.seconds = seconds;
        sc
    };
    let mut list = vec![
        fight("fight-lone-shambler", "One shambler and an axe: kill it", FIELD,
            vec![s(9.0, 0.0, 1, "shambler", 0.0)], Some("Base.Axe"), 1, 60),
        fight("fight-unarmed-shambler", "One shambler and bare hands: shove it down and stomp it", FIELD,
            vec![s(9.0, 0.0, 1, "shambler", 0.0)], None, 1, 75),
        fight("fight-shambler-trio", "Three shamblers from one side and a baseball bat", FIELD,
            vec![s(10.0, 0.0, 3, "shambler", 2.5)], Some("Base.BaseballBat"), 3, 100),
        fight("fight-fast-pair", "Two fast shamblers and an axe", FIELD,
            vec![s(12.0, 2.0, 1, "fast", 0.0), s(-11.0, -3.0, 1, "fast", 0.0)], Some("Base.Axe"), 2, 90),
        fight("fight-crawlers", "Crawlers underfoot and a crowbar: stomp or swing them dead", FIELD,
            vec![s(4.0, 2.0, 1, "crawler", 0.0), s(-4.0, 3.0, 1, "crawler", 0.0)], Some("Base.Crowbar"), 2, 75),
        fight("fight-mixed-types", "A crawler, a shambler and a fast shambler from three sides, and an axe", FIELD,
            vec![s(5.0, -3.0, 1, "crawler", 0.0), s(11.0, 4.0, 1, "shambler", 0.0), s(-14.0, 2.0, 1, "fast", 0.0)],
            Some("Base.Axe"), 3, 100),
    ];
    // Zombies that come over a low fence lie on the floor on our side of it for seconds: the place to strike them.
    let fence = |name, summary, spawns, weapon, kills, seconds| {
        let mut sc = fight(name, summary, FENCE, spawns, Some(weapon), kills, seconds);
        sc.turns = false;
        sc
    };
    list.extend([
        fence("fight-fence-shamblers", "Three shamblers coming over a low fence one after the other, and an axe",
            vec![s(-7.0, 0.0, 1, "shambler", 0.0), s(-11.0, 1.0, 1, "shambler", 0.0), s(-15.0, -1.0, 1, "shambler", 0.0)], "Base.Axe", 3, 100),
        fence("fight-fence-fast", "Two fast shamblers coming over a low fence together, and a baseball bat",
            vec![s(-7.0, -1.0, 1, "fast", 0.0), s(-7.0, 1.0, 1, "fast", 0.0)], "Base.BaseballBat", 2, 75),
    ]);
    let wave = |name, summary, at, weapon, kills| {
        let mut sc = fight(name, summary, at, vec![s(12.0, 0.0, 3, "shambler", 2.0)], Some(weapon), kills, 300);
        sc.waves = waves(25.0, 25.0, 10, 17.0, 3);
        // A survivor out for minutes carries a few bandages.
        sc.items.push(("Base.Bandage", 3, "carry"));
        sc
    };
    list.extend([
        // Under endless reinforcements the right play is to kill what can be killed safely
        // and leave when a crowd builds, so the bar is survival plus proof of fighting back.
        wave("waves-field", "Five minutes of zombies from every side on open ground, with an axe", FIELD, "Base.Axe", 3),
        wave("waves-house", "Five minutes of zombies converging on a house, with an axe", INDOOR, "Base.Axe", 3),
        wave("waves-forest", "Five minutes of zombies from every side in the woods, with a bat", FOREST, "Base.BaseballBat", 3),
        wave("waves-town", "Five minutes of zombies from every side in town, with a crowbar", TOWN, "Base.Crowbar", 3),
    ]);
    // All four kinds at once: shamblers, fast shamblers, sprinters and crawlers.
    let mix = |name, summary, at, spawns, weapon: Option<&'static str>, kills: u32| {
        let mut sc = fight(name, summary, at, spawns, weapon, kills, 90);
        sc.expect_kills = kills;
        sc
    };
    list.extend([
        mix("fight-all-four", "One of each kind from four sides, and an axe: kill all four", FIELD,
            vec![s(10.0, 0.0, 1, "shambler", 0.0), s(0.0, 12.0, 1, "fast", 0.0), s(-22.0, 0.0, 1, "sprinter", 0.0),
                s(0.0, -5.0, 1, "crawler", 0.0)], Some("Base.Axe"), 4),
        mix("mix-all-field", "Bare hands on open ground: shamblers, fast shamblers, a sprinter and crawlers", FIELD,
            vec![s(12.0, 3.0, 6, "shambler", 3.0), s(-11.0, -4.0, 4, "fast", 2.0), s(0.0, 22.0, 1, "sprinter", 0.0),
                s(4.0, -5.0, 2, "crawler", 1.0)], None, 0),
        mix("mix-all-town", "A crowbar in town: shamblers, fast shamblers, two sprinters and crawlers", TOWN,
            vec![s(11.0, 5.0, 8, "shambler", 4.0), s(-10.0, -6.0, 4, "fast", 3.0), s(-4.0, 20.0, 2, "sprinter", 2.0),
                s(5.0, -6.0, 3, "crawler", 1.5)], Some("Base.Crowbar"), 0),
        mix("mix-all-forest", "A bat in the woods: shamblers, fast shamblers, a sprinter and crawlers", FOREST,
            vec![s(11.0, 0.0, 5, "shambler", 3.0), s(-9.0, 6.0, 3, "fast", 2.0), s(2.0, -21.0, 1, "sprinter", 0.0),
                s(-4.0, -4.0, 2, "crawler", 1.0)], Some("Base.BaseballBat"), 0),
        mix("mix-all-house", "An axe in a house: shamblers and fast shamblers outside, a sprinter and a crawler", INDOOR,
            vec![s(12.0, 0.0, 4, "shambler", 3.0), s(-12.0, 3.0, 4, "fast", 3.0), s(0.0, -20.0, 1, "sprinter", 0.0),
                s(8.0, -6.0, 1, "crawler", 0.0)], Some("Base.Axe"), 0),
        mix("horde-all-four", "A 150-zombie horde of all four kinds in groups around the survivor", FIELD,
            vec![s(16.0, 0.0, 30, "shambler", 6.0), s(-16.0, 2.0, 30, "shambler", 6.0), s(2.0, 18.0, 25, "shambler", 6.0),
                s(-2.0, -18.0, 20, "fast", 6.0), s(13.0, 13.0, 20, "fast", 5.0), s(-25.0, -20.0, 6, "sprinter", 4.0),
                s(6.0, -6.0, 5, "crawler", 3.0), s(-7.0, 7.0, 6, "crawler", 3.0), s(12.0, -14.0, 8, "shambler", 3.0)], None, 0),
        mix("horde-all-four-xl", "A 250-zombie horde of all four kinds closing from every side", FIELD,
            vec![s(18.0, 0.0, 45, "shambler", 7.0), s(-18.0, 0.0, 45, "shambler", 7.0), s(0.0, 20.0, 40, "shambler", 7.0),
                s(0.0, -20.0, 35, "fast", 7.0), s(15.0, 15.0, 30, "fast", 6.0), s(-15.0, -15.0, 25, "shambler", 6.0),
                s(-26.0, 22.0, 10, "sprinter", 4.0), s(7.0, -7.0, 10, "crawler", 4.0), s(-8.0, 8.0, 10, "crawler", 4.0)], None, 0),
    ]);
    // Roads: a horde builds up from up-road, down-road and both sides for four minutes.
    let road = |name, summary, at, along_x: bool| {
        let (start, waves) = road_horde(along_x);
        let mut sc = fight(name, summary, at, start, Some("Base.Axe"), 0, 240);
        sc.waves = waves;
        sc.items.push(("Base.Bandage", 3, "carry"));
        sc
    };
    list.extend([
        road("road-fenced", "On a road fenced on both sides as a horde builds up from up-road, down-road and every side", ROAD_FENCED, true),
        road("road-open", "On a road through open fields as a horde builds up from up-road, down-road and every side", ROAD_OPEN, false),
        road("road-forest", "On a road through woods as a horde builds up from up-road, down-road and every side", ROAD_FOREST, false),
        road("road-cornfield", "On a road beside a corn field as a horde builds up from up-road, down-road and every side", ROAD_CROPS, true),
    ]);
    let mut clear = fight("clear-lone-idle", "Clear the area: walk up to an unaware lone shambler and kill it", FIELD,
        vec![s(10.0, 3.0, 1, "shambler", 0.0)], Some("Base.Axe"), 1, 70);
    clear.aggro = false;
    clear.options.push(("combatLevel", "3"));
    list.push(clear);
    let mut treat = base("treat-wounds", "Bleeding from a cut with bandages in the pack: bandage it when it is safe", FIELD,
        vec![s(22.0, 0.0, 2, "shambler", 2.0)]);
    treat.setup = vec!["server:wound"];
    treat.items = vec![("Base.Bandage", 2, "carry")];
    treat.seconds = 45;
    treat.expect_tactic = Some("treat");
    list.push(treat);
    // Ropes and ladders: zombies never climb either.
    let mut rope_up = base("rope-up-escape", "A fast crowd closing in beside a house with a sheet rope hanging from upstairs",
        ROPE_GROUND, vec![s(-13.0, 2.0, 6, "fast", 2.0), s(4.0, 12.0, 4, "shambler", 2.0), s(6.0, -3.0, 1, "crawler", 0.0)]);
    rope_up.setup = vec!["server:rope 10747 10592 1"];
    rope_up.seconds = 50;
    rope_up.expect_tactic = Some("climb");
    list.push(rope_up);
    let mut ladder = base("ladder-escape", "A ring of fast shamblers beside a railroad car with a ladder to its roof",
        LADDER, (0..9).map(|i| {
            let a = i as f32 * std::f32::consts::TAU / 9.0;
            s(a.cos() * 12.0, a.sin() * 12.0, 1, "fast", 1.0)
        }).collect());
    ladder.seconds = 50;
    ladder.expect_tactic = Some("climb");
    list.push(ladder);
    let mut rope_down = base("rope-down-escape", "Upstairs with fast zombies on the floor and a sheet rope out of the window",
        ROPE_UPSTAIRS, vec![s(4.0, 0.0, 3, "fast", 0.5)]);
    rope_down.floor = 1;
    rope_down.setup = vec!["server:rope 10747 10592 1"];
    rope_down.seconds = 45;
    rope_down.expect_tactic = Some("climb");
    list.push(rope_down);
    // That window has nothing to tie to, so the rope is nailed: hammer and nails as well. Judged by winning: with an axe
    // in a cupboard of the house and three shamblers it kills them all untouched (runs p37-p40), which is a win as good
    // as the rope; tying from a room it is shut in is trapped-upstairs-rope's.
    let mut tie = base("tie-rope-escape", "Upstairs with shamblers on the floor, sheet ropes, a hammer and nails: by a rope it nails to the window or otherwise",
        ROPE_UPSTAIRS_BY_WINDOW, vec![s(5.0, 0.0, 3, "shambler", 0.3)]);
    tie.floor = 1;
    // An open upstairs window with no rope on it (hanging and removing one opens it).
    tie.setup = vec!["server:rope 10747 10592 1", "server:unrope 10747 10592 1"];
    tie.items = vec![("Base.SheetRope", 2, "carry"), ("Base.Hammer", 1, "carry"), ("Base.Nails", 4, "carry")];
    tie.seconds = 70;
    list.push(tie);
    let mut rest = base("rest-recovers", "Exhausted after a fight with nothing near: sit down and recover", FIELD,
        vec![s(24.0, 0.0, 1, "shambler", 0.0)]);
    rest.setup = vec!["endurance 0.2"];
    rest.aggro = false;
    rest.seconds = 50;
    rest.expect_tactic = Some("rest");
    list.push(rest);
    // Hurt: the survivor's legs and arms injured with the game's own body-part setters (the server's, `injure`), the game
    // working out from them how it limps and swings and ZedWatch reading that live (WalkInjury, the engine's combat
    // speed). Judged by survival: hurt, leaving can be the better choice, and what was removed is reported beside it.
    let hurt = |name, summary, spawns, weapon: Option<&'static str>, setup: Vec<&'static str>| {
        let mut sc = fight(name, summary, FIELD, spawns, weapon, 0, 75);
        sc.setup = setup;
        sc
    };
    list.push(hurt("hurt-limp-fracture", "A fresh fracture in the right shin, two fast shamblers and an axe",
        vec![s(11.0, 1.0, 1, "fast", 0.0), s(-9.0, 4.0, 1, "fast", 0.0)], Some("Base.Axe"), vec!["server:injure LowerLeg_R fracture 25"]));
    list.push(hurt("hurt-limp-splinted", "A splinted fracture in the left shin, three shamblers and a baseball bat",
        vec![s(10.0, 0.0, 3, "shambler", 2.5)], Some("Base.BaseballBat"), vec!["server:injure LowerLeg_L splint 3"]));
    list.push(hurt("hurt-arm-fracture", "A fresh fracture in the right forearm, three shamblers and a baseball bat",
        vec![s(10.0, 0.0, 3, "shambler", 2.5)], Some("Base.BaseballBat"), vec!["server:injure ForeArm_R fracture 25"]));
    list.push(hurt("hurt-glass-deep", "Glass in the right hand and a bandaged deep wound in the left thigh, two fast shamblers and an axe",
        vec![s(11.0, 1.0, 1, "fast", 0.0), s(-9.0, 4.0, 1, "fast", 0.0)], Some("Base.Axe"),
        vec!["server:injure Hand_R glass", "server:injure UpperLeg_L deep"]));
    list.push(hurt("hurt-random", "Three injuries drawn at random, six shamblers closing in and an axe",
        vec![s(9.0, 0.0, 2, "shambler", 1.5), s(-8.0, 3.0, 2, "shambler", 1.5), s(1.0, -10.0, 2, "shambler", 1.5)], Some("Base.Axe"),
        vec!["server:injure random 3"]));
    // Arming: the weapon ZedWatch fares best with, from wherever it is (Sense.weaponSources), equipped the game's own way
    // while there is time.
    let arm = |name, summary, items: Vec<(&'static str, u32, &'static str)>, setup: Vec<&'static str>| {
        let mut sc = fight(name, summary, FIELD, vec![s(18.0, 0.0, 1, "shambler", 0.0)], None, 1, 75);
        sc.items = items;
        sc.setup = setup;
        sc.expect_tactic = Some("arm");
        sc
    };
    list.push(arm("arm-from-inventory", "Bare-handed with an axe in the pack, one shambler coming: arm, then kill it",
        vec![("Base.Axe", 1, "carry")], vec![]));
    list.push(arm("arm-swap-better", "A plank in the hands and an axe in the pack, one shambler coming: take the axe, then kill it",
        vec![("Base.Plank", 1, "equip"), ("Base.Axe", 1, "carry")], vec![]));
    list.push(arm("arm-from-floor", "Bare-handed with an axe on the floor at the feet, one shambler coming: pick it up, then kill it",
        vec![], vec!["server:drop Base.Axe"]));
    // A weapon that breaks: a hand axe worn to its last point and one shambler (with a spare, ZedWatch rightly takes the
    // spare first). The blow that breaks it drops its head where the shambler stands (OnBreak.HeadHandler); the
    // shambler finished bare-handed, ZedWatch goes back for the head (Tactics.salvage).
    let mut salvage = fight("salvage-head", "A hand axe that breaks on the first blow: finish the shambler, then pick up the head",
        FIELD, vec![s(10.0, 0.0, 1, "shambler", 0.0)], Some("Base.HandAxe"), 0, 90);
    salvage.setup = vec!["server:wear 1"];
    salvage.expect_tactic = Some("salvage");
    salvage.expect_carries = Some("Base.HandAxeHead");
    list.push(salvage);
    // The same break with the handle to be dropped (Options.dropBroken): onto the floor once safe, wherever it is.
    let mut drop = fight("drop-handle", "A hand axe that breaks on the first blow, its handle to be dropped: finish the shambler, drop it",
        FIELD, vec![s(10.0, 0.0, 1, "shambler", 0.0)], Some("Base.HandAxe"), 0, 90);
    drop.setup = vec!["server:wear 1"];
    drop.options.push(("dropBroken", "true"));
    drop.expect_tactic = Some("drop");
    drop.expect_without = Some("Base.Handle");
    list.push(drop);
    // Nothing after the survivor, only a shambler about that has not noticed it: armed against what may come.
    let mut quiet = arm("arm-while-quiet", "Bare-handed with an axe in the pack, a shambler about that has not noticed: arm all the same",
        vec![("Base.Axe", 1, "carry")], vec![]);
    quiet.spawns = vec![s(15.0, 4.0, 1, "shambler", 0.0)];
    quiet.aggro = false;
    quiet.expect_kills = 0;
    quiet.seconds = 45;
    list.push(quiet);
    list.push(hurt("hurt-random-sprinter", "Two injuries drawn at random, one sprinter charging and an axe",
        vec![s(20.0, 0.0, 1, "sprinter", 0.0)], Some("Base.Axe"), vec!["server:injure random 2"]));
    list
}

#[derive(Serialize, Default, Clone)]
struct Outcome {
    scenario: String,
    round: u32,
    passed: bool,
    verdict: String,
    hits: u32,
    died: bool,
    engaged: bool,
    engaged_after_s: Option<f32>,
    kills: u32,
    /// Most zombies the client saw within 60 tiles at once.
    max_seen: u32,
    min_closest: f32,
    gaits: Vec<String>,
    tactics: Vec<String>,
    end_endurance: f32,
    samples: u32,
    terrain: String,
    /// The round ended before its time, its outcome settled.
    ended_early: bool,
    /// How the encounter ended: "cleared" (every zombie about dead), "got clear" (none after the survivor or able to see
    /// it for as long as zombies remember), or "" (still hunted at the end, or lost).
    won: String,
}

fn field<'a>(line: &'a str, key: &str) -> Option<&'a str> {
    let needle = format!(" {key}=");
    let start = line.find(&needle)? + needle.len();
    let rest = &line[start..];
    Some(rest.split_whitespace().next().unwrap_or(""))
}

/// Deterministic pseudo-random angle per (scenario, round) so rounds differ but reproduce.
fn rotation(name: &str, round: u32) -> f32 {
    let mut h: u64 = 1469598103934665603;
    for b in name.bytes().chain(round.to_le_bytes()) {
        h ^= b as u64;
        h = h.wrapping_mul(1099511628211);
    }
    if round <= 1 { 0.0 } else { (h % 3600) as f32 / 3600.0 * std::f32::consts::TAU }
}

/// Put the survivor where `sc` starts, and wait until the server has it there (a teleport can lag, more so across
/// floors): zombies are placed relative to where the server has it.
fn place(session: &mut Session, sc: &Scenario) -> Result<()> {
    session.client(&format!("tp {} {} {}", sc.place.0, sc.place.1, sc.floor))?;
    std::thread::sleep(Duration::from_secs(3));
    let want = format!("{},{},{}", sc.place.0.floor(), sc.place.1.floor(), sc.floor);
    for _ in 0..10 {
        let at = session.server("lua local p = ZWLabServer.player(); return math.floor(p:getX())..','..math.floor(p:getY())..','..math.floor(p:getZ())")?;
        if at.ends_with(&want) { break; }
        std::thread::sleep(Duration::from_secs(1));
    }
    Ok(())
}

/// Heal the survivor on both sides: body damage is server-authoritative, but bleeding is also tracked by the client,
/// and a survivor left bleeding dies during the next scenario.
fn heal(session: &mut Session) -> Result<()> {
    session.server("heal")?;
    session.server("endurance 1")?;
    session.client("heal")?;
    session.client("endurance 1")?;
    Ok(())
}

/// ZedWatch's options in `sc`, and what else it sets up in the survivor.
fn arm(session: &mut Session, sc: &Scenario) -> Result<()> {
    session.client("zw opt debug true")?;
    for (k, v) in &sc.options {
        session.client(&format!("zw opt {k} {v}"))?;
    }
    for cmd in &sc.setup {
        // Endurance belongs to the server in multiplayer; set it there and on the client.
        if let Some(server) = cmd.strip_prefix("server:") {
            // A stage the server could not set (no door, no room there) is a lab error, not a result.
            let ack = session.server(server)?;
            anyhow::ensure!(!ack.contains(" fail "), "setup `{server}` failed: {ack}");
            continue;
        }
        if cmd.starts_with("endurance ") {
            session.server(cmd)?;
        }
        session.client(cmd)?;
    }
    Ok(())
}

/// What the survivor is at as `sc` starts.
fn begin(session: &mut Session, sc: &Scenario) -> Result<()> {
    match sc.start {
        Start::Busy => { session.client("busy")?; }
        Start::Sitting => { session.client("sit")?; }
        Start::Act(kind) => {
            // (The item the server made has to reach the client first.)
            std::thread::sleep(Duration::from_millis(1500));
            let ack = session.client(&format!("act {kind}"))?;
            anyhow::ensure!(ack.contains("acting"), "act {kind} failed: {ack}");
        }
        Start::Car { seat, stage } => {
            let ack = session.server(&format!("car 2 0 {stage} {seat}"))?;
            anyhow::ensure!(ack.contains(" car "), "car failed: {ack}");
            // A car the server makes reaches the client a moment later (later still on a busy machine): look for it
            // again each second for up to fifteen.
            let mut ack = String::new();
            for _ in 0..15 {
                std::thread::sleep(Duration::from_secs(1));
                ack = session.client(&format!("enter {seat}"))?;
                if !ack.contains("no car") { break; }
            }
            anyhow::ensure!(ack.contains("entering"), "enter failed: {ack}");
            std::thread::sleep(Duration::from_secs(4));
        }
        _ => {}
    }
    std::thread::sleep(Duration::from_secs(2));
    Ok(())
}

fn run_one(session: &mut Session, sc: &Scenario, round: u32) -> Result<Outcome> {
    let mut out = Outcome { scenario: sc.name.into(), round, min_closest: 999.0, ..Default::default() };
    session.client("zw reset")?;
    session.client("idle")?;
    session.server("uncar")?;
    // Give a seated survivor time to finish standing up.
    std::thread::sleep(Duration::from_secs(3));
    session.client("idle")?;
    session.client("unencumber")?;
    session.client("unequip")?;
    session.server("strip")?;
    place(session, sc)?;
    out.terrain = session.client("terrain 10")?.split("ok terrain ").last().unwrap_or("").to_string();
    session.server("clear 150")?;
    session.client("cleanup 150")?;
    heal(session)?;
    arm(session, sc)?;
    for (item, count, how) in &sc.items {
        session.server(&format!("give {item} {count}"))?;
        if *how != "carry" {
            std::thread::sleep(Duration::from_millis(800));
            session.client(&format!("{how} {item}"))?;
            std::thread::sleep(Duration::from_millis(1500));
        }
    }
    begin(session, sc)?;
    let angle = if sc.turns { rotation(sc.name, round) } else { 0.0 };
    // Zombies the server creates do not always reach the client, and ones of an earlier scenario
    // can still be about: start from none, check the client's count, and create the group again
    // (up to SPAWN_ATTEMPTS times) until it has all of it and no more. A round that never does
    // is a lab error, not a result.
    let expected: u32 = sc.spawns.iter().map(|sp| sp.count).sum();
    let (mut seen, mut held) = (0, 0);
    // (Each second of the last attempt, what the client saw and what the server held: where a group went.)
    let mut trace = String::new();
    for attempt in 0..SPAWN_ATTEMPTS {
        if attempt > 0 {
            println!("    note: the client saw {seen} of {expected} zombies (the server holds {held}; seen/held each second:{trace}); spawning again");
            session.server("clear 150")?;
            session.client("cleanup 150")?;
            // The survivor may have met the first of them and gone: it starts where the scenario does, as it was.
            session.client("zw reset")?;
            session.client("idle")?;
            place(session, sc)?;
            heal(session)?;
            arm(session, sc)?;
            begin(session, sc)?;
        }
        let left = zombies_near(session)?;
        if left > 0 {
            seen = left;
            continue;
        }
        // The survivor meets them as they arrive, so what it does and takes counts from here on.
        session.client("resetHits")?;
        for sp in &sc.spawns {
            spawn(session, sp, angle)?;
        }
        // The server has them at once; they reach the client over the next seconds, a horde over more of them.
        let patience = Instant::now() + SPAWN_PATIENCE + SPAWN_PATIENCE_EACH * expected;
        trace.clear();
        loop {
            std::thread::sleep(Duration::from_millis(1000));
            seen = zombies_near(session)?;
            held = zombies_held(session)?;
            let _ = write!(trace, " {seen}/{held}");
            if staged(seen, expected) || Instant::now() >= patience {
                break;
            }
        }
        if staged(seen, expected) {
            break;
        }
    }
    if expected > 0 {
        println!("    staged: the client saw {seen} of {expected} zombies (seen/held each second:{trace})");
    }
    if !staged(seen, expected) {
        out.verdict = format!("lab error: the client saw {seen} of the {expected} zombies set up (the server held {held}; seen/held each second:{trace})");
        session.server("clear 150").ok();
        session.client("cleanup 150").ok();
        return Ok(out);
    }
    let mut saw_zombies = false;
    if sc.aggro {
        session.client("aggro 45")?;
    }
    if matches!(sc.start, Start::Manual) {
        session.client("zw on")?;
    }
    let started = Instant::now();
    let deadline = started + Duration::from_secs(sc.seconds);
    let mut last_status = String::new();
    let mut keys = sc.keys.clone();
    let mut waves = sc.waves.clone();
    let mut final_mode = String::new();
    let mut hunted = Instant::now();
    let mut unseen: Option<Instant> = None;
    while Instant::now() < deadline {
        while let Some(&(at, key, hold)) = keys.first() {
            if started.elapsed().as_secs_f32() < at { break; }
            keys.remove(0);
            session.press(key, Duration::from_millis(hold))?;
        }
        let mut spawned = false;
        while let Some(&(at, sp)) = waves.first() {
            if started.elapsed().as_secs_f32() < at { break; }
            waves.remove(0);
            spawn(session, &sp, angle)?;
            spawned = true;
        }
        // Waves are put on alert as they arrive; of those about, any that could see the survivor hunt it (the worst case
        // of their sight's roll), and one that has lost it is left to the game, which drops it once it has gone unseen
        // for as long as zombies remember.
        if spawned || (sc.aggro && hunted.elapsed() >= HUNT_EVERY) {
            if spawned {
                std::thread::sleep(Duration::from_millis(1000));
                session.client("aggro 45")?;
            } else {
                session.client("aggro 45 seen")?;
            }
            hunted = Instant::now();
        }
        std::thread::sleep(Duration::from_millis(1500));
        let line = match session.client("status") {
            Ok(line) => line,
            Err(e) => { out.verdict = format!("lab error: {e}"); break; }
        };
        out.samples += 1;
        let hits: u32 = field(&line, "hits").and_then(|v| v.parse().ok()).unwrap_or(0);
        let dead = field(&line, "dead") == Some("true");
        let closest: f32 = field(&line, "closest").and_then(|v| v.parse().ok()).unwrap_or(999.0);
        let mode = field(&line, "zw").unwrap_or("");
        final_mode = mode.to_string();
        let gait = field(&line, "gait").unwrap_or("").to_string();
        let tactic = field(&line, "tactic").unwrap_or("").to_string();
        out.end_endurance = field(&line, "end").and_then(|v| v.parse().ok()).unwrap_or(0.0);
        out.hits = out.hits.max(hits);
        out.kills = out.kills.max(field(&line, "kills").and_then(|v| v.parse().ok()).unwrap_or(0));
        out.max_seen = out.max_seen.max(field(&line, "zeds").and_then(|v| v.parse().ok()).unwrap_or(0));
        out.min_closest = out.min_closest.min(closest);
        if closest < 30.0 { saw_zombies = true; }
        if mode == "engaged" && !out.engaged {
            out.engaged = true;
            out.engaged_after_s = Some(started.elapsed().as_secs_f32());
        }
        if mode == "engaged" {
            if !out.gaits.contains(&gait) { out.gaits.push(gait); }
            if !out.tactics.contains(&tactic) { out.tactics.push(tactic); }
        }
        // Short tactics can fall between samples; the controller records every one it used.
        for t in field(&line, "used").unwrap_or("-").split(',').filter(|t| *t != "-" && !t.is_empty()) {
            if !out.tactics.iter().any(|x| x == t) { out.tactics.push(t.to_string()); }
        }
        let alive: u32 = field(&line, "zeds").and_then(|v| v.parse().ok()).unwrap_or(1);
        let aware: u32 = field(&line, "aware").and_then(|v| v.parse().ok()).unwrap_or(1);
        let forget: f32 = field(&line, "forget").and_then(|v| v.parse().ok()).unwrap_or(-1.0);
        last_status = line;
        if dead { out.died = true; break; }
        // Once the outcome is settled the rest of the round is dead time: a survival run that took a hit has lost.
        // One is won when the encounter is over, untouched (docs/direction.md, what winning is): with no waves to come,
        // every zombie about is dead ("cleared"), or none is after the survivor or could see it, and none has for as long
        // as zombies remember (the sandbox's Memory: Rules.forget), so none that came is after it any more ("got
        // clear"). (Handovers and climbs are judged by how they end, and play on.)
        let judged_by_end = sc.expect_hands_off || sc.expect_final_mode.is_some() || sc.expect_tactic.is_some();
        if !judged_by_end && out.hits > 0 {
            out.ended_early = true;
            break;
        }
        unseen = if aware == 0 { Some(unseen.unwrap_or_else(Instant::now)) } else { None };
        if out.engaged && waves.is_empty() && out.won.is_empty() {
            if alive == 0 {
                out.won = "cleared".into();
            } else if forget >= 0.0 && unseen.is_some_and(|u| u.elapsed().as_secs_f32() >= forget) {
                out.won = "got clear".into();
            }
        }
        if !judged_by_end && !out.won.is_empty() && out.kills >= sc.expect_kills {
            out.ended_early = true;
            break;
        }
    }
    session.client("aim off").ok();
    session.client("fight off").ok();
    // A survival run with no zombie anywhere near tested nothing: count it as a lab error.
    if !sc.spawns.is_empty() && !saw_zombies && out.kills == 0 && out.verdict.is_empty() {
        out.verdict = "lab error: no zombies reached the survivor's area".into();
    }
    if let Some(tactic) = sc.expect_tactic
        && out.verdict.is_empty()
        && !out.tactics.iter().any(|t| t == tactic)
    {
        out.verdict = format!("never used the {tactic} tactic");
    }
    if let Some(tactic) = sc.never_tactic
        && out.verdict.is_empty()
        && out.tactics.iter().any(|t| t == tactic)
    {
        out.verdict = format!("used the {tactic} tactic, which it never should here");
    }
    // What the survivor ends the run carrying (the game's own ItemContainer.containsTypeRecurse, on this client).
    let carries = |session: &mut Session, item: &str| {
        let reply = session.client(&format!("lua return getPlayer():getInventory():containsTypeRecurse(\"{item}\")")).unwrap_or_default();
        reply.rsplit(' ').next().map(str::trim) == Some("true")
    };
    if let Some(item) = sc.expect_carries
        && out.verdict.is_empty()
        && !carries(&mut *session, item)
    {
        out.verdict = format!("ended without {item}");
    }
    if let Some(item) = sc.expect_without
        && out.verdict.is_empty()
        && carries(&mut *session, item)
    {
        out.verdict = format!("ended still carrying {item}");
    }
    let final_ok = sc.expect_final_mode.is_none_or(|m| m == final_mode);
    if !final_ok && out.verdict.is_empty() {
        out.verdict = format!("ended {final_mode}, expected {}", sc.expect_final_mode.unwrap_or(""));
    }
    let required = sc.expect_kills;
    // A survival round passes only won: untouched at the end and still hunted is held out, not won.
    let judged_by_end = sc.expect_hands_off || sc.expect_final_mode.is_some() || sc.expect_tactic.is_some();
    let won = judged_by_end || !out.won.is_empty() || !sc.expect_engage;
    out.passed = if sc.expect_hands_off {
        out.verdict.is_empty() && !out.engaged
    } else {
        out.verdict.is_empty() && out.hits == 0 && !out.died && (out.engaged || !sc.expect_engage)
            && out.kills >= required && won
    };
    if out.verdict.is_empty() && sc.expect_hands_off {
        out.verdict = if out.passed { "stayed hands-off while fighting".into() } else { "took control from a fighter".into() };
    }
    if out.verdict.is_empty() {
        out.verdict = if out.passed && !out.won.is_empty() { format!("won untouched: {}", out.won) }
            else if out.passed { "survived untouched".into() }
            else if out.died { "died".into() }
            else if out.hits > 0 { format!("took {} hit(s)", out.hits) }
            else if out.kills < required { format!("killed {} of the {} required", out.kills, required) }
            else if !out.engaged { "never took control".into() }
            else { "held out untouched, still hunted".into() };
    }
    let dump = session.client("zw dump").unwrap_or_default();
    println!("  {} round {}: {} | {}\n    {}", sc.name, round, out.verdict, last_status.split("ok status ").last().unwrap_or(""),
        dump.split("ok zw ").last().unwrap_or(""));
    session.client("zw reset").ok();
    session.server("clear 150").ok();
    session.client("cleanup 150").ok();
    if out.died {
        session.wait_client("[ZWLAB] RESPAWNED", Duration::from_secs(120)).context("respawn after death")?;
        std::thread::sleep(Duration::from_secs(5));
    }
    Ok(out)
}

/// How often zombies that hunt the survivor are told of it again.
const HUNT_EVERY: Duration = Duration::from_secs(8);
/// How often a scenario's zombies are created when they did not all reach the client within SPAWN_PATIENCE, and
/// SPAWN_PATIENCE_EACH more for each of them.
const SPAWN_ATTEMPTS: u32 = 4;
const SPAWN_PATIENCE: Duration = Duration::from_secs(10);
const SPAWN_PATIENCE_EACH: Duration = Duration::from_millis(200);
/// How often a round that ended in a lab error is played.
const ROUND_ATTEMPTS: u32 = 3;

/// The zombies the client sees within 45 tiles.
fn zombies_near(session: &mut Session) -> Result<u32> {
    Ok(session.client("lua return #ZWLab.zombiesNear(45)")?.rsplit(' ').next().and_then(|v| v.trim().parse().ok()).unwrap_or(0))
}

/// The zombies the server holds (its cell's list): what it made of a group, beside what reached the client.
fn zombies_held(session: &mut Session) -> Result<u32> {
    Ok(session.server("lua return getCell():getZombieList():size()")?.rsplit(' ').next().and_then(|v| v.trim().parse().ok()).unwrap_or(0))
}

/// Is a group of `expected` zombies staged when the client sees `seen`? A small group in full, and none
/// besides; of a horde, nine in ten.
fn staged(seen: u32, expected: u32) -> bool {
    expected == 0 || (seen * 10 >= expected * 9 && seen <= expected + expected / 10)
}

/// Place one group of zombies relative to the survivor, rotated by the round's angle.
fn spawn(session: &mut Session, sp: &Spawn, angle: f32) -> Result<()> {
    let (dx, dy) = (sp.dx * angle.cos() - sp.dy * angle.sin(), sp.dx * angle.sin() + sp.dy * angle.cos());
    let crawler = sp.speed == "crawler";
    let speed = if crawler { "shambler" } else { sp.speed };
    // One zombie per command: several created in the same server tick do not always reach
    // the client.
    for _ in 0..sp.count {
        let tail = format!("{dx:.1} {dy:.1} 1 {speed} {:.1}{}", sp.spread, if crawler { " crawler" } else { "" });
        session.server(&if sp.dz == 0 { format!("spawn {tail}") } else { format!("spawnz {} {tail}", sp.dz) })?;
    }
    Ok(())
}

fn write_report(dir: &Path, outcomes: &[Outcome]) -> Result<()> {
    std::fs::write(dir.join("report.json"), serde_json::to_string_pretty(outcomes)? + "\n")?;
    let passed = outcomes.iter().filter(|o| o.passed).count();
    let mut md = format!("# ZedWatch scenario report\n\n{passed}/{} runs passed (survival runs: no zombie damage, no death, ZedWatch took control; handover runs: control ended where required).\n\n", outcomes.len());
    md.push_str("| Scenario | Round | Result | Hits | Kills | Closest | Took control after | Gaits | Tactics | End endurance | Terrain (r=10) |\n");
    md.push_str("|---|---|---|---|---|---|---|---|---|---|---|\n");
    for o in outcomes {
        let _ = writeln!(md, "| {} | {} | {} {} | {} | {} | {:.1} | {} | {} | {} | {:.2} | {} |", o.scenario, o.round,
            if o.passed { "PASS" } else { "FAIL" }, o.verdict, o.hits, o.kills, o.min_closest,
            o.engaged_after_s.map(|s| format!("{s:.1}s")).unwrap_or_else(|| "-".into()),
            o.gaits.join(", "), o.tactics.join(", "), o.end_endurance, o.terrain);
    }
    std::fs::write(dir.join("report.md"), md)?;
    Ok(())
}

/// A session ready for scenarios: its server and client up, the client joined.
fn open(game: &Path, dir: &Path, fixtures: &[PathBuf]) -> Result<Session> {
    let mut session = Session::start(game, dir, fixtures)?;
    session.wait_ready(Duration::from_secs(900))?;
    session.server("lua SandboxOptions.instance:getOptionByName(\"Zombies\"):setValue(4); return 1").ok();
    Ok(session)
}

pub fn run(game: &Path, evidence: &Path, fixtures: &[PathBuf], scenarios: &[Scenario], rounds: u32, start_round: u32) -> Result<()> {
    let mut session = open(game, evidence, fixtures)?;
    let report = session.dir.clone();
    let mut sessions = 1;
    let mut outcomes = Vec::new();
    for round in start_round..start_round + rounds {
        for sc in scenarios {
            println!("scenario {} (round {round}): {}", sc.name, sc.summary);
            let mut outcome = Outcome::default();
            for attempt in 0..ROUND_ATTEMPTS {
                outcome = run_one(&mut session, sc, round).unwrap_or_else(|e| Outcome {
                    scenario: sc.name.into(), round, verdict: format!("lab error: {e:#}"), ..Default::default()
                });
                if !outcome.verdict.starts_with("lab error") {
                    break;
                }
                println!("  {} round {round}: {}{}", sc.name, outcome.verdict, if attempt + 1 < ROUND_ATTEMPTS { "; playing it again" } else { "" });
                // A group the server holds but the client never shows in full is a session gone stale (run m34: the
                // server held all 150 of a horde, the client 32, deep in a catalog; a new session showed all of them
                // at once): it is played again in a new session, beside the first in the evidence.
                if attempt + 1 < ROUND_ATTEMPTS && outcome.verdict.contains("the client saw") {
                    drop(session);
                    sessions += 1;
                    let dir = report.join(format!("session-{sessions}"));
                    println!("    note: a new session for it ({})", dir.display());
                    session = open(game, &dir, fixtures)?;
                }
            }
            outcomes.push(outcome);
            write_report(&report, &outcomes)?;
        }
    }
    let passed = outcomes.iter().filter(|o| o.passed).count();
    println!("{passed}/{} runs passed; report: {}", outcomes.len(), report.join("report.md").display());
    Ok(())
}
