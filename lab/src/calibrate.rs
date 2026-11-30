//! Measured facts about the engine, from the lab's combat traces (`zw-lab scenario` runs).
//!
//! Some of the engine's timing is in no file: how long a zombie reels from a blow before it
//! comes on again, how long a shove staggers one, how long a bite or a crawler's attack leaves
//! the survivor reeling. And what it takes to kill a zombie varies with the engine's dice and
//! with what its formula for a blow leaves to them. The lab's trace stamps every state change of
//! the survivor and of the zombies near it, and every blow that hits one; `zw-lab calibrate` reads every trace under `.lab/` and writes, for each
//! quantity, how often it was seen and its least, median and greatest value to `Measured.lua`,
//! which ships with the mod. A reading under half or over twice the median is another event
//! cutting in (a state change the trace missed, a zombie left standing), not the reaction, and
//! is set aside and counted. Rules takes the doom, normal and happy values from it: the worst
//! reading, the median and the best. Only runs written by the game build of the newest trace
//! count, so after a game update one scenario run and then `zw-lab calibrate` start the record
//! afresh from the updated game, and a run whose game ran under 15 frames a second (the machine
//! busy elsewhere) is left out, its timings being the machine's; `--check` fails when the file
//! no longer matches the traces at hand.

use anyhow::{Context, Result, bail};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// Zombie states that mean it is coming on again (a reaction that ends in any other state was
/// cut short: knocked down, hit again, killed).
const RECOVERED: &[&str] = &[
    "WalkTowardState",
    "LungeState",
    "LungeNetworkState",
    "ZombieIdleState",
    "AttackState",
    "PathFindState",
    "ZombieTurnAlerted",
    "ZombieFaceTargetState",
];

/// The measured quantities, in the order they are written, with what each is.
const QUANTITIES: &[(&str, &str)] = &[
    ("hitReaction", "s from a zombie's reaction to a blow until it comes on again"),
    ("shoveStagger", "s from a zombie's stagger from a shove until it comes on again (knock-downs excluded)"),
    ("lunge", "how fast a lunging zombie goes, over its animation's pace (GameFacts.speeds)"),
    ("hitPush", "tiles a blow a zombie reels from moves it away, from its reaction until it comes on again"),
    ("shovePush", "tiles a shove moves a zombie away, from its stagger until it comes on again (knock-downs excluded)"),
    ("moveStart", "s from the survivor starting to move, looking about where it goes, until it goes at full pace (as if it stood still that long)"),
    ("moveTurn", "the same for one that must turn round to go there"),
    ("moveStop", "s the survivor goes on at its pace as it comes to a stand for a strike pressed on the move"),
    ("moveBack", "s from the survivor, on its way, going on that way until it goes another, over two thirds of the way round, both at their paces"),
    ("downFall", "s from a zombie's stagger or fall until it lies on the ground"),
    ("downLie", "s a knocked-down zombie lies before it starts to get up"),
    ("downGetUp", "s from a zombie starting to get up until it comes on again"),
    ("recoil", "s the survivor reels after a bite or a crawler's attack"),
    ("bump", "s the survivor is bumping a zombie it has run into when that does not end in a fall (until it moves or idles again)"),
    ("bumpStart", "s from the survivor, standing, starting to run until it bumps a zombie at hand"),
    ("bumpPace", "tiles a second the survivor goes on at while it is bumping"),
    ("bumpStagger", "s from a zombie being bumped until it comes on again"),
    ("fall", "s from a bump that ends in a fall until the survivor has got up (moves or idles again)"),
    ("hitDelay", "s a swing's blow lands after its animation's collision point (a blow not aimed at the floor, at the combat speed the engine rolled for it)"),
    ("release", "share of a swing's clip, at that speed, after which the survivor can act again"),
    ("meleeDelay", "units a second the melee delay after a strike runs down at"),
    ("turn", "radians a second the survivor's look closes on a new facing during a strike, until the guard's cone covers it"),
    ("turnIdle", "the same standing idle (a floor strike turns it not at all)"),
    ("idleWait", "s from becoming idle, the look off the facing, until the body starts to turn"),
    ("idleWaitAbout", "the same when it is off by more than a turn-around's twist (the engine turns about then)"),
    ("biteNear", "s a zombie lunging at the survivor goes on within the reach of its bite before it starts it"),
    ("biteLand", "s from a standing zombie's bite starting until the survivor is seen hurt by it"),
    ("turnCarry", "s from a strike pressed while the look was still turning until the look is no farther off its facing than at the press (the body carrying on its turn first)"),
    ("turnCarryAngle", "radians the look got farther off its facing meanwhile"),
    ("damage", "what a killed zombie's blows but the last did of the damage the engine's formula expects of them; under the least of it no kill would have come sooner than it did, over the greatest none later"),
    ("climbLate", "s later than its clips say that a climbing zombie lies down, stands up again or is done"),
    ("crawlerReact", "s from a crawler's attack starting until the survivor reels from it, whether or not it wounds"),
    ("crawlerReel", "s the survivor reels from a crawler's attack"),
    ("crawlerAgain", "s from a crawler's attack that takes hold starting until it starts its next one"),
];

/// A turn counts once the look was left this many degrees outside the guard's cone, so that
/// a frame more or less does not decide its rate.
const TURN_MIN_OUTSIDE: f64 = 30.0;
/// A rise of this many degrees between two looks is a new facing (a turn starting).
const TURN_JUMP: f64 = 10.0;
/// A look closing on the facing this many degrees a second has started to turn (an idle body
/// steps a few degrees a frame before it does).
const TURN_STARTED: f64 = 120.0;
/// Quantities whose far readings are the point, not another event cutting in: every reading is
/// kept (a wait or a carry-on is mostly none, now and then far longer, and doom takes the longest;
/// a kill is whole, its dice and all, and doom takes the one that took the most).
const UNCLUSTERED: &[&str] = &["idleWait", "idleWaitAbout", "turnCarry", "turnCarryAngle", "damage", "hitPush", "climbLate"];
/// A reading this many times under or over the median is another event cutting in.
const CLUSTER: f64 = 2.0;
/// ... and of a quantity that a clip alone decides, this many: a crawler's attack now and then plays its start
/// twice before it takes hold (one of 38 did), which is not how long one takes; a bumped zombie out of the
/// trace's reach is seen again only once it has come back.
const TIGHTER: f64 = 1.5;
const TIGHT: &[&str] = &["crawlerReact", "bumpStagger"];
/// A bump this many ms after the survivor started to run is one of what was at hand.
const AT_HAND: u64 = 150;
/// A rise of this many degrees between two looks during a strike is a new facing (a hit
/// reaction turning the survivor, say), not its body carrying on its turn: the fastest
/// carry-on traced rose 18 degrees a frame, a new facing 80.
const FACING_JUMP: f64 = 45.0;

/// The constants of an engine formula in `GameFacts.lua` (its `formulas`, from the game's code).
fn formula(facts: &str, name: &str) -> Result<Vec<f64>> {
    let key = format!("[\"{name}\"] = {{");
    let at = facts.find(&key).with_context(|| format!("GameFacts.lua has no {name}: run `zw-lab facts`"))?;
    let rest = &facts[at + key.len()..];
    Ok(rest[..rest.find('}').unwrap_or(0)].split(',').filter_map(|v| v.trim().parse().ok()).collect())
}
/// A standing zombie's bite is seen hurting the survivor this soon after it starts, and no
/// later (a crawler's lands later: its attacks are left out).
const BITE_SEEN: (f64, f64) = (0.4, 0.8);

/// The sides of a bite from the game's code (`GameFacts.lua`, testDotSideEnum's constants): the
/// dot against the survivor's look a zombie must be over to be in front (the guard's cone) and
/// under to be behind.
struct Sides {
    front: f64,
    behind: f64,
}

impl Sides {
    fn read(facts: &str) -> Result<Sides> {
        let values = formula(facts, "IsoGameCharacter.testDotSideEnum")?;
        match values.as_slice() {
            [front, _, behind, _] => Ok(Sides { front: *front, behind: *behind }),
            _ => bail!("testDotSideEnum in GameFacts.lua has an unexpected shape: {values:?}"),
        }
    }

    /// The guard cone's half-angle in degrees.
    fn cone(&self) -> f64 {
        self.front.acos().to_degrees()
    }
}

/// What a run's trace says happened, in order, stamped in game milliseconds.
#[derive(Default)]
struct Events {
    /// The survivor's state changes: when, the state, its attack type ("-": none), whether it
    /// is shoving, whether it aims at the floor.
    survivor: Vec<(u64, String, String, bool, bool)>,
    /// For each of those, the angle (degrees) between where it looked and its facing then,
    /// when the trace gives both (since run m13).
    survivor_gap: Vec<Option<f64>>,
    /// The zombies' state changes: when, which, the state, the attack outcome ("-": none),
    /// where it stands against the survivor's facing (1: dead ahead).
    zombies: Vec<(u64, String, String, String, Option<f64>)>,
    /// A bite that got through, every frame until its clip ends: when, which, where it stands
    /// against the survivor's look and (traced since run m14) its facing.
    bites: Vec<(u64, String, f64, Option<f64>)>,
    /// The angle between where the survivor looks and its facing, in degrees.
    looks: Vec<(u64, f64)>,
    /// When the survivor pressed a strike (a swing or a shove).
    swings: Vec<u64>,
    /// The same with what it struck with: when, the weapon's type, whether it is a shove.
    strikes: Vec<(u64, String, bool)>,
    /// The combat speed the engine rolled for each of them (since run m24).
    speeds: Vec<Option<f64>>,
    /// The melee delay running down after a strike, every frame (since run m24).
    delays: Vec<(u64, f64)>,
    /// For each swing the trace says: whether the survivor aimed at the floor as it pressed
    /// (since run m13; none: not told).
    floors: Vec<(u64, Option<bool>)>,
    /// A blow that hit a zombie.
    hits: Vec<Hit>,
    /// What each zombie's clothes keep off a blow at each body part (percent, 0 to 16), before the
    /// sandbox's factor and cap (since run m22).
    armour: HashMap<String, Vec<f64>>,
    /// The sandbox's armour factor and cap (since run m23).
    lore: Option<(f64, f64)>,
    /// A zombie's health and whether it crawls, as its state changed: when, which, the state.
    healths: Vec<(u64, String, String, f64, bool)>,
    /// The survivor's damage multipliers and its endurance, as a status line gave them.
    mods: Vec<(u64, f64, f64)>,
    /// When a crawler's attack started: when, which.
    crawls: Vec<(u64, String)>,
    /// Where a zombie near the survivor is, every frame it moves (since run m22): when, which, where.
    places: Vec<(u64, String, f64, f64)>,
    /// Where the survivor is, every frame it moves (since run m22), and where it looked at each of its
    /// state changes (`survivor`'s order).
    own: Vec<(u64, f64, f64)>,
    survivor_look: Vec<Option<(f64, f64)>>,
    /// Each zombie's walk type, as the trace last gave it.
    walks: HashMap<String, String>,
    /// When a zombie near the survivor died.
    deaths: Vec<u64>,
    /// When the survivor was seen hurt by a zombie.
    damage: Vec<u64>,
}

/// A blow that hit a zombie: when, which, how far off it was, its health before it, and how many blows
/// it had taken before by the engine's own count (since run m22).
#[derive(Clone)]
struct Hit {
    t: u64,
    id: String,
    d: f64,
    hp: f64,
    taken: Option<u32>,
}

/// The `key=value` field of a trace line.
fn field<'a>(fields: &[&'a str], key: &str) -> Option<&'a str> {
    fields.iter().find_map(|f| f.strip_prefix(key).and_then(|v| v.strip_prefix('=')))
}

fn events(text: &str) -> Events {
    let mut ev = Events::default();
    // DAMAGE lines carry no stamp of their own: the log's `st:` clock, set against a stamped line's.
    let mut offset: Option<i64> = None;
    for line in text.lines() {
        let Some(at) = line.find("[ZWLAB] ") else { continue };
        let st = line.find(" st:").and_then(|s| line[s + 4..].split('>').next()).and_then(|v| v.replace(',', "").parse::<i64>().ok());
        let fields: Vec<&str> = line[at + 8..].split(' ').collect();
        let stamp = fields.get(1).filter(|v| v.len() == 13).and_then(|v| v.parse::<u64>().ok());
        if let (Some(s), Some(st)) = (stamp, st) {
            offset = Some(s as i64 - st);
        }
        match (fields.as_slice(), stamp) {
            (["PSTATE", _, state, atk, ..], Some(t)) => {
                ev.survivor.push((t, state.to_string(), atk.to_string(), field(&fields, "shove") == Some("true"), field(&fields, "floor") == Some("true")));
                let vector = |k: &str| -> Option<(f64, f64)> {
                    let (x, y) = field(&fields, k)?.split_once(',')?;
                    Some((x.parse().ok()?, y.parse().ok()?))
                };
                let gap = match (vector("face"), vector("look")) {
                    (Some((fx, fy)), Some((lx, ly))) => {
                        let (nf, nl) = ((fx * fx + fy * fy).sqrt(), (lx * lx + ly * ly).sqrt());
                        (nf > 1e-6 && nl > 1e-6).then(|| ((fx * lx + fy * ly) / (nf * nl)).clamp(-1.0, 1.0).acos().to_degrees())
                    }
                    _ => None,
                };
                ev.survivor_gap.push(gap);
                ev.survivor_look.push(vector("look"));
                if *state == "SwipeStatePlayer" {
                    ev.floors.push((t, field(&fields, "floor").map(|v| v == "true")));
                }
            }
            (["ZSTATE", _, id, state, outcome, ..], Some(t)) => {
                let dot = field(&fields, "dot").and_then(|v| v.parse().ok());
                ev.zombies.push((t, id.to_string(), state.to_string(), outcome.to_string(), dot));
                if let Some(hp) = field(&fields, "hp").and_then(|v| v.parse().ok()) {
                    ev.healths.push((t, id.to_string(), state.to_string(), hp, field(&fields, "crawl") == Some("true")));
                }
                if *state == "AttackState" && *outcome == "start" && field(&fields, "crawl") == Some("true") {
                    ev.crawls.push((t, id.to_string()));
                }
            }
            (["ZHIT", _, id, ..], Some(t)) => {
                if let (Some(d), Some(hp)) = (field(&fields, "d").and_then(|v| v.parse().ok()), field(&fields, "hp").and_then(|v| v.parse().ok())) {
                    ev.hits.push(Hit { t, id: id.to_string(), d, hp, taken: field(&fields, "ht").and_then(|v| v.parse().ok()) });
                }
            }
            (["ZP", _, id, at], Some(t)) => {
                if let Some((x, y)) = at.split_once(',').and_then(|(x, y)| Some((x.parse().ok()?, y.parse().ok()?))) {
                    ev.places.push((t, id.to_string(), x, y));
                }
            }
            (["PP", _, at], Some(t)) => {
                if let Some((x, y)) = at.split_once(',').and_then(|(x, y)| Some((x.parse().ok()?, y.parse().ok()?))) {
                    ev.own.push((t, x, y));
                }
            }
            (["ZARM", _, id, ..], _) => {
                if let Some(def) = field(&fields, "def") {
                    let parts: Vec<f64> = def.split(',').filter_map(|v| v.parse().ok()).collect();
                    ev.armour.insert(id.to_string(), if parts.len() == 17 { parts } else { vec![0.0; 17] });
                }
            }
            (["LORE", ..], _) => {
                if let (Some(f), Some(c)) = (field(&fields, "armour").and_then(|v| v.parse().ok()), field(&fields, "most").and_then(|v| v.parse().ok())) {
                    ev.lore = Some((f, c));
                }
            }
            (["ZNEAR", _, id, ..], _) => {
                if let Some(walk) = field(&fields, "walk") {
                    ev.walks.insert(id.to_string(), walk.to_string());
                }
            }
            (["ACK", ..], Some(t)) => {
                if let (Some(m), Some(e)) = (field(&fields, "mods").and_then(|v| v.parse().ok()), field(&fields, "end").and_then(|v| v.parse().ok())) {
                    ev.mods.push((t, m, e));
                }
            }
            (["ZBITE", _, id, ..], Some(t)) => {
                if let Some(look) = field(&fields, "look").and_then(|v| v.parse().ok()) {
                    ev.bites.push((t, id.to_string(), look, field(&fields, "dot").and_then(|v| v.parse().ok())));
                }
            }
            (["LOOK", _, gap], Some(t)) => {
                if let Ok(g) = gap.parse() {
                    ev.looks.push((t, g));
                }
            }
            (["SWING", _, weapon, rest @ ..], Some(t)) => {
                ev.swings.push(t);
                ev.strikes.push((t, weapon.to_string(), rest.first() == Some(&"true")));
                ev.speeds.push(field(&fields, "cs").and_then(|v| v.parse().ok()));
            }
            (["MD", _, left], Some(t)) => {
                if let Ok(v) = left.parse() {
                    ev.delays.push((t, v));
                }
            }
            (["KILL", ..], _) => {
                if let (Some(o), Some(st)) = (offset, st) {
                    ev.deaths.push((st + o) as u64);
                }
            }
            (["DAMAGE", ..], _) => {
                if let (Some(o), Some(st)) = (offset, st) {
                    ev.damage.push((st + o) as u64);
                }
            }
            _ => {}
        }
    }
    ev
}

/// The survivor's last traced state at or before `t`.
fn survivor_at(ev: &Events, t: u64) -> Option<&(u64, String, String, bool, bool)> {
    ev.survivor.iter().take_while(|s| s.0 <= t).last()
}

/// What the survivor was doing when traced at `t`, for the pace its look turns at: a strike
/// not aimed at the floor ("turn"), standing idle with nothing pressed ("turnIdle"), or
/// anything else (None: moving, reeling, a floor strike, which does not turn the body at all).
fn turning(ev: &Events, t: u64) -> Option<&'static str> {
    let s = survivor_at(ev, t)?;
    match s.1.as_str() {
        "SwipeStatePlayer" if !s.4 => Some("turn"),
        "IdleState" if s.2 == "-" && !s.3 => Some("turnIdle"),
        _ => None,
    }
}

/// Add one trace's turns to `out`: for each new facing that left the look over
/// TURN_MIN_OUTSIDE degrees outside the guard's cone (`cone`, its half-angle), how fast the
/// look closed in (radians a second) until the cone covered the facing: during a strike (the
/// swing state, where the body turns at about half its free pace), when the cone covered it
/// in one, or standing idle, when idle from the turn's first look to that moment (an idle
/// body waits a frame or few before it turns, which this counts in). The turn is timed from a
/// frame before the first look that shows it, the earliest the facing can have changed: the
/// slow end, which is the worse one.
fn turns(ev: &Events, cone: f64, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut prev: Option<(u64, f64)> = None;
    // A turn under way: when its facing was first seen, how far out the look was, what the
    // survivor was doing then, and the next look's stamp (a frame on).
    let mut turn: Option<(u64, f64, Option<&'static str>, Option<u64>)> = None;
    for &(t, gap) in &ev.looks {
        if prev.is_some_and(|(_, g)| gap >= g + TURN_JUMP) {
            turn = (gap >= cone + TURN_MIN_OUTSIDE).then(|| (t, gap, turning(ev, t), None));
        } else if let Some((t0, g0, from, next)) = turn {
            let next = next.unwrap_or(t);
            let now = turning(ev, t);
            if now == Some("turnIdle") && from != now {
                // Idle only since part way through: not an idle turn.
                turn = None;
            } else if gap <= cone {
                let secs = (t - t0 + next.saturating_sub(t0)) as f64 / 1000.0;
                if let (Some(q), true) = (now, secs > 0.0) {
                    out.entry(q).or_default().push((g0 - cone).to_radians() / secs);
                }
                turn = None;
            } else {
                turn = Some((t0, g0, from, Some(next)));
            }
        }
        prev = Some((t, gap));
    }
}

/// Add one trace's carry-ons to `out`: for each strike pressed while the body was still
/// turning about (its look, traced the frame before the press's, over `goes_on` degrees off
/// the facing it turned to: shouldBeTurningAround's first constant, while over which a turn
/// about goes on), how long from the press until the look was closer to its new facing than
/// at the press ("turnCarry", seconds), and how much farther off it got meanwhile
/// ("turnCarryAngle", radians). A frame is the longest a run kept at MIN_FPS has. The engine
/// keeps a turn animation's own rotation for a while (AnimationPlayer.interpolateBodyAngle's
/// deferred rotation), so a body turning one way when its facing jumps to the other side of
/// its look carries on away from it first. During the strike the facing holds: a reading
/// ends with the survivor's next state that is not the strike, or a new facing
/// (FACING_JUMP), and one cut short is not kept.
fn carries(ev: &Events, goes_on: f64, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let frame = (1000.0 / MIN_FPS).ceil() as u64;
    for &t in &ev.swings {
        let Some(k) = ev.looks.iter().rposition(|l| l.0 <= t) else { continue };
        let (tp, g0) = ev.looks[k];
        if t - tp > frame || k == 0 || tp - ev.looks[k - 1].0 > frame || ev.looks[k - 1].1 <= goes_on {
            continue;
        }
        let end = ev.survivor.iter().find(|s| s.0 > t && s.1 != "SwipeStatePlayer").map_or(u64::MAX, |s| s.0);
        let (mut peak, mut prev) = (g0, g0);
        for &(tl, g) in &ev.looks[k + 1..] {
            if tl >= end || g >= prev + FACING_JUMP {
                break;
            }
            peak = peak.max(g);
            if g < g0 {
                out.entry("turnCarry").or_default().push((tl - t) as f64 / 1000.0);
                out.entry("turnCarryAngle").or_default().push((peak - g0).to_radians());
                break;
            }
            prev = g;
        }
    }
}

/// A melee weapon's script values that decide its blow's damage (the generated `weapons.lua`), and its type.
#[derive(Clone)]
struct Weapon {
    kind: String,
    least: f64,
    most: f64,
    range: f64,
}

/// Every weapon's script values in `weapons.lua`, by the type name the trace gives a swing; bare
/// hands' own (the engine's shove) aside.
fn weapons(text: &str) -> HashMap<String, Weapon> {
    let num = |line: &str, key: &str| -> Option<f64> {
        let at = line.find(&format!(" {key} = "))? + key.len() + 4;
        line[at..].split(|c: char| !c.is_ascii_digit() && c != '.').next()?.parse().ok()
    };
    text.lines()
        .filter(|line| !line.contains("\"unarmed\""))
        .filter_map(|line| {
            let name = line.split("name = \"").nth(1)?.split('"').next()?;
            let kind = line.split("type = \"").nth(1).and_then(|k| k.split('"').next()).unwrap_or_default().to_string();
            Some((name.to_string(), Weapon { kind, least: num(line, "minDamage")?, most: num(line, "maxDamage")?, range: num(line, "range")? }))
        })
        .collect()
}

/// What the engine makes of a blow's damage (`GameFacts.lua`), at weapon level 0 with no
/// further modifiers: the weapon's mean roll times the base multiplier, split for a first
/// target, times what a zombie receives and the melee reduction, times the reach factor of how
/// far off it lands (Rules.damage, Rules.rangeDel).
struct BlowModel {
    base: f64,
    split: f64,
    received: f64,
    reduction: f64,
    factor: f64,
    least: f64,
    close: f64,
    /// From which blow on a zombie takes more of each, and how much (IsoGameCharacter.Hit).
    repeat_from: u32,
    repeat_less: f64,
    repeat_times: f64,
}

impl BlowModel {
    fn read(facts: &str) -> Result<BlowModel> {
        let hit = formula(facts, "CombatManager.getHitDamage")?;
        let reach = formula(facts, "CombatManager.getRangeDel")?;
        let repeated = formula(facts, "IsoGameCharacter.Hit")?;
        let combat = |key: &str| -> Result<f64> {
            let at = facts.find(&format!(" {key} = ")).with_context(|| format!("GameFacts.lua has no {key}: run `zw-lab facts`"))? + key.len() + 4;
            facts[at..].split(|c: char| !c.is_ascii_digit() && c != '.').next().and_then(|v| v.parse().ok()).with_context(|| format!("{key} in GameFacts.lua is no number"))
        };
        let (Some(split), [_, _, factor, least, close, ..], [_, _, from, less, times, ..]) = (hit.first(), reach.as_slice(), repeated.as_slice()) else {
            bail!("getHitDamage, getRangeDel or Hit in GameFacts.lua has an unexpected shape");
        };
        Ok(BlowModel {
            base: combat("BASE_WEAPON_DAMAGE_MULTIPLIER")?,
            split: *split,
            received: combat("NON_PLAYER_RECEIVED_DAMAGE_MULTIPLIER")?,
            reduction: combat("GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER")?,
            factor: *factor,
            least: *least,
            close: *close,
            repeat_from: *from as u32,
            repeat_less: *less,
            repeat_times: *times,
        })
    }

    /// What the n-th blow a zombie takes does, over the first.
    fn weight(&self, n: u32) -> f64 {
        if n < self.repeat_from { 1.0 } else { (n as f64 - self.repeat_less) * self.repeat_times }
    }

    /// The damage the formula expects of a blow of `w` that lands `d` tiles off.
    fn blow(&self, w: &Weapon, d: f64) -> f64 {
        let reach = self.factor * d / w.range;
        let reach = if reach < self.least { self.close } else { reach };
        (w.least + w.most) / 2.0 * self.base / self.split * self.received * self.reduction * reach
    }
}

/// The endurance over which the moodle cuts a blow none (GameFacts' first ENDURANCE threshold).
fn fresh(facts: &str) -> Result<f64> {
    let at = facts.find(" ENDURANCE = {").context("GameFacts.lua has no ENDURANCE moodle: run `zw-lab facts`")?;
    let list = &facts[at + " ENDURANCE = {".len()..];
    list.split([',', '}']).next().and_then(|v| v.trim().parse().ok()).context("GameFacts.lua's ENDURANCE moodle has no thresholds")
}

/// Zombie states on the ground: a blow then counts as a floor blow.
fn on_floor(state: &str) -> bool {
    ["OnGround", "FallDown", "GetUp"].iter().any(|s| state.contains(s))
}

/// What the blows that killed a zombie did of what the formula expects of them (`BlowModel`), for
/// each zombie that died of weapon blows the formula can speak for, all of them. Each hit it alone,
/// standing, not aimed at the floor, by a survivor over `fresh` endurance. A single blow rolls too
/// widely to judge by (and the engine's critical hits and the part it lands on are not in the
/// formula), but a kill is what a plan counts on. The killing blow only says that it did what was
/// left, so each kill gives the share its other blows did (`damage`), the share of the formula from
/// which on a plan would have had it dead a blow sooner (`damageSooner`: its health over what all
/// but the last were expected to do), and the share under which it would have taken a blow more
/// (`damageLater`: its health over what all of them were). A zombie killed by one blow has none of the
/// first two. A zombie that lived, or that died otherwise, has no kill to judge by.
fn damages(ev: &Events, model: &BlowModel, weapons: &HashMap<String, Weapon>, fresh: f64, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut zombies: Vec<&str> = ev.hits.iter().map(|h| h.id.as_str()).collect();
    zombies.sort_unstable();
    zombies.dedup();
    'zombies: for id in zombies {
        let hits: Vec<_> = ev.hits.iter().filter(|h| h.id == id).collect();
        let last = hits[hits.len() - 1].t;
        // Dead: no more of it alive in the trace, and a death before the survivor's next hit.
        let next = ev.hits.iter().map(|h| h.t).filter(|t| *t > last).min().unwrap_or(u64::MAX);
        if ev.healths.iter().any(|h| h.1 == id && h.0 >= last && h.3 > 0.0) || !ev.deaths.iter().any(|t| (last..next).contains(t)) {
            continue;
        }
        let through = ev.lets_through(id);
        // Its health before the first blow and before the latest, and what the blows before the latest, and
        // all, were expected to do.
        let (mut health, mut left, mut before, mut expected, mut blows) = (None, 0.0, 0.0, 0.0, 0);
        for Hit { t, d, hp, taken, .. } in hits {
            // The strike it belongs to, and when the next one is pressed.
            let Some(k) = ev.strikes.iter().rposition(|s| s.0 <= *t) else { continue 'zombies };
            let (pressed, weapon, shove) = &ev.strikes[k];
            if *shove || !weapons.contains_key(weapon) {
                continue;
            }
            let ends = ev.strikes.get(k + 1).map_or(u64::MAX, |s| s.0);
            let alone = !ev.hits.iter().any(|h| (*pressed..ends).contains(&h.t) && h.id != id);
            let standing_aim = ev.floors.iter().find(|f| (*pressed..ends).contains(&f.0)).and_then(|f| f.1) == Some(false);
            let down = ev.healths.iter().rev().find(|h| h.1 == id && h.0 <= *t).is_some_and(|h| h.4 || on_floor(&h.2));
            let status = ev.mods.iter().rev().find(|m| m.0 <= *t);
            let (true, true, false, Some((_, mods, endurance))) = (alone, standing_aim, down, status) else { continue 'zombies };
            if *endurance <= fresh {
                continue 'zombies;
            }
            // The engine's own count of the blows it has taken decides what this one does; an
            // older trace, which has none, only speaks for zombies that never got that far.
            blows += 1;
            let nth = taken.map_or(blows, |n| n + 1);
            if taken.is_none() && nth >= model.repeat_from {
                continue 'zombies;
            }
            health = health.or(Some(*hp));
            (left, before) = (*hp, expected);
            expected += model.blow(&weapons[weapon], *d) * mods * model.weight(nth) * through;
        }
        if let Some(health) = health {
            if before > 0.0 {
                out.entry("damage").or_default().push((health - left) / before);
                out.entry("damageSooner").or_default().push(health / before);
            }
            out.entry("damageLater").or_default().push(health / expected);
        }
    }
}

impl Events {
    /// The share of a standing blow that a zombie's clothes let through, on average over the parts it may
    /// hit (hands to neck), when the trace gives its clothes and the sandbox's rules; else all.
    fn lets_through(&self, id: &str) -> f64 {
        let (Some(def), Some((factor, most))) = (self.armour.get(id), self.lore) else { return 1.0 };
        def[..10].iter().map(|d| 1.0 - (d * factor).min(most.min(100.0)) / 100.0).sum::<f64>() / 10.0
    }
}

/// When a climbing zombie, from coming over the top, lies on the floor, no longer does and is done, in s
/// (`GameFacts.lua`), by what it climbs and what becomes of it.
fn climb_times(facts: &str) -> HashMap<(String, String), [f64; 3]> {
    let mut out = HashMap::new();
    let Some(at) = facts.find("    climbs = {") else { return out };
    let list = &facts[at..at + facts[at..].find("\n    },").unwrap_or(0)];
    for line in list.lines().skip(1) {
        let Some((kind, rest)) = line.trim().split_once(" = {") else { continue };
        for outcome in ["success", "lunge", "obstacle"] {
            let Some(node) = rest.find(&format!("{outcome} = {{")).map(|i| &rest[i + outcome.len() + 4..]) else { continue };
            let num = |key: &str, k: usize| node[node.find(&format!("{key} = "))? + key.len() + 3..].trim_start_matches(['{', ' ']).split([',', '}']).nth(k)?.trim().parse::<f64>().ok();
            if let (Some(on), Some(off), Some(over)) = (num("floor", 0), num("floor", 1), num("over", 0)) {
                out.insert((kind.to_string(), outcome.to_string()), [on, off, over]);
            }
        }
    }
    out
}

/// Climbs are timed this near the survivor (tiles): farther off their clips run late by up to twice as much.
const CLIMB_NEAR: f64 = 6.0;

/// How much later than its clips say (`climb_times`) each traced climb (ZCLIMB) lay on the floor, stood up
/// again and was done, from when it had come over the top. One cut short (struck, killed, out of reach of the trace) is
/// left out from there on: a climb over before it stood up again, or a zombie seen no more.
fn climbs(text: &str, times: &HashMap<(String, String), [f64; 3]>, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    // A climb under way: when it came over, its clips' times, and whether it has lain down and stood up; and the
    // zombies seen to begin one (one that comes into the trace's reach over the top came over some time before).
    let mut under: HashMap<&str, (u64, [f64; 3], bool, bool)> = HashMap::new();
    let mut begun: BTreeSet<&str> = BTreeSet::new();
    let mut last: Option<(u64, u64)> = None;
    for line in text.lines() {
        // A frame of over a third of a second (a scenario being staged, say): the engine's clock loses most of it, so
        // what is under way then says nothing.
        if let Some(now) = frame_and_stamp(line) {
            if last.is_some_and(|l| now.0 > l.0 && now.1 > l.1 && now.1 - l.1 > 333 * (now.0 - l.0)) {
                under.clear();
                begun.clear();
            }
            last = Some(now);
        }
        let Some(rest) = line.find("[ZWLAB] ZCLIMB ").map(|at| &line[at + 15..]) else { continue };
        let f: Vec<&str> = rest.split(' ').collect();
        let (Some(t), Some(id), Some(kind)) = (f.first().and_then(|t| t.parse::<u64>().ok()), f.get(1), f.get(2)) else { continue };
        let mut late = |from: u64, at: f64| out.entry("climbLate").or_default().push((t - from) as f64 / 1000.0 - at);
        if *kind == "over" {
            begun.remove(id);
            // (Not one gone out of the trace's reach, still climbing.)
            if let Some((from, clips, true, true)) = under.remove(id)
                && !f.get(3).is_some_and(|state| state.starts_with("Climb"))
            {
                late(from, clips[2]);
            }
            continue;
        }
        let Some(outcome) = f.get(3) else { continue };
        let has = |key: &str| f.contains(&key);
        if !has("started=true") {
            under.remove(id);
            begun.insert(id);
            continue;
        }
        let near = f.iter().find_map(|v| v.strip_prefix("d=")?.parse::<f64>().ok()).is_some_and(|d| d <= CLIMB_NEAR);
        if !near || !begun.remove(id) && !under.contains_key(id) {
            begun.remove(id);
            under.remove(id);
            continue;
        }
        let key = (kind.to_lowercase(), outcome.to_string());
        let Some(clips) = times.get(&key) else { continue };
        let it = under.entry(id).or_insert((t, *clips, false, false));
        let lies = has("prone=true");
        if lies && !it.2 {
            it.2 = true;
            late(it.0, clips[0]);
        } else if !lies && it.2 && !it.3 {
            it.3 = true;
            late(it.0, clips[1]);
        }
    }
}

/// When a crawler's attack is over by its clips, in ms after its start (`GameFacts.lua`): the
/// survivor's reaction to it comes before that.
fn crawler_over(facts: &str) -> Result<u64> {
    let at = facts.find("crawler = { start").context("GameFacts.lua has no crawler attack: run `zw-lab facts`")?;
    let line = facts[at..].lines().next().unwrap_or_default();
    let clip = |name: &str| -> Option<(f64, f64)> {
        let node = &line[line.find(&format!("{name} = {{"))?..];
        let node = &node[..node.find('}')?];
        let num = |key: &str| node[node.find(&format!("{key} = "))? + key.len() + 3..].split([',', ' ']).next()?.parse::<f64>().ok();
        Some((num("clip")?, num("speed")?))
    };
    let (Some((clip0, speed0)), Some((clip1, speed1))) = (clip("start"), clip("success")) else {
        bail!("GameFacts.lua's crawler attack has an unexpected shape");
    };
    Ok(((clip0 / speed0 + clip1 / speed1) * 1000.0).round() as u64)
}

/// How many of a crawler's attacks that took hold (the survivor reacted) hurt it.
#[derive(Default)]
struct Wounds {
    took: u32,
    hurt: u32,
}

/// A crawler's attacks, as the survivor's reactions to them tell, each reaction taken to the
/// latest crawler attack before it (within `over` ms, the attack's own clips; with a standing
/// zombie's bite under way meanwhile it is not, the reaction being to either): how long after
/// the attack starts the survivor reels, how long it reels, how long until that crawler attacks
/// again, and whether it was hurt by then (`tally`).
fn crawls(ev: &Events, over: u64, tally: &mut Wounds, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let reeling = "PlayerHitReactionState";
    for k in 0..ev.survivor.len() {
        let (reacted, state, ..) = &ev.survivor[k];
        if state != reeling || k > 0 && ev.survivor[k - 1].1 == reeling {
            continue;
        }
        let Some(i) = ev.crawls.iter().rposition(|c| c.0 < *reacted && reacted - c.0 <= over) else { continue };
        let (start, id) = &ev.crawls[i];
        if ev.healths.iter().any(|h| h.2 == "AttackState" && !h.4 && h.0 <= *reacted && reacted - h.0 <= over) {
            continue;
        }
        let end = ev.survivor[k + 1..].iter().find(|s| s.1 != reeling).map(|s| s.0);
        out.entry("crawlerReact").or_default().push((reacted - start) as f64 / 1000.0);
        if let Some(end) = end {
            out.entry("crawlerReel").or_default().push((end - reacted) as f64 / 1000.0);
            tally.took += 1;
            tally.hurt += u32::from(ev.damage.iter().any(|t| (*start..end).contains(t)));
        }
        if let Some((next, _)) = ev.crawls[i + 1..].iter().find(|(_, other)| other == id) {
            out.entry("crawlerAgain").or_default().push((next - start) as f64 / 1000.0);
        }
    }
}

/// Add one trace's idle waits to `out`: each time the survivor came to stand idle (from
/// moving, a strike, a recoil) with its look already over TURN_JUMP degrees outside the
/// guard's cone (`cone`), how long until the look closed faster than TURN_STARTED, while it
/// stayed idle and its facing did not jump again: "idleWait", or "idleWaitAbout" when the look
/// was more than `about` degrees off as it came to stand (the engine then turns the body about:
/// IsoGameCharacter.shouldBeTurningAround).
fn idle_waits(ev: &Events, cone: f64, about: f64, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut entered: Option<u64> = None;
    let mut first: Option<f64> = None;
    let mut s = 0;
    let mut prev: Option<(u64, f64)> = None;
    for &(t, gap) in &ev.looks {
        // The survivor's state changes up to this look.
        while s < ev.survivor.len() && ev.survivor[s].0 <= t {
            let (ts, state, atk, shove, _) = &ev.survivor[s];
            let idle = state == "IdleState" && atk == "-" && !shove;
            let was = s > 0 && ev.survivor[s - 1].1 == "IdleState";
            if idle && !was {
                // Only with the look already off as it came to stand.
                let off = ev.survivor_gap.get(s).copied().flatten().filter(|g| *g > cone + TURN_JUMP);
                (entered, first) = (off.map(|_| *ts), off);
            } else if !idle {
                entered = None;
            }
            s += 1;
        }
        if let (Some(t0), Some((tp, gp))) = (entered, prev) {
            if gap >= gp + TURN_JUMP && tp >= t0 {
                // The facing jumped again: a new turn, not the wait to stand.
                entered = None;
            } else if gp > cone + TURN_JUMP && t > tp && tp >= t0 && (gp - gap) / ((t - tp) as f64 / 1000.0) > TURN_STARTED {
                let q = if first.is_some_and(|g| g > about) { "idleWaitAbout" } else { "idleWait" };
                out.entry(q).or_default().push((tp - t0) as f64 / 1000.0);
                entered = None;
            } else if tp < t0 && gp > cone + TURN_JUMP && (gp - gap) / ((t - tp).max(1) as f64 / 1000.0) > TURN_STARTED {
                // Already turning as it came to stand: no wait.
                let q = if first.is_some_and(|g| g > about) { "idleWaitAbout" } else { "idleWait" };
                out.entry(q).or_default().push(0.0);
                entered = None;
            }
        }
        prev = Some((t, gap));
    }
}

/// The zombies' attacks: who, when it started, when it ended (left its attack state or began
/// another), when its outcome said it got through (None: it failed or was cut short), and
/// where it stood against the survivor's facing then.
type Attack = (String, u64, Option<u64>, Option<u64>, Option<f64>);
fn attacks(ev: &Events) -> Vec<Attack> {
    let mut out: Vec<Attack> = Vec::new();
    let mut open: HashMap<String, usize> = HashMap::new();
    for (t, id, state, outcome, dot) in &ev.zombies {
        if let Some(&i) = open.get(id) {
            let a = &mut out[i];
            if state == "AttackState" && outcome == "success" && a.3.is_none() {
                a.3 = Some(*t);
                a.4 = *dot;
                continue;
            }
            if state != "AttackState" || outcome == "start" {
                a.2 = Some(*t);
                open.remove(id);
            }
        }
        if state == "AttackState" && outcome == "start" {
            open.insert(id.clone(), out.len());
            out.push((id.clone(), *t, None, None, None));
        }
    }
    out
}

/// Add one trace's bite landings to `out`: for each time the survivor was seen hurt with just
/// one bite that had got through started BITE_SEEN before, the seconds since that bite started
/// until it was seen, or until its zombie left the attack if that was sooner (a bite lands only
/// in its attack: one bumped out of it a frame after landing was seen to hurt after it ended).
fn bite_lands(ev: &Events, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let through: Vec<(u64, Option<u64>)> = attacks(ev).iter().filter(|a| a.3.is_some()).map(|a| (a.1, a.2)).collect();
    for &d in &ev.damage {
        let near: Vec<&(u64, Option<u64>)> = through
            .iter()
            .filter(|(start, _)| d >= *start && ((d - start) as f64 / 1000.0) >= BITE_SEEN.0 && ((d - start) as f64 / 1000.0) <= BITE_SEEN.1)
            .collect();
        if let [(start, end)] = near.as_slice() {
            let landed = (end.map_or(d, |e| e.min(d)) - start) as f64 / 1000.0;
            // Cut short before it could have landed, it was not what hurt.
            if landed >= BITE_SEEN.0 {
                out.entry("biteLand").or_default().push(landed);
            }
        }
    }
}

/// How the guard held in game: bites that got through, counted where they landed. Each
/// tally is [landed, hurt].
#[derive(Default)]
struct Guard {
    /// From the front (where the survivor looks) during a strike not aimed at the floor:
    /// the guard voids these.
    swing: [u32; 2],
    shove: [u32; 2],
    /// During a strike from the front of its facing but not of the look, still turning: the
    /// rule read from the facing alone counted these guarded.
    turned: [u32; 2],
    /// From the side during a shove: the engine voids a share of these.
    side: [u32; 2],
    /// With no guard up (no strike, aimed at the floor, or from outside the front).
    open: [u32; 2],
}

/// Add one trace's landed bites to the guard's tally. A bite lands `land` s after it starts
/// (the measured median) unless the survivor was seen hurt sooner; one whose zombie left its
/// attack before then never landed. Where it stood is the zombie's last traced place before
/// the landing against the survivor's look (ZBITE), and against its facing (ZBITE since run
/// m14, before then as its bite got through); traces from before the look was traced are left
/// out.
fn guard(ev: &Events, sides: &Sides, land: f64, tally: &mut Guard) {
    for (id, start, end, through, through_dot) in attacks(ev) {
        if through.is_none() {
            continue;
        }
        let window = |d: &u64| *d >= start + (BITE_SEEN.0 * 1000.0) as u64 && *d <= start + (BITE_SEEN.1 * 1000.0) as u64;
        let hurt = ev.damage.iter().copied().find(window);
        // Seen to hurt, it landed by then and before its zombie left the attack (bite_lands).
        let at = hurt.map(|h| end.map_or(h, |e| e.min(h))).unwrap_or(start + (land * 1000.0) as u64);
        if end.is_some_and(|e| e < at) {
            continue;
        }
        let Some(&(_, _, look, dot)) = ev.bites.iter().filter(|b| b.1 == id && b.0 <= at).last() else { continue };
        let facing = dot.or(through_dot);
        let Some(s) = survivor_at(ev, at) else { continue };
        let striking = (s.2 != "-" || s.3) && !s.4;
        let row = if striking && look > sides.front {
            if s.3 { &mut tally.shove } else { &mut tally.swing }
        } else if striking && facing.is_some_and(|f| f > sides.front) {
            &mut tally.turned
        } else if s.3 && !s.4 && look >= sides.behind {
            &mut tally.side
        } else {
            &mut tally.open
        };
        row[0] += 1;
        if hurt.is_some() {
            row[1] += 1;
        }
    }
}

/// Survivor states that mean it is on its feet and free again after a bump.
const ON_FEET: &[&str] = &["PlayerMovementState", "IdleState"];

/// One traced state change: when (ms), whose (`None`: the survivor), which state.
fn changes(text: &str) -> Vec<(u64, Option<String>, String)> {
    let mut out = Vec::new();
    for line in text.lines() {
        let Some(at) = line.find("[ZWLAB] ") else { continue };
        let fields: Vec<&str> = line[at + 8..].split(' ').collect();
        match fields.as_slice() {
            ["ZSTATE", t, id, state, ..] => {
                if let Ok(t) = t.parse() {
                    out.push((t, Some(id.to_string()), state.to_string()));
                }
            }
            ["PSTATE", t, state, ..] => {
                if let Ok(t) = t.parse() {
                    out.push((t, None, state.to_string()));
                }
            }
            _ => {}
        }
    }
    out
}

/// Does a zombie's reaction that starts at `t` follow a blow or a shove of the survivor's (a trace shows it
/// within REACTS of it)? A zombie reels, and staggers, from other things too: a bite of its that the survivor
/// fends off.
fn ours(hits: &[Hit], id: &str, t: u64) -> bool {
    const REACTS: u64 = 400;
    hits.iter().any(|h| h.id == id && h.t <= t + 50 && t.saturating_sub(h.t) <= REACTS)
}

/// Add one trace's durations to `out`. `hits`: the survivor's blows in it.
fn durations(text: &str, hits: &[Hit], out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut last: HashMap<Option<String>, (u64, String)> = HashMap::new();
    // A bump under way for the survivor: when it began, and whether it turned into a fall.
    let mut bump: Option<(u64, bool)> = None;
    // When the survivor, standing until then, last started to move.
    let mut set_off: Option<u64> = None;
    for (t, who, state) in changes(text) {
        if who.is_none() {
            let before = last.get(&None).map(|(_, s)| s.as_str());
            match state.as_str() {
                "PlayerMovementState" if before == Some("IdleState") => set_off = Some(t),
                "BumpedState" if before != Some("BumpedState") => {
                    if let Some(started) = set_off.filter(|s| t.saturating_sub(*s) <= AT_HAND) {
                        out.entry("bumpStart").or_default().push(t.saturating_sub(started) as f64 / 1000.0);
                    }
                }
                _ => {}
            }
            match state.as_str() {
                "BumpedState" => bump = bump.or(Some((t, false))),
                "PlayerGetUpState" => bump = bump.map(|(t0, _)| (t0, true)),
                s if ON_FEET.contains(&s) => {
                    if let Some((t0, fell)) = bump.take() {
                        let dt = t.saturating_sub(t0) as f64 / 1000.0;
                        if dt > 0.0 && dt < 30.0 {
                            out.entry(if fell { "fall" } else { "bump" }).or_default().push(dt);
                        }
                    }
                }
                _ => bump = None,
            }
        }
        if let Some((t0, s0)) = last.get(&who) {
            // A later session restarts the clock; anything longer than half a minute is not a
            // reaction but a state nobody left.
            let dt = t.saturating_sub(*t0) as f64 / 1000.0;
            if dt > 0.0 && dt < 30.0 {
                let quantity = match (&who, s0.as_str()) {
                    (Some(id), "ZombieHitReactionState") if RECOVERED.contains(&state.as_str()) && ours(hits, id, *t0) => Some("hitReaction"),
                    (Some(id), "StaggerBackState") if RECOVERED.contains(&state.as_str()) && ours(hits, id, *t0) => Some("shoveStagger"),
                    (Some(_), "BumpedState") if RECOVERED.contains(&state.as_str()) => Some("bumpStagger"),
                    (None, "PlayerHitReactionState") if state != *s0 => Some("recoil"),
                    _ => None,
                };
                if let Some(q) = quantity {
                    out.entry(q).or_default().push(dt);
                }
            }
        }
        last.insert(who, (t, state));
    }
}

/// Zombies' lunging paces by walk type, and the one most have (`GameFacts.lua`).
fn lunge_paces(facts: &str) -> Result<HashMap<String, f64>> {
    let at = facts.find("\n        lunge = {").context("GameFacts.lua has no lunging paces: run `zw-lab facts`")? + "\n        lunge = {".len();
    let list = &facts[at..at + facts[at..].find('}').unwrap_or(0)];
    let paces: HashMap<String, f64> = list
        .split(',')
        .filter_map(|p| {
            let (key, v) = p.split_once('=')?;
            Some((key.trim().trim_start_matches("[\"").trim_end_matches("\"]").to_string(), v.trim().parse().ok()?))
        })
        .collect();
    if !paces.contains_key("default") {
        bail!("GameFacts.lua's lunging paces have no default");
    }
    Ok(paces)
}

/// A lunge is read from this long after it starts (its first moments are the turn into it), over
/// stretches this long, if it is traced for at least LUNGE_LEAST from then on.
const LUNGE_UNDER_WAY: u64 = 200;
const LUNGE_STRETCH: (u64, u64) = (350, 650);
const LUNGE_LEAST: u64 = 600;

/// Add one trace's lunges to `out`: for each, the zombie's own speed over a stretch of it (the
/// median of its stretches), over its walk type's lunging pace (one slower than the pace most have
/// lunges at that).
fn lunges(ev: &Events, paces: &HashMap<String, f64>, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let most = paces["default"];
    for (k, (t0, id, state, _, _)) in ev.zombies.iter().enumerate() {
        if !state.contains("Lunge") || ev.zombies[..k].iter().rev().find(|z| z.1 == *id).is_some_and(|z| z.2 == *state) {
            continue;
        }
        let Some(walk) = ev.walks.get(id) else { continue };
        let pace = paces.get(walk).copied().unwrap_or(most).max(most);
        let end = ev.zombies[k + 1..].iter().find(|z| z.1 == *id && z.2 != *state).map_or(u64::MAX, |z| z.0);
        let path: Vec<_> = ev.places.iter().filter(|p| p.1 == *id && p.0 >= t0 + LUNGE_UNDER_WAY && p.0 <= end).collect();
        // (In a shorter one a frame's hitch, in which the zombie catches up, counts too much.)
        if path.last().map_or(0, |p| p.0) < path.first().map_or(0, |p| p.0) + LUNGE_LEAST {
            continue;
        }
        let mut speeds: Vec<f64> = Vec::new();
        for (i, from) in path.iter().enumerate() {
            let Some(to) = path[i + 1..].iter().find(|p| p.0 >= from.0 + LUNGE_STRETCH.0) else { break };
            if to.0 <= from.0 + LUNGE_STRETCH.1 {
                let gone = ((to.2 - from.2).powi(2) + (to.3 - from.3).powi(2)).sqrt();
                speeds.push(gone / ((to.0 - from.0) as f64 / 1000.0));
            }
        }
        if speeds.len() >= 3 {
            speeds.sort_by(f64::total_cmp);
            out.entry("lunge").or_default().push(percentile(&speeds, 0.5) / pace);
        }
    }
}

/// Add one trace's knock-downs to `out`: for each zombie, how long from the stagger (or fall) that
/// ends on the ground until it lies there, how long it lies until it starts to get up, and how
/// long from then until it comes on again. Its own crawling, or leaving the trace, ends a reading
/// unkept.
fn downs(ev: &Events, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut last: HashMap<&str, (u64, &str)> = HashMap::new();
    for (t, id, state, _, _) in &ev.zombies {
        let before = last.insert(id.as_str(), (*t, state.as_str()));
        let Some((t0, s0)) = before else { continue };
        let dt = t.saturating_sub(t0) as f64 / 1000.0;
        if s0 == state || dt <= 0.0 || dt > 30.0 {
            // The same state seen again (its attack's outcome changed): it goes on.
            if s0 == state {
                last.insert(id.as_str(), (t0, s0));
            }
            continue;
        }
        let quantity = match (s0, state.as_str()) {
            ("StaggerBackState" | "ZombieFallDownState", "ZombieOnGroundState") => Some("downFall"),
            ("ZombieOnGroundState", "ZombieGetUpState") => Some("downLie"),
            ("ZombieGetUpState", s) if RECOVERED.contains(&s) => Some("downGetUp"),
            _ => None,
        };
        if let Some(q) = quantity {
            out.entry(q).or_default().push(dt);
        }
    }
}

/// Add one trace's pushes to `out`: for each reaction to a blow, and each stagger from a shove, that
/// ends in the zombie coming on again, how far it has moved away from the survivor meanwhile (its
/// place a moment before it against its last one in it; toward the survivor counts as none). A
/// crawler's reactions, which the engine plays in place, are left out.
fn pushes(ev: &Events, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    // The reaction starts a few frames after the blow, and the push with the blow.
    const BEFORE: u64 = 80;
    for (k, (t0, id, state, _, _)) in ev.zombies.iter().enumerate() {
        let quantity = match state.as_str() {
            "ZombieHitReactionState" => "hitPush",
            "StaggerBackState" => "shovePush",
            _ => continue,
        };
        if ev.zombies[..k].iter().rev().find(|z| z.1 == *id).is_some_and(|z| z.2 == *state) || ev.healths.iter().any(|h| h.0 == *t0 && h.1 == *id && h.4) {
            continue;
        }
        let Some((t1, _, next, _, _)) = ev.zombies[k + 1..].iter().find(|z| z.1 == *id && z.2 != *state) else { continue };
        if !RECOVERED.contains(&next.as_str()) || t1 - t0 > 5000 || !ours(&ev.hits, id, *t0) {
            continue;
        }
        let path: Vec<_> = ev.places.iter().filter(|p| p.1 == *id).collect();
        let (Some(from), Some(to)) = (path.iter().rev().find(|p| p.0 <= t0.saturating_sub(BEFORE)), path.iter().rev().find(|p| p.0 <= *t1)) else { continue };
        let Some(me) = ev.own.iter().rev().find(|p| p.0 <= *t0) else { continue };
        let (dx, dy) = (from.2 - me.1, from.3 - me.2);
        let d = (dx * dx + dy * dy).sqrt();
        // (A place long before says nothing of where it stood.)
        if d < 0.05 || t0 - from.0 > 3000 {
            continue;
        }
        out.entry(quantity).or_default().push((((to.2 - from.2) * dx + (to.3 - from.3) * dy) / d).max(0.0));
    }
}

/// A move has started once the survivor is this far (tiles) from where it stood, and its pace is read
/// from there to this far.
const MOVED: (f64, f64) = (0.25, 0.75);
/// How far off where it goes (degrees) a survivor may look for its move to be a straight one, and from
/// which on it is one it must turn round for.
const MOVE_AHEAD: (f64, f64) = (45.0, 90.0);

/// Add one trace's starts to `out`: each time the survivor goes from standing idle to moving, how long
/// it would have stood still had it gone at once at the pace it then reaches.
fn starts(ev: &Events, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    for k in 1..ev.survivor.len() {
        let t = ev.survivor[k].0;
        if ev.survivor[k - 1].1 != "IdleState" || ev.survivor[k].1 != "PlayerMovementState" {
            continue;
        }
        let Some(i) = ev.own.iter().rposition(|p| p.0 <= t + 20) else { continue };
        let (_, x0, y0) = ev.own[i];
        let path: Vec<(u64, f64, f64, f64)> =
            ev.own[i + 1..].iter().take_while(|p| p.0 < t + 1500).map(|p| (p.0, ((p.1 - x0).powi(2) + (p.2 - y0).powi(2)).sqrt(), p.1 - x0, p.2 - y0)).collect();
        let (Some(a), Some(b)) = (path.iter().find(|p| p.1 >= MOVED.0), path.iter().find(|p| p.1 >= MOVED.1)) else { continue };
        if b.0 <= a.0 {
            continue;
        }
        let pace = (b.1 - a.1) / ((b.0 - a.0) as f64 / 1000.0);
        let Some(Some((lx, ly))) = ev.survivor_look.get(k) else { continue };
        let off = ((lx * a.2 + ly * a.3) / a.1 / (lx * lx + ly * ly).sqrt()).clamp(-1.0, 1.0).acos().to_degrees();
        let stood = (a.0.saturating_sub(t)) as f64 / 1000.0 - a.1 / pace;
        if pace > 0.5 && stood > 0.0 {
            if off <= MOVE_AHEAD.0 {
                out.entry("moveStart").or_default().push(stood);
            } else if off >= MOVE_AHEAD.1 {
                out.entry("moveTurn").or_default().push(stood);
            }
        }
    }
}

/// A strike pressed on the move: the survivor's pace over this long before it (ms) was at least this (tiles
/// a second), and how far it goes on is read this long after (ms), when it stands.
const ON_THE_MOVE: (u64, f64) = (200, 1.2);
const COASTED: u64 = 600;

/// Add one trace's stops to `out`: for each strike pressed on the move, how far the survivor went on after
/// it, over its pace before.
fn stops(ev: &Events, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let at = |t: u64| ev.own.iter().rposition(|p| p.0 <= t).map(|i| ev.own[i]);
    for &t in &ev.swings {
        let (Some(here), Some(before)) = (at(t), at(t.saturating_sub(ON_THE_MOVE.0))) else { continue };
        if t - here.0 > 100 || here.0 <= before.0 || here.0 - before.0 > 2 * ON_THE_MOVE.0 {
            continue;
        }
        let gone = |a: (u64, f64, f64), b: (u64, f64, f64)| ((a.1 - b.1).powi(2) + (a.2 - b.2).powi(2)).sqrt();
        let pace = gone(here, before) / ((here.0 - before.0) as f64 / 1000.0);
        let Some(stood) = at(t + COASTED) else { continue };
        // Reeling meanwhile moves it too.
        let reeled = ev.survivor.iter().any(|s| s.0 > t && s.0 <= t + COASTED && s.1 != "SwipeStatePlayer");
        if pace >= ON_THE_MOVE.1 && !reeled {
            out.entry("moveStop").or_default().push(gone(stood, here) / pace);
        }
    }
}

fn num(v: f64) -> String {
    let s = format!("{v:.3}");
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s.is_empty() { "0".to_string() } else { s.to_string() }
}

/// The nearest-rank percentile of sorted values.
fn percentile(sorted: &[f64], p: f64) -> f64 {
    sorted[((sorted.len() - 1) as f64 * p).round() as usize]
}

/// Sorted readings from their median's `times`th up to `times` it, and how many fell outside.
fn cluster(sorted: &[f64], times: f64) -> (Vec<f64>, usize) {
    let median = percentile(sorted, 0.5);
    let kept: Vec<f64> = sorted.iter().copied().filter(|v| *v >= median / times && *v <= median * times).collect();
    let aside = sorted.len() - kept.len();
    (kept, aside)
}

/// The attack clips of the weapon types with one kind of attack (`GameFacts.lua`): its length at combat speed 1
/// and the share of it at which its blow is checked. (A type with attacks that land later or run longer
/// is left out: the trace does not say which was played.)
fn attack_clips(facts: &str) -> HashMap<String, (f64, f64)> {
    let Some(at) = facts.find("    attacks = {") else { return HashMap::new() };
    let list = &facts[at..at + facts[at..].find("\n    },").unwrap_or(0)];
    let num = |part: &str, key: &str| part[part.find(&format!("{key} = "))? + key.len() + 3..].split([',', ' ']).next()?.parse::<f64>().ok();
    list.lines()
        .filter(|l| !l.contains(" late = ") && !l.contains(" long = "))
        .filter_map(|l| {
            let ty = l.split("[\"").nth(1)?.split('"').next()?;
            let main = &l[l.find('{')? + 1..];
            Some((ty.to_string(), (num(main, "clip")?, num(main, "hit")?)))
        })
        .collect()
}

/// Add to `out` how long a zombie lunging at the survivor went on within the `reach` of its bite before it started it
/// ("biteNear": the engine looks once a frame), as near as it was then.
fn bite_starts(text: &str, walks: &HashMap<String, String>, paces: &HashMap<String, f64>, reach: f64, seen_to_bite: f64, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut last: HashMap<String, String> = HashMap::new();
    for line in text.lines() {
        let Some(at) = line.find("[ZWLAB] ZSTATE ") else { continue };
        let fields: Vec<&str> = line[at + 8..].split(' ').collect();
        let ["ZSTATE", _, id, state, outcome, ..] = fields.as_slice() else { continue };
        let was = last.insert(id.to_string(), state.to_string());
        let number = |key: &str| field(&fields, key).and_then(|v| v.parse::<f64>().ok());
        if *state != "AttackState" || *outcome != "start" || !was.is_some_and(|w| w.contains("Lunge")) || field(&fields, "crawl") == Some("true") {
            continue;
        }
        let (Some(d), Some(seen), Some(walk)) = (number("d"), number("seen"), walks.get(*id)) else { continue };
        let most = paces["default"];
        if d <= reach && seen >= seen_to_bite {
            out.entry("biteNear").or_default().push((reach - d) / paces.get(walk).copied().unwrap_or(most).max(most));
        }
    }
}

/// Add to `out` how long the survivor, walking or running, took to go another way over two thirds of the way round
/// ("moveBack"): from the last moment it went the old way at its pace until the first it went the new one so.
fn reversals(ev: &Events, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    // (Tiles a second; a pace counts as kept at this share of it; ms.)
    const UNDER_WAY: f64 = 1.5;
    const KEPT: f64 = 0.7;
    const WITHIN: u64 = 1200;
    // Its velocity, over some tenth of a second.
    let mut paces: Vec<(u64, f64, f64)> = Vec::new();
    let mut j = 0;
    for i in 0..ev.own.len() {
        while ev.own[i].0 - ev.own[j].0 > 120 {
            j += 1;
        }
        let dt = (ev.own[i].0 - ev.own[j].0) as f64 / 1000.0;
        if dt >= 0.05 {
            paces.push((ev.own[i].0, (ev.own[i].1 - ev.own[j].1) / dt, (ev.own[i].2 - ev.own[j].2) / dt));
        }
    }
    let moving = |t: u64| ev.survivor.iter().rev().find(|s| s.0 <= t).is_some_and(|s| s.1 == "PlayerMovementState");
    let along = |p: &(u64, f64, f64), x: f64, y: f64, n: f64| (p.1 * x + p.2 * y) / n;
    let mut k = 0;
    while k < paces.len() {
        let (t, vx, vy) = paces[k];
        let v = (vx * vx + vy * vy).sqrt();
        let turned = if v > UNDER_WAY && moving(t) {
            (k + 1..paces.len()).take_while(|m| paces[*m].0 - t <= WITHIN).find(|m| {
                let (_, ux, uy) = paces[*m];
                let u = (ux * ux + uy * uy).sqrt();
                u > UNDER_WAY && (vx * ux + vy * uy) / (v * u) < -0.5
            })
        } else {
            None
        };
        if let Some(m) = turned.filter(|m| (k..=*m).all(|n| moving(paces[n].0))) {
            let last = paces[k..=m].iter().filter(|p| along(p, vx, vy, v) > KEPT * v).map(|p| p.0).max().unwrap_or(t);
            let first = paces[m].0;
            if first > last {
                out.entry("moveBack").or_default().push((first - last) as f64 / 1000.0);
            }
            k = m;
        }
        k += 1;
    }
}

/// Add to `out` how fast the survivor goes on while it bumps a zombie without falling ("bumpPace"), from where it was
/// each frame.
fn bump_paces(ev: &Events, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    for w in ev.survivor.windows(2) {
        let ((from, state, ..), (till, next, ..)) = (&w[0], &w[1]);
        if state != "BumpedState" || !ON_FEET.contains(&next.as_str()) {
            continue;
        }
        let path: Vec<_> = ev.own.iter().filter(|p| p.0 >= *from && p.0 <= *till).collect();
        if let (Some(a), Some(b)) = (path.first(), path.last()) {
            if b.0 >= a.0 + 300 {
                out.entry("bumpPace").or_default().push(((b.1 - a.1).powi(2) + (b.2 - a.2).powi(2)).sqrt() / ((b.0 - a.0) as f64 / 1000.0));
            }
        }
    }
}

/// Add one trace's swings to `out`: for each weapon swing not aimed at the floor whose combat speed the trace
/// gives, how long after its animation's collision point its first blow landed ("hitDelay"), and the share
/// of its clip after which its swing state was over ("release"); and how fast the melee delay ran down.
fn swings(ev: &Events, clips: &HashMap<String, (f64, f64)>, weapons: &HashMap<String, Weapon>, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    for (k, (pressed, weapon, shove)) in ev.strikes.iter().enumerate() {
        let (false, Some(Some(speed)), Some((clip, hit))) = (*shove, ev.speeds.get(k), weapons.get(weapon).and_then(|w| clips.get(&w.kind))) else { continue };
        let ends = ev.strikes.get(k + 1).map_or(u64::MAX, |s| s.0);
        let standing = ev.floors.iter().find(|f| (*pressed..ends).contains(&f.0)).and_then(|f| f.1) == Some(false);
        if !standing || *speed <= 0.0 {
            continue;
        }
        let clip = clip / speed;
        if let Some(h) = ev.hits.iter().find(|h| (*pressed..ends).contains(&h.t) && h.t - pressed < 1500) {
            out.entry("hitDelay").or_default().push(((h.t - pressed) as f64 / 1000.0 - hit * clip).max(0.0));
        }
        let Some(i) = ev.survivor.iter().position(|s| s.0 >= *pressed && s.1 == "SwipeStatePlayer") else { continue };
        if let Some(over) = ev.survivor[i..].iter().find(|s| s.1 != "SwipeStatePlayer").filter(|s| s.1 == "IdleState" || s.1 == "PlayerMovementState") {
            if over.0 < ends {
                out.entry("release").or_default().push((over.0 - pressed) as f64 / 1000.0 / clip);
            }
        }
    }
    // Each run of the delay down to none.
    let mut from: Option<(u64, f64)> = None;
    let mut last: Option<(u64, f64)> = None;
    for &(t, v) in &ev.delays {
        if last.is_none_or(|(tl, vl)| v > vl || t - tl > 500) {
            from = Some((t, v));
        } else if let (Some((t0, v0)), Some((tl, vl))) = (from, last) {
            // Read to the frame before it is over, over half its length or more.
            if v <= 0.0 {
                if v0 - vl >= v0 / 2.0 && tl > t0 {
                    out.entry("meleeDelay").or_default().push((v0 - vl) / ((tl - t0) as f64 / 1000.0));
                }
                from = None;
            }
        }
        last = Some((t, v));
    }
}

/// Below this client frame rate a run's timings are the machine's, not the engine's: a starved
/// game stretched a zombie's hit reaction to 6.8 s in run m7, at 5 frames a second.
const MIN_FPS: f64 = 15.0;

/// The frame (the log's `f:`) and the trace's own millisecond stamp of a trace line.
fn frame_and_stamp(line: &str) -> Option<(u64, u64)> {
    let (f, z) = (line.find(" f:")?, line.find("[ZWLAB] ")?);
    let frame = line[f + 3..].split(|c: char| !c.is_ascii_digit()).next()?.parse().ok()?;
    let stamp = line[z + 8..].split_whitespace().nth(1).filter(|v| v.len() == 13)?.parse().ok()?;
    Some((frame, stamp))
}

/// The stretches of a run's trace in which its client kept to MIN_FPS, windows of 10 s of it: a run that is well on the
/// whole may have been starved for a while (woods full of zombies, drawn in software).
fn quick(text: &str) -> Vec<String> {
    const WINDOW_MS: u64 = 10_000;
    let mut out: Vec<String> = Vec::new();
    let mut lines = String::new();
    let mut first: Option<(u64, u64)> = None;
    let mut last: Option<(u64, u64)> = None;
    let mut joined = false;
    let mut finish = |lines: &mut String, first: Option<(u64, u64)>, last: Option<(u64, u64)>, joined: &mut bool| {
        let well = match (first, last) {
            (Some((f0, t0)), Some((f1, t1))) if t1 - t0 >= 2000 => (f1 - f0) as f64 * 1000.0 >= MIN_FPS * (t1 - t0) as f64,
            _ => true,
        };
        if well && *joined {
            out.last_mut().expect("a stretch to go on").push_str(lines);
        } else if well {
            out.push(std::mem::take(lines));
        }
        lines.clear();
        *joined = well;
    };
    for line in text.lines() {
        if let Some(now) = frame_and_stamp(line) {
            let from = *first.get_or_insert(now);
            let back = last.is_some_and(|l| now.0 < l.0 || now.1 < l.1);
            if back || now.1 - from.1 >= WINDOW_MS {
                finish(&mut lines, first, if back { last } else { Some(now) }, &mut joined);
                // A late command acknowledgement can take the stamp back within the same game.
                if last.is_some_and(|l| now.0 < l.0) {
                    joined = false;
                }
                first = Some(now);
            }
            last = Some(now);
        }
        lines.push_str(line);
        lines.push('\n');
    }
    finish(&mut lines, first, last, &mut joined);
    out
}

/// A run's median client frame rate while the trace is active: frames over the trace's stamps, in 30 s windows.
fn fps(text: &str) -> Option<f64> {
    let mut rates = Vec::new();
    let mut first = None;
    let mut last = None;
    for (frame, stamp) in text.lines().filter_map(frame_and_stamp) {
        let (f0, t0) = *first.get_or_insert((frame, stamp));
        if last.is_some_and(|f| frame < f) {
            first = Some((frame, stamp));
        } else if stamp.saturating_sub(t0) >= 30_000 {
            rates.push((frame - f0) as f64 * 1000.0 / (stamp - t0) as f64);
            first = Some((frame, stamp));
        }
        last = Some(frame);
    }
    if rates.is_empty() {
        return None;
    }
    rates.sort_by(f64::total_cmp);
    Some(rates[rates.len() / 2])
}

/// The game build a client log was written by (`version=42.22.2 3d39148846`), if it says.
fn build(text: &str) -> Option<String> {
    let at = text.find("version=42")?;
    let mut f = text[at + 8..].split_whitespace();
    Some(format!("{} {}", f.next()?, f.next()?))
}

/// `Measured.lua` from the client logs of the given evidence directories: only those written
/// by the requested build, or by the newest log's build for calibration. Returns the Lua and its game build.
/// `facts` is GameFacts.lua (the sides of a bite, what a blow does); `weapon_table` is the
/// generated weapons.lua (what each weapon rolls).
fn measured(dirs: &[PathBuf], facts: &str, weapon_table: &str, required_build: Option<&str>) -> Result<(String, String)> {
    let sides = Sides::read(facts)?;
    let paces = lunge_paces(facts)?;
    let clips = attack_clips(facts);
    let (blow, arms, fresh, over) = (BlowModel::read(facts)?, weapons(weapon_table), fresh(facts)?, crawler_over(facts)?);
    let climbing = climb_times(facts);
    // How near a standing zombie starts a bite, and how long it must have seen its target.
    let reach = *formula(facts, "IsoZombie.getShouldAttack")?.get(4).context("getShouldAttack in GameFacts.lua has no reach")?;
    let seen = facts.find("seen = ").and_then(|at| facts[at + 7..].split([',', ' ']).next()?.parse::<f64>().ok()).context("GameFacts.lua does not say how long a zombie must see its target")?;
    // A turn-around starts over this many degrees of twist (shouldBeTurningAround's second).
    let turn_about = formula(facts, "IsoGameCharacter.shouldBeTurningAround")?;
    let about = *turn_about.get(1).context("shouldBeTurningAround in GameFacts.lua has no threshold")?;
    // ... and goes on while the twist is over the first.
    let goes_on = *turn_about.first().context("shouldBeTurningAround in GameFacts.lua has no threshold")?;
    let mut logs = Vec::new();
    for dir in dirs {
        let path = dir.join("client.log");
        let Ok(bytes) = std::fs::read(&path) else { continue };
        let modified = std::fs::metadata(&path).and_then(|m| m.modified()).ok();
        let text = String::from_utf8_lossy(&bytes).into_owned();
        logs.push((modified, build(&text), dir.file_name().unwrap_or_default().to_string_lossy().into_owned(), text));
    }
    let selected = required_build.or_else(|| {
        logs.iter().filter(|l| l.1.is_some()).max_by_key(|l| l.0).and_then(|l| l.1.as_deref())
    }).context("no traced runs (client.log naming the game build) in the evidence directories")?;
    let mut values: BTreeMap<&'static str, Vec<f64>> = BTreeMap::new();
    let (mut runs, mut starved) = (Vec::new(), Vec::new());
    let mut traced = Vec::new();
    let mut wounded = Wounds::default();
    for (_, b, name, text) in &logs {
        if b.as_deref() == Some(selected) {
            // A run whose game was starved of the machine is left out (and named).
            if fps(text).is_some_and(|f| f < MIN_FPS) {
                starved.push(name.clone());
                continue;
            }
            for text in &quick(text) {
                let ev = events(text);
                durations(text, &ev.hits, &mut values);
                downs(&ev, &mut values);
                lunges(&ev, &paces, &mut values);
                bite_starts(text, &ev.walks, &paces, reach, seen, &mut values);
                pushes(&ev, &mut values);
                starts(&ev, &mut values);
                stops(&ev, &mut values);
                swings(&ev, &clips, &arms, &mut values);
                bump_paces(&ev, &mut values);
                reversals(&ev, &mut values);
                turns(&ev, sides.cone(), &mut values);
                idle_waits(&ev, sides.cone(), about, &mut values);
                carries(&ev, goes_on, &mut values);
                bite_lands(&ev, &mut values);
                damages(&ev, &blow, &arms, fresh, &mut values);
                crawls(&ev, over, &mut wounded, &mut values);
                climbs(text, &climbing, &mut values);
                traced.push(ev);
            }
            runs.push(name.clone());
        }
    }
    runs.sort();
    starved.sort();
    // The guard's record, with bites that left no mark taken to land at the measured median.
    let mut tally = Guard::default();
    if let Some(v) = values.get("biteLand").filter(|v| !v.is_empty()) {
        let mut v = v.clone();
        v.sort_by(f64::total_cmp);
        let land = percentile(&cluster(&v, CLUSTER).0, 0.5);
        for ev in &traced {
            guard(ev, &sides, land, &mut tally);
        }
    }
    let mut out = String::from(
        "-- Generated by `zw-lab calibrate` from the lab's combat traces: do not edit. For each\n\
         -- quantity measured in game: how many readings were kept (n) and set aside as another\n\
         -- event cutting in (under half or over twice the median), and the least, median and\n\
         -- greatest kept. Rules takes the doom, normal and happy values from them.\n\
         return {\n",
    );
    for (name, about) in QUANTITIES {
        let mut v = values.remove(name).unwrap_or_default();
        if v.is_empty() {
            continue;
        }
        v.sort_by(f64::total_cmp);
        let (kept, aside) = if UNCLUSTERED.contains(name) {
            (v.clone(), 0)
        } else {
            cluster(&v, if TIGHT.contains(name) { TIGHTER } else { CLUSTER })
        };
        let (mut least, mut most) = (kept[0], kept[kept.len() - 1]);
        // A kill bounds the share of the formula's damage from both sides: the ends are the bounds that hold
        // for every kill (strictly under the least of the one, for at it a plan has that zombie dead).
        if *name == "damage" {
            least = values.remove("damageSooner").unwrap_or_default().into_iter().fold(f64::INFINITY, f64::min);
            least = ((least * 1000.0).ceil() - 1.0) / 1000.0;
            most = values.remove("damageLater").unwrap_or_default().into_iter().fold(most, f64::max);
        }
        writeln!(
            out,
            "    {name} = {{ n = {}, aside = {aside}, min = {}, median = {}, max = {} }}, -- {about}",
            kept.len(),
            num(least),
            num(percentile(&kept, 0.5)),
            num(most)
        )?;
    }
    // How the guard held: bites that got through, by where they landed, and how many hurt.
    let row = |r: [u32; 2]| format!("{{ landed = {}, hurt = {} }}", r[0], r[1]);
    writeln!(
        out,
        "    guard = {{ swing = {}, shove = {}, turned = {}, side = {}, open = {} }}, -- bites that got through, landing: from the front of a strike's look (swing, shove), of its facing only (the look still turning), the side of a shove's, or with no guard up",
        row(tally.swing),
        row(tally.shove),
        row(tally.turned),
        row(tally.side),
        row(tally.open)
    )?;
    // How a crawler's attacks that took hold hurt.
    writeln!(
        out,
        "    crawlerWound = {{ took = {}, hurt = {} }}, -- a crawler's attacks that put the survivor into its reaction, and those of them that also hurt it",
        wounded.took, wounded.hurt
    )?;
    writeln!(out, "    build = \"{selected}\",")?;
    writeln!(out, "    runs = {{ {} }},", runs.iter().map(|r| format!("\"{r}\"")).collect::<Vec<_>>().join(", "))?;
    // Runs left out because the game ran under MIN_FPS frames a second.
    writeln!(out, "    starved = {{ {} }},", starved.iter().map(|r| format!("\"{r}\"")).collect::<Vec<_>>().join(", "))?;
    out.push_str("}\n");
    Ok((out, selected.to_owned()))
}

/// The evidence directories to read: those given, or every one under `.lab/`.
fn evidence(root: &Path, given: &[PathBuf]) -> Result<Vec<PathBuf>> {
    if !given.is_empty() {
        return Ok(given.to_vec());
    }
    let lab = root.join(".lab");
    let mut dirs: Vec<PathBuf> = std::fs::read_dir(&lab)
        .with_context(|| format!("read {}", lab.display()))?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.join("client.log").is_file())
        .collect();
    dirs.sort();
    Ok(dirs)
}

/// What a Measured.lua text holds of each quantity: its readings' count, least, median and greatest.
fn ranges(text: &str) -> BTreeMap<String, (u32, f64, f64, f64)> {
    let mut out = BTreeMap::new();
    for line in text.lines() {
        let Some((name, rest)) = line.trim().split_once(" = { n = ") else { continue };
        let value = |key: &str| -> Option<f64> {
            let at = rest.find(&format!("{key} = "))? + key.len() + 3;
            rest[at..].split([',', ' ', '}']).next()?.parse().ok()
        };
        let n = rest.split([',', ' ']).next().and_then(|v| v.parse::<u32>().ok());
        if let (Some(n), Some(min), Some(median), Some(max)) = (n, value("min"), value("median"), value("max")) {
            out.insert(name.to_string(), (n, min, median, max));
        }
    }
    out
}

/// Conformance: does the model foretell a run it was not made from? Each run named (the newest under `.lab/`, or with
/// `all` every one in turn) is held out: the model's ranges are measured from all the others, the run's own readings
/// by themselves, and for every kind of quantity the run measured it is said whether its readings stayed inside what
/// the model expected (between the best and the worst case its profiles would hold), and by how much not. Where a
/// kind falls outside, the model is wrong about the game there: that is where fidelity work goes, and nowhere else.
pub fn conform(given: &[PathBuf], all: bool) -> Result<()> {
    let root = crate::package::repo_root();
    let facts = std::fs::read_to_string(root.join("mod/ZedWatch/common/media/lua/client/ZedWatch/GameFacts.lua")).context("read GameFacts.lua")?;
    let weapons = std::fs::read_to_string(root.join("tests/arena/weapons.lua")).context("read weapons.lua")?;
    let every = evidence(&root, &[])?;
    let held: Vec<PathBuf> = if !given.is_empty() {
        given.to_vec()
    } else if all {
        every.clone()
    } else {
        // (The newest by its log's date, not by its name.)
        let newest = every.iter().max_by_key(|d| std::fs::metadata(d.join("client.log")).and_then(|m| m.modified()).ok());
        newest.cloned().into_iter().collect()
    };
    if held.is_empty() {
        bail!("no runs with a client log under .lab/");
    }
    let (mut inside_all, mut kinds_all) = (0, 0);
    for run in &held {
        let name = run.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let others: Vec<PathBuf> = every.iter().filter(|d| d.canonicalize().ok() != run.canonicalize().ok()).cloned().collect();
        if others.is_empty() {
            bail!("conformance needs another run to make the model from");
        }
        let (own, game_build) = measured(std::slice::from_ref(run), &facts, &weapons, None)?;
        let own = ranges(&own);
        if own.is_empty() {
            println!("CONFORM {name}: nothing measured (no stretch at speed, or no combat)");
            continue;
        }
        let (model, _) = measured(&others, &facts, &weapons, Some(&game_build))?;
        let model = ranges(&model);
        if model.is_empty() {
            println!("CONFORM {name}: no reference measurements for game build {game_build}");
            continue;
        }
        let (mut inside, mut kinds) = (0, 0);
        println!("CONFORM {name}: held out, comparing game build {game_build}");
        println!("  {:<18} {:>5} {:>19} {:>19}  verdict", "kind", "n", "this run", "the model");
        for (kind, (n, least, _, most)) in &own {
            let Some((_, lo, _, hi)) = model.get(kind) else {
                println!("  {kind:<18} {n:>5} {:>19} {:>19}  new: the model has no reading of it", format!("{least:.3}..{most:.3}"), "-");
                continue;
            };
            kinds += 1;
            // (A hundredth of the range's width, or a thousandth of a unit, is the readings' own grain.)
            let grain = ((hi - lo) * 0.01).max(0.001);
            let verdict = if *least < lo - grain && *most > hi + grain {
                format!("OUTSIDE both ways: {:.3} under, {:.3} over", lo - least, most - hi)
            } else if *least < lo - grain {
                format!("OUTSIDE: {:.3} under the least", lo - least)
            } else if *most > hi + grain {
                format!("OUTSIDE: {:.3} over the greatest", most - hi)
            } else {
                inside += 1;
                "inside".to_string()
            };
            println!("  {kind:<18} {n:>5} {:>19} {:>19}  {verdict}", format!("{least:.3}..{most:.3}"), format!("{lo:.3}..{hi:.3}"));
        }
        println!("CONFORM {name}: {inside} of {kinds} kinds inside what the model expected");
        inside_all += inside;
        kinds_all += kinds;
    }
    if held.len() > 1 {
        println!("CONFORM all: {inside_all} of {kinds_all} kinds inside over {} runs", held.len());
    }
    Ok(())
}

pub fn run(given: &[PathBuf], check: bool) -> Result<()> {
    let root = crate::package::repo_root();
    let path = root.join("mod/ZedWatch/common/media/lua/client/ZedWatch/Measured.lua");
    let facts = std::fs::read_to_string(root.join("mod/ZedWatch/common/media/lua/client/ZedWatch/GameFacts.lua")).context("read GameFacts.lua")?;
    let weapons = std::fs::read_to_string(root.join("tests/arena/weapons.lua")).context("read weapons.lua")?;
    let (text, _) = measured(&evidence(&root, given)?, &facts, &weapons, None)?;
    let current = std::fs::read_to_string(&path).unwrap_or_default();
    if check {
        if current != text {
            bail!("{} does not match the traces at hand: run `zw-lab calibrate`", path.display());
        }
        println!("measured facts match the traces");
    } else if current == text {
        println!("unchanged {}", path.display());
    } else {
        std::fs::write(&path, &text)?;
        println!("wrote {}", path.display());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_measured_text_gives_each_kind_its_count_and_range() {
        let text = "return {\n    hitReaction = { n = 12, aside = 1, min = 1.628, median = 1.826, max = 2.9 }, -- about\n    hitPush = { n = 3, aside = 0, min = -0.05, median = 0.02, max = 0.13 }, -- about\n    build = \"42\",\n}\n";
        let r = ranges(text);
        assert_eq!(r.len(), 2);
        assert_eq!(r["hitReaction"], (12, 1.628, 1.826, 2.9));
        assert_eq!(r["hitPush"], (3, -0.05, 0.02, 0.13));
    }

    #[test]
    fn reactions_that_end_in_recovery_are_measured_and_cut_ones_are_not() {
        // Zombie 7 reels 1.8 s from a blow and lunges again; zombie 8 reels 0.4 s and is
        // knocked down (cut short); a shove staggers zombie 7 for 0.69 s; the survivor reels
        // 1.5 s from a bite. Zombie 9 staggers half a second after a blow, and reels, not from it (a bite
        // fended off).
        let hit = |t: u64, id: &str| Hit { t, id: id.to_string(), d: 1.0, hp: 0.6, taken: None };
        let hits = [hit(950, "7"), hit(1000, "9"), hit(1050, "8"), hit(3050, "7")];
        let trace = "\
LOG  : Lua f:1> [ZWLAB] ZSTATE 1500 9 StaggerBackState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:1> [ZWLAB] ZSTATE 2200 9 ZombieIdleState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:1> [ZWLAB] ZSTATE 2300 9 ZombieHitReactionState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:1> [ZWLAB] ZSTATE 4100 9 LungeState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:1> [ZWLAB] ZSTATE 1000 7 ZombieHitReactionState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:2> [ZWLAB] ZSTATE 1100 8 ZombieHitReactionState - d=1.0 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:3> [ZWLAB] ZSTATE 1500 8 ZombieOnGroundState - d=1.2 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:4> [ZWLAB] ZSTATE 2800 7 LungeState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:5> [ZWLAB] PSTATE 3000 PlayerHitReactionState - face=1.00,0.00
LOG  : Lua f:6> [ZWLAB] ZSTATE 3100 7 StaggerBackState - d=0.6 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:7> [ZWLAB] ZSTATE 3790 7 ZombieIdleState - d=1.4 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:8> [ZWLAB] PSTATE 4500 IdleState - face=1.00,0.00
";
        let mut out = BTreeMap::new();
        durations(trace, &hits, &mut out);
        assert_eq!(out.get("hitReaction"), Some(&vec![1.8]));
        assert_eq!(out.get("shoveStagger").map(|v| (v[0] * 1000.0).round()), Some(690.0));
        assert_eq!(out.get("recoil"), Some(&vec![1.5]));
    }

    #[test]
    fn a_lunge_is_the_zombies_own_speed_over_its_animations_pace() {
        let facts = "    speeds = {\n        walk = { [\"slow1\"] = 0.4687 },\n        lunge = { [\"3\"] = 1.3, [\"sprint1\"] = 4.0, default = 1.5 },\n";
        let paces = lunge_paces(facts).unwrap();
        assert_eq!((paces["3"], paces["sprint1"], paces["default"]), (1.3, 4.0, 1.5));
        let z = |t: u64, id: u32, state: &str| line(t, &format!("ZSTATE @ {id} {state} - d=3.00 hp=1.00 seen=1.0 dot=1.00 look=1.00 crawl=false"));
        let at = |t: u64, id: u32, x: f64| line(t, &format!("ZP @ {id} {x:.3},0.000"));
        let near = |id: u32, walk: &str| line(900, &format!("ZNEAR @ {id} LungeState d=3.00 walk={walk}"));
        // Zombie 7, slow1, lunges from 1000 to 2000 at 1.5 tiles/s (0.15 every 100 ms; its first 200 ms
        // slower), as most do: 1. Zombie 8, a type 3 whose own clip is slower than most, at 1.65: over
        // 1.5, 1.1. Zombie 9's walk type is not known.
        let mut trace = near(7, "slow1") + &near(8, "3");
        for id in [7u32, 8, 9] {
            let v = if id == 8 { 0.165 } else { 0.15 };
            trace += &z(1000, id, "LungeState");
            for k in 0..=10u64 {
                let x = if k < 2 { 0.01 * k as f64 } else { v * k as f64 };
                trace += &at(1000 + 100 * k, id, x);
            }
            trace += &z(2050, id, "AttackState");
        }
        let mut out = BTreeMap::new();
        lunges(&events(&trace), &paces, &mut out);
        let got = out.get("lunge").cloned().unwrap_or_default();
        assert_eq!(got.len(), 2, "{got:?}");
        assert!((got[0] - 1.0).abs() < 1e-6 && (got[1] - 1.1).abs() < 1e-6, "{got:?}");
    }

    #[test]
    fn a_knock_down_is_timed_from_the_stagger_to_the_ground_lying_and_getting_up() {
        // Zombie 7 staggers at 1000, lies from 3100 (2.1 s), gets up from 5000 (1.9 s) and lunges at
        // 7300 (2.3 s). Zombie 8's stagger ends standing: no fall. Zombie 9, first seen lying,
        // gets up and is down again before it comes on: its lying is timed, its getting up is not.
        let z = |t: u64, id: u32, state: &str| line(t, &format!("ZSTATE @ {id} {state} - d=1.00 hp=1.00 seen=1.0 dot=1.00 look=1.00 crawl=false"));
        let mut trace = z(1000, 7, "StaggerBackState") + &z(3100, 7, "ZombieOnGroundState") + &z(5000, 7, "ZombieGetUpState") + &z(7300, 7, "LungeState");
        trace += &(z(1000, 8, "StaggerBackState") + &z(1700, 8, "LungeState"));
        trace += &(z(1000, 9, "ZombieOnGroundState") + &z(2500, 9, "ZombieGetUpState") + &z(3000, 9, "ZombieOnGroundState"));
        let mut out = BTreeMap::new();
        downs(&events(&trace), &mut out);
        assert_eq!(out.get("downFall"), Some(&vec![2.1]));
        assert_eq!(out.get("downLie"), Some(&vec![1.9, 1.5]));
        assert_eq!(out.get("downGetUp"), Some(&vec![2.3]));
    }

    #[test]
    fn a_swing_is_timed_against_its_clip_at_the_speed_the_engine_rolled() {
        // An axe swung at combat speed 0.8: its 1.0 s clip runs 1.25 s, its blow is checked 25 % in (0.3125 s) and
        // landed 0.34 s after the press, 0.0275 s later; its swing state was over after 1.0 s, 0.8 of the clip. The melee
        // delay, 12 set then, ran down 1.2 a frame of 40 ms: 30 a second. A shove, a swing aimed at the floor and
        // a sledgehammer's (whose attacks differ) are not read.
        let facts = "return {\n    attacks = {\n        [\"2handed\"] = { clip = 1, speed = \"combat\", hit = 0.25, delay = 12 },\n        [\"heavy\"] = { clip = 2.5, speed = \"combat\", hit = 0.25, late = { clip = 2.2, speed = \"combat\", hit = 0.32 } },\n    },\n}";
        let arms = weapons("    { name = \"Axe\", type = \"2handed\", range = 1.2, minDamage = 0.8, maxDamage = 2 }\n    { name = \"Sledgehammer\", type = \"heavy\", range = 1.5, minDamage = 3, maxDamage = 5 }\n");
        let clips = attack_clips(facts);
        assert_eq!(clips.get("2handed"), Some(&(1.0, 0.25)));
        assert_eq!(clips.get("heavy"), None);
        let mut trace = String::new();
        let at = |t: u64| 1_700_000_000_000 + t;
        let mut line = |text: String| writeln!(trace, "LOG f:1> [ZWLAB] {text}").unwrap();
        for (t0, weapon, shove, floor) in [(0, "Axe", false, false), (3000, "BareHands", true, false), (6000, "Axe", false, true), (9000, "Sledgehammer", false, false)] {
            line(format!("SWING {} {weapon} {shove} cs=0.8000 near=-", at(t0)));
            line(format!("PSTATE {} SwipeStatePlayer default face=1.00,0.00 look=1.00,0.00 shove={shove} floor={floor}", at(t0 + 40)));
            line(format!("ZHIT {} 7 d=1.00 hp=1.0 ht=0", at(t0 + 340)));
            line(format!("PSTATE {} IdleState - face=1.00,0.00 look=1.00,0.00 shove=false floor=false", at(t0 + 1000)));
        }
        for k in 0..=10u64 {
            line(format!("MD {} {:.3}", at(1000 + k * 40), (12.0 - 1.2 * k as f64).max(0.0)));
        }
        let mut out = BTreeMap::new();
        swings(&events(&trace), &clips, &arms, &mut out);
        let round = |v: &Vec<f64>| v.iter().map(|x| (x * 10000.0).round() / 10000.0).collect::<Vec<_>>();
        assert_eq!(out.get("hitDelay").map(round), Some(vec![0.0275]));
        assert_eq!(out.get("release").map(round), Some(vec![0.8]));
        assert_eq!(out.get("meleeDelay").map(round), Some(vec![30.0]));
    }

    #[test]
    fn a_push_is_how_far_a_zombie_that_comes_on_again_was_moved_away() {
        // The survivor stands at (10, 10). Zombie 7, a tile east, reels from a blow and is 0.1 tiles farther
        // east as it comes on again; shoved at 1.1 tiles, 0.7 farther; shoved again, it ends on the ground: not
        // a push. Zombie 8, a tile north, steps 0.05 toward the survivor as it reels: none. Zombie 9 reels with
        // no blow of the survivor's, a tile off: not a push either.
        let trace = "\
LOG  : Lua f:1> [ZWLAB] ZHIT 1700000000050 7 d=1.00 hp=0.6
LOG  : Lua f:1> [ZWLAB] ZHIT 1700000000050 8 d=1.00 hp=0.6
LOG  : Lua f:1> [ZWLAB] ZHIT 1700000002150 7 d=1.10 hp=0.6
LOG  : Lua f:1> [ZWLAB] ZHIT 1700000002950 7 d=1.80 hp=0.6
LOG  : Lua f:1> [ZWLAB] ZP 1700000000000 9 11.000,10.500
LOG  : Lua f:1> [ZWLAB] ZSTATE 1700000000100 9 ZombieHitReactionState - d=1.00 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:1> [ZWLAB] ZP 1700000000300 9 12.000,11.000
LOG  : Lua f:1> [ZWLAB] ZSTATE 1700000002000 9 LungeState - d=1.10 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:1> [ZWLAB] PP 1700000000000 10.000,10.000
LOG  : Lua f:1> [ZWLAB] ZP 1700000000000 7 11.000,10.000
LOG  : Lua f:1> [ZWLAB] ZP 1700000000000 8 10.000,11.000
LOG  : Lua f:2> [ZWLAB] ZSTATE 1700000000100 7 ZombieHitReactionState - d=1.00 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:2> [ZWLAB] ZSTATE 1700000000100 8 ZombieHitReactionState - d=1.00 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:3> [ZWLAB] ZP 1700000000300 7 11.060,10.000
LOG  : Lua f:3> [ZWLAB] ZP 1700000000300 8 10.000,10.950
LOG  : Lua f:4> [ZWLAB] ZP 1700000001500 7 11.100,10.000
LOG  : Lua f:5> [ZWLAB] ZSTATE 1700000002000 7 LungeState - d=1.10 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:5> [ZWLAB] ZSTATE 1700000002000 8 WalkTowardState - d=0.95 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:6> [ZWLAB] ZSTATE 1700000002200 7 StaggerBackState - d=1.10 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:7> [ZWLAB] ZP 1700000002800 7 11.800,10.000
LOG  : Lua f:8> [ZWLAB] ZSTATE 1700000002900 7 WalkTowardState - d=1.80 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:9> [ZWLAB] ZSTATE 1700000003000 7 StaggerBackState - d=1.80 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
LOG  : Lua f:9> [ZWLAB] ZP 1700000004000 7 13.800,10.000
LOG  : Lua f:9> [ZWLAB] ZSTATE 1700000005000 7 ZombieOnGroundState - d=3.80 hp=0.6 seen=1.0 dot=1.00 look=1.00 crawl=false
";
        let mut out = BTreeMap::new();
        pushes(&events(trace), &mut out);
        let round = |v: &Vec<f64>| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>();
        assert_eq!(out.get("hitPush").map(round), Some(vec![100.0, 0.0]));
        assert_eq!(out.get("shovePush").map(round), Some(vec![700.0]));
    }

    #[test]
    fn a_start_is_how_long_the_survivor_would_have_stood_still() {
        // Looking east, it starts to move east at 0.1 s: at 2 tiles/s from 0.2 s on it has stood 0.1 s
        // (and started at 0.1 s). Standing again, it starts west from looking east, going at 2 tiles/s from 0.4 s
        // after. A move half off the look (60 degrees) is neither.
        let mut trace = String::new();
        let at = |t: u64| 1_700_000_000_000 + t;
        let mut walk = |t0: u64, start: u64, dx: f64, dy: f64, x: &mut f64, y: &mut f64| {
            writeln!(trace, "LOG f:1> [ZWLAB] PP {} {:.3},{:.3}", at(t0), x, y).unwrap();
            writeln!(trace, "LOG f:1> [ZWLAB] PSTATE {} IdleState - face=1.00,0.00 look=1.00,0.00 shove=false floor=false", at(t0)).unwrap();
            writeln!(trace, "LOG f:1> [ZWLAB] PSTATE {} PlayerMovementState - face=1.00,0.00 look=1.00,0.00 shove=false floor=false", at(t0 + 100)).unwrap();
            let (x0, y0) = (*x, *y);
            for k in 1..=10 {
                let t = t0 + 100 + start + k * 50;
                let d = 2.0 * (k * 50) as f64 / 1000.0;
                (*x, *y) = (x0 + dx * d, y0 + dy * d);
                writeln!(trace, "LOG f:1> [ZWLAB] PP {} {:.3},{:.3}", at(t), x, y).unwrap();
            }
        };
        let (mut x, mut y) = (10.0, 10.0);
        walk(0, 100, 1.0, 0.0, &mut x, &mut y);
        walk(5000, 400, -1.0, 0.0, &mut x, &mut y);
        walk(10000, 200, 0.5, 0.75f64.sqrt(), &mut x, &mut y);
        let mut out = BTreeMap::new();
        starts(&events(&trace), &mut out);
        let round = |v: &Vec<f64>| v.iter().map(|x| (x * 100.0).round()).collect::<Vec<_>>();
        assert_eq!(out.get("moveStart").map(round), Some(vec![10.0]));
        assert_eq!(out.get("moveTurn").map(round), Some(vec![40.0]));
    }

    #[test]
    fn a_stop_is_how_long_the_survivor_goes_on_at_its_pace() {
        // Walking east at 2 tiles/s (0.08 a frame of 40 ms), it presses a strike at 0.4 s and comes to a stand 0.28 tiles
        // on, as after 0.14 s more. Pressed standing (at 3 s), a strike says nothing.
        let mut trace = String::new();
        let at = |t: u64| 1_700_000_000_000 + t;
        let mut line = |text: String| writeln!(trace, "LOG f:1> [ZWLAB] {text}").unwrap();
        for k in 0..=10u64 {
            line(format!("PP {} {:.3},10.000", at(k * 40), 10.0 + 0.08 * k as f64));
        }
        line(format!("SWING {} Axe false cs=0.9 near=-", at(400)));
        line(format!("PSTATE {} SwipeStatePlayer default face=1.00,0.00 look=1.00,0.00 shove=false floor=false", at(440)));
        line(format!("PP {} 10.950,10.000", at(480)));
        line(format!("PP {} 11.080,10.000", at(640)));
        line(format!("PSTATE {} IdleState - face=1.00,0.00 look=1.00,0.00 shove=false floor=false", at(1400)));
        line(format!("SWING {} Axe false cs=0.9 near=-", at(3000)));
        let mut out = BTreeMap::new();
        stops(&events(&trace), &mut out);
        let round = |v: &Vec<f64>| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>();
        assert_eq!(out.get("moveStop").map(round), Some(vec![140.0]));
    }

    #[test]
    fn a_bump_is_timed_to_the_survivor_moving_again_and_a_fall_to_its_getting_up() {
        // A bump at 1000 walked out of at 1470; a bump at 2000 that falls (get-up at 3500) and
        // stands at 4670; a bump cut short by a bite is not counted.
        let trace = "\
x [ZWLAB] PSTATE 1000 BumpedState - face=1.00,0.00
x [ZWLAB] PSTATE 1470 PlayerMovementState - face=1.00,0.00
x [ZWLAB] PSTATE 2000 BumpedState - face=1.00,0.00
x [ZWLAB] PSTATE 3500 PlayerGetUpState - face=1.00,0.00
x [ZWLAB] PSTATE 4670 IdleState - face=1.00,0.00
x [ZWLAB] PSTATE 5000 BumpedState - face=1.00,0.00
x [ZWLAB] PSTATE 5300 PlayerHitReactionState - face=1.00,0.00
x [ZWLAB] PSTATE 6000 IdleState - face=1.00,0.00
";
        let mut out = BTreeMap::new();
        durations(trace, &[], &mut out);
        assert_eq!(out.get("bump").map(|v| (v[0] * 1000.0).round()), Some(470.0));
        assert_eq!(out.get("fall").map(|v| (v[0] * 1000.0).round()), Some(2670.0));
        assert_eq!(out.get("bump").map(Vec::len), Some(1));
    }

    #[test]
    fn a_bump_at_hand_is_timed_from_setting_off_and_its_zombie_until_it_comes_on() {
        // The survivor, standing, starts to run at 1000 and bumps zombie 7 at 1040 (its attack over); the zombie comes
        // on again at 3140. A bump at 6300, 1300 ms after setting off, is of one it met on its way. It goes 1.35 tiles
        // in the 450 ms of the first: 3.0 a second.
        let me = |t: u64, state: &str| line(t, &format!("PSTATE @ {state} - face=1,0 look=1,0 shove=false floor=false"));
        let mut trace = me(500, "IdleState");
        trace += &me(1000, "PlayerMovementState");
        trace += &line(1040, "PP @ 10.00,20.00");
        trace += &me(1040, "BumpedState");
        trace += &line(1040, "ZSTATE @ 7 BumpedState - d=0.5 hp=1.00");
        trace += &line(1250, "PP @ 10.60,20.00");
        trace += &line(1490, "PP @ 11.35,20.00");
        trace += &me(1490, "PlayerMovementState");
        trace += &line(3140, "ZSTATE @ 7 LungeState - d=2.0 hp=1.00");
        trace += &me(4000, "IdleState");
        trace += &me(5000, "PlayerMovementState");
        trace += &me(6300, "BumpedState");
        trace += &me(6750, "IdleState");
        let mut out = BTreeMap::new();
        durations(&trace, &[], &mut out);
        bump_paces(&events(&trace), &mut out);
        let ms = |q: &str| out.get(q).map(|v| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>());
        assert_eq!(ms("bumpStart"), Some(vec![40.0]));
        assert_eq!(ms("bumpStagger"), Some(vec![2100.0]));
        assert_eq!(ms("bumpPace"), Some(vec![3000.0]));
    }

    #[test]
    fn a_run_s_frame_rate_comes_from_its_frame_counter_and_stamps() {
        // 25 frames a second for a minute, then 5.
        let mut log = String::new();
        for k in 0..=60u64 {
            log.push_str(&format!("LOG  : Lua f:{} st:1,000> [ZWLAB] PSTATE {} IdleState - face=1,0\n", k * 25, 1_795_000_000_000 + k * 1000));
        }
        assert!((fps(&log).unwrap() - 25.0).abs() < 1e-9);
        let slow: String = (0..=60u64).map(|k| format!("LOG  : Lua f:{} st:1> [ZWLAB] ZSTATE {} 7 LungeState - d=1\n", k * 5, 1_795_000_000_000 + k * 1000)).collect();
        assert!((fps(&slow).unwrap() - 5.0).abs() < 1e-9);
    }

    #[test]
    fn stretches_in_which_the_client_was_starved_are_left_out() {
        // 25 frames a second for half a minute, 12 for twenty seconds, 25 again for twenty.
        let (mut log, mut frame) = (String::new(), 0u64);
        for k in 0..=70u64 {
            log.push_str(&format!("LOG  : Lua f:{frame} st:1,000> [ZWLAB] PSTATE {} IdleState - face=1,0\n", 1_795_000_000_000 + k * 1000));
            frame += if (30..50).contains(&k) { 12 } else { 25 };
        }
        let lines = |log: &str| quick(log).iter().map(|t| t.lines().count()).collect::<Vec<_>>();
        assert_eq!(lines(&log), [30, 21]);
        // All of one that never is, whatever its other lines.
        let well = "LOG  : General f:0> version=1\n".to_string() + &log.lines().take(30).collect::<Vec<_>>().join("\n");
        assert_eq!(quick(&well), [well + "\n"]);
    }

    #[test]
    fn a_restarted_frame_counter_starts_a_new_trace_and_fps_window() {
        let line = |frame, ms| format!("LOG  : Lua f:{frame} st:1> [ZWLAB] PSTATE {} IdleState -\n", 1_795_000_000_000u64 + ms);
        let before = line(20, 0u64) + &line(70, 2000);
        let after = line(0, 2001) + &line(750, 32_001);
        let log = before.clone() + &after;
        assert_eq!(quick(&log), vec![before, after]);
        assert_eq!(fps(&log), Some(25.0)); // Only the second session lasted 30 seconds.
    }

    #[test]
    fn a_late_acknowledgement_belongs_to_the_same_trace() {
        let log = "LOG : Lua f:1 st:1> [ZWLAB] PSTATE 1795000001000 IdleState -\n\
                   LOG : Lua f:26 st:2> [ZWLAB] ACK 1795000000000 ok\n\
                   LOG : Lua f:751 st:3> [ZWLAB] PSTATE 1795000031000 IdleState -\n";
        assert_eq!(quick(log), [log]);
        assert_eq!(fps(log), Some(25.0)); // 750 frames in 30 s.
    }

    #[test]
    fn the_game_build_is_read_from_the_client_log() {
        let log = "LOG  : General f:0> version=42.22.2 3d39148846 demo=false\n";
        assert_eq!(build(log).as_deref(), Some("42.22.2 3d39148846"));
        assert_eq!(build("no version here"), None);
    }

    #[test]
    fn readings_far_from_the_median_are_set_aside() {
        // Median 1.8: 0.72 is under half of it (another event cut the reaction short) and 4.0
        // over twice it (a zombie left standing); 1.64-3.3 are kept.
        let v = vec![0.72, 1.64, 1.7, 1.8, 1.85, 3.3, 4.0];
        let (kept, aside) = cluster(&v, 2.0);
        assert_eq!(kept, vec![1.64, 1.7, 1.8, 1.85, 3.3]);
        assert_eq!(aside, 2);
    }

    /// A trace line as the lab client writes it at `t` ms into a run: `rest` with `@` for the
    /// stamp, which the `st:` clock trails by a minute.
    fn line(t: u64, rest: &str) -> String {
        let stamp = 1_795_000_000_000 + t;
        format!("LOG  : Lua f:1 st:{}> [ZWLAB] {}\n", stamp - 60_000, rest.replace('@', &stamp.to_string()))
    }

    #[test]
    fn a_bite_starts_a_moment_within_its_reach() {
        // Zombie 7 (slow1, lunging at 1.5 tiles/s) starts a bite 0.66 off: 0.06 within its 0.72, 40 ms of its pace; one
        // that has not seen the survivor for half a second, and one that was not lunging, do not count.
        let paces = HashMap::from([("default".to_string(), 1.5)]);
        let walks = HashMap::from([("7".to_string(), "slow1".to_string()), ("8".to_string(), "slow1".to_string()), ("9".to_string(), "slow1".to_string())]);
        let mut trace = line(900, "ZSTATE @ 7 LungeState - d=2.0 hp=1 seen=1.0 crawl=false");
        trace += &line(1000, "ZSTATE @ 7 AttackState start d=0.66 hp=1 seen=1.9 crawl=false");
        trace += &line(1100, "ZSTATE @ 8 LungeState - d=0.5 hp=1 seen=0.1 crawl=false");
        trace += &line(1200, "ZSTATE @ 8 AttackState start d=0.40 hp=1 seen=0.2 crawl=false");
        trace += &line(1300, "ZSTATE @ 9 ZombieIdleState - d=0.5 hp=1 seen=2.0 crawl=false");
        trace += &line(1400, "ZSTATE @ 9 AttackState start d=0.50 hp=1 seen=2.1 crawl=false");
        let mut out = BTreeMap::new();
        bite_starts(&trace, &walks, &paces, 0.72, 0.5, &mut out);
        assert_eq!(out.get("biteNear").map(|v| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>()), Some(vec![40.0]));
    }

    #[test]
    fn going_back_is_timed_between_the_two_paces() {
        // Walking east at 2 tiles/s it goes on that way until 1000, stands, turns and walks west at 2 tiles/s from 1400.
        // Its velocity over the last tenth of a second is the old pace until 1000 and the new one from 1500 (the tenth
        // of a second begun at 1400); over half of each is gone between.
        let mut trace = line(0, "PSTATE @ PlayerMovementState - face=1,0 look=1,0 shove=false floor=false");
        let mut x = 0.0f64;
        for k in 0..60u64 {
            let t = k * 50;
            if t > 0 && t <= 1000 {
                x += 0.1;
            } else if t > 1400 {
                x -= 0.1;
            }
            trace += &line(t, &format!("PP @ {x:.3},0.000"));
        }
        let mut out = BTreeMap::new();
        reversals(&events(&trace), &mut out);
        assert_eq!(out.get("moveBack").map(|v| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>()), Some(vec![500.0]));
    }

    #[test]
    fn the_sides_of_a_bite_come_from_the_game_facts() {
        let facts = "        [\"IsoGameCharacter.testDotSideEnum\"] = { 0.7, 0, -0.5, 0 },\n";
        let sides = Sides::read(facts).unwrap();
        assert_eq!((sides.front, sides.behind), (0.7, -0.5));
        // acos(0.7) = 45.573 degrees.
        assert!((sides.cone() - 45.573).abs() < 1e-3);
        assert!(Sides::read("return {}").is_err());
    }

    #[test]
    fn turns_are_timed_until_the_cone_covers_them_during_a_strike_or_standing_idle() {
        // The look settles at 1000; at 2000 the facing jumps 150 degrees away, the swing state
        // under way, and the look closes in a frame (40 ms) at a time until it is 44 degrees
        // off at 2240, inside the 45.573-degree cone. Timed from a frame before 2000: 0.28 s
        // for 150 - 45.573 = 104.427 degrees (1.82259 radians), 6.5093 radians a second. A
        // second turn of 70 degrees (under 30 outside the cone) is not counted.
        let mut trace = line(990, "PSTATE @ SwipeStatePlayer default face=1,0 look=1,0 shove=false floor=false");
        trace += &line(1000, "LOOK @ 1.0");
        for (k, g) in [150.0, 140.0, 120.0, 100.0, 80.0, 60.0, 44.0, 20.0, 1.5].iter().enumerate() {
            trace += &line(2000 + 40 * k as u64, &format!("LOOK @ {g}"));
        }
        trace += &line(3000, "LOOK @ 70.0");
        trace += &line(3040, "LOOK @ 40.0");
        trace += &line(3080, "LOOK @ 1.0");
        // Standing idle, a 160-degree turn waits two frames, then closes 20 degrees a frame
        // until 38 at 4320: 0.36 s from a frame before 4000 for 114.427 degrees (1.99713
        // radians), 5.5476 radians a second.
        trace += &line(3990, "PSTATE @ IdleState - face=1,0 look=1,0 shove=false floor=false");
        for (k, g) in [160.0, 160.0, 158.0, 138.0, 118.0, 98.0, 78.0, 58.0, 38.0, 1.0].iter().enumerate() {
            trace += &line(4000 + 40 * k as u64, &format!("LOOK @ {g}"));
        }
        // A floor strike does not turn the body: its turn covers only once idle again, and so
        // is neither a strike's nor (idle only part way) an idle one.
        trace += &line(4990, "PSTATE @ SwipeStatePlayer default face=1,0 look=1,0 shove=false floor=true");
        trace += &line(5000, "LOOK @ 150.0");
        trace += &line(5040, "LOOK @ 150.0");
        trace += &line(5900, "PSTATE @ IdleState - face=1,0 look=1,0 shove=false floor=true");
        trace += &line(5920, "LOOK @ 120.0");
        trace += &line(6000, "LOOK @ 40.0");
        let mut out = BTreeMap::new();
        turns(&events(&trace), 45.573, &mut out);
        let strike = out.get("turn").unwrap();
        assert_eq!(strike.len(), 1);
        assert!((strike[0] - 104.427f64.to_radians() / 0.28).abs() < 1e-6, "{strike:?}");
        let idle = out.get("turnIdle").unwrap();
        assert_eq!(idle.len(), 1);
        assert!((idle[0] - 114.427f64.to_radians() / 0.36).abs() < 1e-6, "{idle:?}");
    }

    #[test]
    fn a_body_come_to_stand_is_timed_until_it_starts_to_turn() {
        // Idle from moving at 1000 with the look 120 degrees off its facing (over 110: a turn
        // about): it holds two frames, then closes 19 degrees in 40 ms (475 a second) from the
        // sample at 1080: a 0.08 s wait. At 2000, as far off, it closes at once: no wait. At
        // 4000, 80 degrees off (under 110), it closes from the sample at 4040: 0.04 s.
        let mut trace = line(900, "PSTATE @ PlayerMovementState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(1000, "PSTATE @ IdleState - face=1,0 look=-0.5,0.866 shove=false floor=false");
        for (k, g) in [120.0, 120.0, 119.0, 100.0, 60.0, 20.0].iter().enumerate() {
            trace += &line(1000 + 40 * k as u64, &format!("LOOK @ {g}"));
        }
        trace += &line(1900, "PSTATE @ SwipeStatePlayer default face=1,0 look=0,1 shove=false floor=false");
        trace += &line(2000, "PSTATE @ IdleState - face=1,0 look=-0.5,0.866 shove=false floor=false");
        trace += &line(2000, "LOOK @ 120.0");
        trace += &line(2040, "LOOK @ 100.0");
        trace += &line(2080, "LOOK @ 1.0");
        // At 3000 it comes to stand looking where it faces; the facing jumps at 3571 and the
        // look closes at once: a turn while idle, not a wait to stand.
        trace += &line(2900, "PSTATE @ PlayerMovementState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(3000, "PSTATE @ IdleState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(3571, "LOOK @ 130.0");
        trace += &line(3607, "LOOK @ 110.0");
        trace += &line(3650, "LOOK @ 1.0");
        trace += &line(3900, "PSTATE @ PlayerMovementState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(4000, "PSTATE @ IdleState - face=1,0 look=0.17,0.985 shove=false floor=false");
        trace += &line(4000, "LOOK @ 80.0");
        trace += &line(4040, "LOOK @ 80.0");
        trace += &line(4080, "LOOK @ 60.0");
        trace += &line(4120, "LOOK @ 1.0");
        // At 5000, off, it moves again at 5100 before turning: nothing.
        trace += &line(4900, "PSTATE @ PlayerMovementState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(5000, "PSTATE @ IdleState - face=1,0 look=-0.5,0.866 shove=false floor=false");
        trace += &line(5000, "LOOK @ 120.0");
        trace += &line(5040, "LOOK @ 120.0");
        trace += &line(5100, "PSTATE @ PlayerMovementState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(5140, "LOOK @ 90.0");
        let mut out = BTreeMap::new();
        idle_waits(&events(&trace), 45.573, 110.0, &mut out);
        let ms = |q: &str| out.get(q).map(|v| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>());
        assert_eq!(ms("idleWaitAbout"), Some(vec![80.0, 0.0]));
        assert_eq!(ms("idleWait"), Some(vec![40.0]));
    }

    #[test]
    fn a_strike_pressed_mid_turn_is_timed_until_its_look_carries_back() {
        // Turning (looks traced at 960 and 1000), a strike is pressed at 1010 with the look 30
        // degrees off its new facing: the look carries on to 64 by 1130, then comes back, under
        // 30 at 1290: a 0.28 s carry-on, 34 degrees farther off. One pressed at 3010 the same
        // way closes at once (25 at 3050): one frame, 0.04 s, none farther. One pressed settled
        // (no look traced in the frame before its own) is not counted, nor one whose look
        // jumps to a new facing (60 degrees in a frame) before it comes back, nor one pressed
        // turning but not about (30 degrees off the frame before, under the 45 a turn about
        // goes on over).
        let mut trace = line(960, "LOOK @ 110.0");
        trace += &line(1000, "LOOK @ 30.0");
        trace += &line(1010, "SWING @ Axe false");
        trace += &line(1040, "PSTATE @ SwipeStatePlayer miss face=1,0 look=1,0 shove=false floor=false");
        for (k, g) in [40.0, 55.0, 64.0, 60.0, 50.0, 40.0, 29.0].iter().enumerate() {
            trace += &line(1050 + 40 * k as u64, &format!("LOOK @ {g}"));
        }
        trace += &line(2000, "PSTATE @ IdleState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(2960, "LOOK @ 50.0");
        trace += &line(3000, "LOOK @ 30.0");
        trace += &line(3010, "SWING @ Axe false");
        trace += &line(3050, "LOOK @ 25.0");
        trace += &line(4000, "LOOK @ 1.0");
        trace += &line(5000, "LOOK @ 40.0");
        trace += &line(5005, "SWING @ Axe false");
        trace += &line(5040, "LOOK @ 30.0");
        trace += &line(6960, "LOOK @ 80.0");
        trace += &line(7000, "LOOK @ 30.0");
        trace += &line(7010, "SWING @ BareHands true");
        trace += &line(7050, "LOOK @ 35.0");
        trace += &line(7090, "LOOK @ 95.0");
        trace += &line(7130, "LOOK @ 20.0");
        trace += &line(8960, "LOOK @ 30.0");
        trace += &line(9000, "LOOK @ 20.0");
        trace += &line(9010, "SWING @ Axe false");
        trace += &line(9050, "LOOK @ 15.0");
        let mut out = BTreeMap::new();
        carries(&events(&trace), 45.0, &mut out);
        let ms = |q: &str| out.get(q).map(|v| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>());
        assert_eq!(ms("turnCarry"), Some(vec![280.0, 40.0]));
        let angle = out.get("turnCarryAngle").unwrap();
        assert!((angle[0] - 34f64.to_radians()).abs() < 1e-9 && angle[1] == 0.0, "{angle:?}");
    }

    #[test]
    fn a_crawlers_attack_is_timed_until_the_survivor_reels_for_how_long_whether_it_hurts_and_until_it_attacks_again() {
        // Crawler 3 attacks at 1000 and again at 3170 (2.17 s later); the survivor reels 0.84 s
        // into each (at 1840 and 4010), for 1.68 and 1.69 s, and is hurt in the first (at 1900),
        // not in the second. Crawler 4 gets no reaction. A reaction at 20000 with a standing
        // zombie's bite under way then, and one at 30000 to no crawler's attack, are not counted.
        let attack = |t: u64, id: u32, crawl: bool| line(t, &format!("ZSTATE @ {id} AttackState start d=0.80 hp=1.00 seen=1.0 dot=1.00 look=1.00 crawl={crawl}"));
        let state = |t: u64, s: &str| line(t, &format!("PSTATE @ {s} - face=1,0 look=1,0 shove=false floor=false"));
        let hurt = |t: u64| line(t, "DAMAGE hp=100.0->96.9 wounds=0->1");
        let trace = attack(1000, 3, true)
            + &state(1840, "PlayerHitReactionState")
            + &hurt(1900)
            + &attack(3170, 3, true)
            + &state(3520, "IdleState")
            + &state(4010, "PlayerHitReactionState")
            + &state(5700, "IdleState")
            + &attack(9000, 4, true)
            + &state(9100, "IdleState")
            + &attack(19_000, 8, false)
            + &attack(19_200, 3, true)
            + &state(20_000, "PlayerHitReactionState")
            + &state(21_500, "IdleState")
            + &state(30_000, "PlayerHitReactionState")
            + &state(31_500, "IdleState");
        // A crawler's attack is over, by its clips, 0.3333 / 0.4 + 0.6667 / 0.4 = 2.5 s in.
        let facts = "        crawler = { start = { clip = 0.3333, speed = 0.4 }, success = { clip = 0.6667, speed = 0.4, hit = 0.5 }, fail = { clip = 0.9667, speed = 0.4 } },\n";
        assert_eq!(crawler_over(facts).unwrap(), 2500);
        let mut out = BTreeMap::new();
        let mut tally = Wounds::default();
        crawls(&events(&trace), crawler_over(facts).unwrap(), &mut tally, &mut out);
        let ms = |q: &str| out.get(q).map(|v| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>());
        assert_eq!(ms("crawlerReact"), Some(vec![840.0, 840.0]));
        assert_eq!(ms("crawlerReel"), Some(vec![1680.0, 1690.0]));
        assert_eq!(ms("crawlerAgain"), Some(vec![2170.0, 16_030.0]));
        assert_eq!((tally.took, tally.hurt), (2, 1));
    }

    #[test]
    fn a_climb_is_timed_against_its_clips_from_coming_over_the_top() {
        // The clips: on the floor from 0.4 s after coming over until 2.6 s, done at 4.0 s; through a window others.
        let facts = "    climbs = {\n        fence = { success = { over = 4, floor = { 0.4, 2.6 }, travel = 0.8 }, start = 0.3 },\n\
                     \x20       window = { lunge = { over = 4.8, floor = { 0.5, 4.5 }, check = 1.8 }, start = 0.3 },\n        stagger = { front = 2 },\n    },\n";
        let times = climb_times(facts);
        assert_eq!(times[&("fence".to_string(), "success".to_string())], [0.4, 2.6, 4.0]);
        assert_eq!(times[&("window".to_string(), "lunge".to_string())], [0.5, 4.5, 4.8]);
        let z = |t: u64, what: &str| line(t, &format!("ZCLIMB @ {what}"));
        let at = |t: u64, id: u32, what: &str, started: bool, prone: bool| z(t, &format!("{id} {what} started={started} flopped=false prone={prone} d=2.00"));
        // One over a fence: over the top at 1 s, down 0.45 s later, up 2.7 s later, done after 4.02 s. One is
        // struck on the floor: it stands up no more, and what it does then is not its climb's end. One whose
        // outcome no clip tells says nothing. One through a window lies down 0.6 s after coming over. One first seen
        // when it was over says nothing, nor does the end of one that has gone out of sight still climbing.
        let trace = at(700, 5, "Fence success", false, false) + &at(1000, 5, "Fence success", true, false)
            + &at(1450, 5, "Fence success", true, true) + &at(3700, 5, "Fence success", true, false) + &z(5020, "5 over ZombieIdleState d=2.00")
            + &at(5700, 6, "Fence success", false, false) + &at(6000, 6, "Fence success", true, false) + &at(6500, 6, "Fence success", true, true)
            + &z(7000, "6 over ZombieHitReactionState d=1.00")
            + &at(7700, 7, "Fence fall", false, false) + &at(8000, 7, "Fence fall", true, false) + &at(8500, 7, "Fence fall", true, true)
            + &at(8700, 8, "Window lunge", false, false) + &at(9000, 8, "Window lunge", true, false) + &at(9600, 8, "Window lunge", true, true)
            + &at(10_000, 9, "Fence success", true, false) + &at(10_100, 9, "Fence success", true, true) + &at(11_000, 9, "Fence success", true, false)
            + &z(12_000, "9 over ZombieIdleState d=2.00")
            + &at(12_700, 4, "Fence success", false, false) + &at(13_000, 4, "Fence success", true, false) + &at(13_400, 4, "Fence success", true, true)
            + &at(15_600, 4, "Fence success", true, false) + &z(16_000, "4 over ClimbOverFenceState d=12.01");
        // Nor does one farther off, or one the client stopped for half a second in.
        let trace = trace + &z(17_000, "2 Fence success started=false flopped=false prone=false d=7.00")
            + &z(17_300, "2 Fence success started=true flopped=false prone=false d=6.50") + &z(18_200, "2 Fence success started=true flopped=true prone=true d=5.90");
        let framed = |frame: u32, t: u64, what: &str| {
            format!("LOG  : Lua f:{frame} st:1> [ZWLAB] ZCLIMB {} 3 Fence success started={what} d=2.00\n", 1_795_000_000_000u64 + t)
        };
        let trace = trace + &framed(10, 20_000, "false flopped=false prone=false") + &framed(20, 20_300, "true flopped=false prone=false")
            + &framed(21, 20_800, "true flopped=true prone=false") + &framed(24, 21_200, "true flopped=true prone=true");
        let mut out = BTreeMap::new();
        climbs(&trace, &times, &mut out);
        let got = out.get("climbLate").cloned().unwrap_or_default();
        let want = [0.05, 0.1, 0.02, 0.1, 0.1, 0.0, 0.0];
        assert!(got.len() == want.len() && got.iter().zip(want).all(|(g, w)| (g - w).abs() < 1e-9), "{got:?}");
    }

    #[test]
    fn a_kill_bounds_what_its_blows_did_of_what_the_formula_expects() {
        // The formula's blow: the axe's mean roll 1.4, at weapon level 0 (x 0.3) for a first
        // target (/ 0.5), x 1.5 received x 0.15 melee reduction, 0.189, times 2 x distance over
        // its 1.2 reach: at 1.2 tiles 0.378, and 1 x 0.189 closer than 0.18 (a factor under 0.3).
        let facts = "\n        [\"CombatManager.getHitDamage\"] = { 0.5, 0.1 },\n\
                     \x20       [\"CombatManager.getRangeDel\"] = { 1, 0.5, 2, 0.3, 1, 1, 0, 1000 },\n\
                     \x20       [\"IsoGameCharacter.Hit\"] = { 0, 1, 4, 2, 1.5, 1, 1.5, 0 },\n\
                     \x20       BASE_WEAPON_DAMAGE_MULTIPLIER = 0.3,\n\
                     \x20       NON_PLAYER_RECEIVED_DAMAGE_MULTIPLIER = 1.5,\n\
                     \x20       GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER = 0.15,\n\
                     \x20       ENDURANCE = { 0.75, 0.5, 0.25, 0.1, 0 },\n";
        let model = BlowModel::read(facts).unwrap();
        let arms = weapons(
            "    { name = \"Axe\", range = 1.2, minRange = 0.61, minDamage = 0.8, maxDamage = 2, categories = { \"axe\" } },\n\
             \x20   { name = \"BareHands\", range = 1.1, minRange = 0, minDamage = 0.2, maxDamage = 0.4, categories = { \"unarmed\" } },\n",
        );
        assert!(!arms.contains_key("BareHands"), "bare hands are no weapon");
        assert!((model.blow(&arms["Axe"], 1.2) - 0.378).abs() < 1e-9);
        assert!((model.blow(&arms["Axe"], 0.1) - 0.189).abs() < 1e-9);
        assert_eq!(fresh(facts).unwrap(), 0.75);
        let press = |t: u64, what: &str, floor: bool| line(t, &format!("SWING @ {what}")) + &line(t + 10, &format!("PSTATE @ SwipeStatePlayer miss face=1,0 look=1,0 shove=false floor={floor}"));
        let axe = |t: u64, floor: bool| press(t, "Axe false", floor);
        let hit = |t: u64, id: u32, hp: f64| line(t, &format!("ZHIT @ {id} d=1.20 hp={hp:.2}"));
        let alive = |t: u64, id: u32, state: &str, hp: f64| line(t, &format!("ZSTATE @ {id} {state} - d=1.20 hp={hp:.2} seen=1.0 dot=1.00"));
        let died = |t: u64| line(t, "KILL 1");
        let mut trace = line(900, "ACK @ ok status end=1.000 mods=1.000");
        // Zombie 5 takes three blows, 1.134 expected of them, to its health of 1; the first two, 0.756
        // expected, did 0.7.
        trace += &(axe(1000, false) + &hit(1100, 5, 1.0) + &alive(1140, 5, "ZombieHitReactionState", 0.7));
        trace += &(axe(2500, false) + &hit(2600, 5, 0.7) + &alive(2640, 5, "ZombieHitReactionState", 0.3));
        trace += &(axe(4000, false) + &hit(4100, 5, 0.3) + &died(4800));
        // Zombie 6 lives; zombie 7 takes a blow aimed at the floor; zombies 9 and 10 are struck
        // together; zombie 14 lies on the ground; zombie 15 is not seen to die.
        trace += &(axe(6000, false) + &hit(6100, 6, 1.0) + &alive(6140, 6, "ZombieHitReactionState", 0.5));
        trace += &(axe(8000, true) + &hit(8100, 7, 1.0) + &died(8500));
        trace += &(axe(10_000, false) + &hit(10_100, 9, 0.2) + &hit(10_100, 10, 0.2) + &died(10_500) + &died(10_500));
        trace += &(alive(11_900, 14, "ZombieOnGroundState", 1.0) + &axe(12_000, false) + &hit(12_100, 14, 0.2) + &died(12_500));
        trace += &(axe(14_000, false) + &hit(14_100, 15, 0.2));
        // Zombie 11 is shoved, and pushed bare-handed, before one blow (0.378) kills it.
        trace += &(press(16_000, "Axe true", false) + &hit(16_100, 11, 1.0) + &alive(16_140, 11, "StaggerBackState", 1.0));
        trace += &(press(17_500, "BareHands false", false) + &hit(17_600, 11, 1.0) + &alive(17_640, 11, "StaggerBackState", 1.0));
        trace += &(axe(19_000, false) + &hit(19_100, 11, 1.0) + &died(19_900));
        // Zombie 12 is killed by a tired survivor (endurance 0.75 is a level of the moodle).
        trace += &(line(20_500, "ACK @ ok status end=0.750 mods=1.000") + &axe(21_000, false) + &hit(21_100, 12, 1.0) + &died(21_900));
        // Zombie 13 by one blow of a survivor whose own multipliers double it: 0.756.
        trace += &(line(22_500, "ACK @ ok status end=1.000 mods=2.000") + &axe(23_000, false) + &hit(23_100, 13, 1.0) + &died(23_900));
        // Zombie 16, whose clothes keep 14 percent off three of the ten parts a standing blow may hit,
        // twice that under the sandbox's factor 2 (0.28 x 0.3 = 0.084 of a blow on average), takes
        // four blows, the engine's count traced: the fourth does (4 - 2) x 1.5 = 3 times as much,
        // so 6 x 0.378 x 0.916 = 2.0775 in all, to its health of 2; the first three, 1.0387 expected, did 0.9.
        // Zombie 17 takes four blows of which an older trace gives no count: it does not speak.
        trace += &line(25_500, "ACK @ ok status end=1.000 mods=1.000");
        trace += "x [ZWLAB] LORE armour=2 most=85 toughness=4\n";
        trace += &line(25_600, "ZARM @ 16 outfit=Generic03 def=0,0,0,0,14,14,14,0,0,0,0,20,20,20,20,0,5");
        for k in 0..4u64 {
            let counted = |t: u64, hp: f64, ht: u64| line(t, &format!("ZHIT @ 16 d=1.20 hp={hp:.4} ht={ht}"));
            trace += &(axe(26_000 + 1500 * k, false) + &counted(26_100 + 1500 * k, 2.0 - 0.3 * k as f64, k));
            if k < 3 {
                trace += &alive(26_140 + 1500 * k, 16, "ZombieHitReactionState", 1.7 - 0.3 * k as f64);
            }
        }
        trace += &died(31_900);
        for k in 0..4u64 {
            trace += &(axe(36_000 + 1500 * k, false) + &hit(36_100 + 1500 * k, 17, 1.0 - 0.2 * k as f64));
            if k < 3 {
                trace += &alive(36_140 + 1500 * k, 17, "ZombieHitReactionState", 0.8 - 0.2 * k as f64);
            }
        }
        trace += &died(41_900);
        let mut out = BTreeMap::new();
        damages(&events(&trace), &model, &arms, fresh(facts).unwrap(), &mut out);
        let near = |name: &str, want: &[f64]| {
            let mut got = out.get(name).cloned().unwrap_or_default();
            got.sort_by(f64::total_cmp);
            assert!(got.len() == want.len() && got.iter().zip(want).all(|(g, w)| (g - w).abs() < 1e-9), "{name}: {got:?}");
        };
        // What all but the last did of what they were expected to: 0.9 / 1.0387, 0.7 / 0.756.
        near("damage", &[0.9 / (3.0 * 0.378 * 0.916), 0.7 / 0.756]);
        // With their health over it they would have been dead a blow sooner, ...
        near("damageSooner", &[1.0 / 0.756, 2.0 / (3.0 * 0.378 * 0.916)]);
        // ... and under their health over all of it a blow later: so too the two killed by one.
        near("damageLater", &[1.0 / 1.134, 2.0 / (6.0 * 0.378 * 0.916), 1.0 / 0.756, 1.0 / 0.378]);
    }

    #[test]
    fn a_bite_lands_when_the_survivor_is_seen_hurt_and_the_guard_is_tallied() {
        // Zombie 7 starts a bite at 1000 that gets through (1330); the survivor, swinging at it
        // with it dead ahead, is not hurt: a guarded bite (taken to land at the 0.6 s median of
        // the other). Zombie 8 starts one at 5000, from the side (look 0.1) during a shove, and
        // the survivor is seen hurt at 5600 (by the `st:` clock alone): 0.6 s. Zombie 9's bite
        // at 9000 is cut short at 9300 by a blow: it never landed.
        let mut trace = line(900, "PSTATE @ SwipeStatePlayer default face=1,0 look=1,0 shove=false floor=false");
        trace += &line(1000, "ZSTATE @ 7 AttackState start d=0.5 hp=1 seen=1 dot=1 look=1");
        trace += &line(1330, "ZSTATE @ 7 AttackState success d=0.5 hp=1 seen=1 dot=1 look=1");
        trace += &line(1340, "ZBITE @ 7 d=0.5 look=0.98");
        trace += &line(2300, "ZSTATE @ 7 ZombieIdleState - d=0.5 hp=1 seen=1 dot=1 look=1");
        trace += &line(4900, "PSTATE @ SwipeStatePlayer - face=1,0 look=1,0 shove=true floor=false");
        trace += &line(5000, "ZSTATE @ 8 AttackState start d=0.5 hp=1 seen=1 dot=0.1 look=0.1");
        trace += &line(5330, "ZSTATE @ 8 AttackState success d=0.5 hp=1 seen=1 dot=0.1 look=0.1");
        trace += &line(5340, "ZBITE @ 8 d=0.5 look=0.1");
        trace += &line(5600, "DAMAGE hp=100.0->97.6 wounds=0->1");
        trace += &line(6300, "ZSTATE @ 8 ZombieIdleState - d=0.5 hp=1 seen=1 dot=0.1 look=0.1");
        trace += &line(9000, "ZSTATE @ 9 AttackState start d=0.5 hp=1 seen=1 dot=1 look=1");
        trace += &line(9200, "ZSTATE @ 9 AttackState success d=0.5 hp=1 seen=1 dot=1 look=1");
        trace += &line(9210, "ZBITE @ 9 d=0.5 look=1");
        trace += &line(9300, "ZSTATE @ 9 ZombieHitReactionState - d=0.5 hp=1 seen=1 dot=1 look=1");
        // Zombie 10's bite (12000, through at 12330), the survivor idle, is bumped out of its
        // attack at 12620, and the hurt is seen at 12700: it landed by 12620, 0.62 s in.
        trace += &line(11000, "PSTATE @ IdleState - face=1,0 look=1,0 shove=false floor=false");
        trace += &line(12000, "ZSTATE @ 10 AttackState start d=0.5 hp=1 seen=1 dot=0.1 look=0.1");
        trace += &line(12330, "ZSTATE @ 10 AttackState success d=0.5 hp=1 seen=1 dot=0.1 look=0.1");
        trace += &line(12340, "ZBITE @ 10 d=0.5 look=0.1");
        trace += &line(12620, "ZSTATE @ 10 BumpedState - d=0.5 hp=1 seen=1 dot=0.1 look=0.1");
        trace += &line(12700, "DAMAGE hp=90.0->88.0 wounds=1->2");
        // Zombie 11 bites during a swing turned on it: in front of the facing (0.95 as it got
        // through) but not yet of the look (0.2). It hurt: the facing alone does not guard.
        trace += &line(14900, "PSTATE @ SwipeStatePlayer default face=1,0 look=0,1 shove=false floor=false");
        trace += &line(15000, "ZSTATE @ 11 AttackState start d=0.5 hp=1 seen=1 dot=0.95 look=0.2");
        trace += &line(15330, "ZSTATE @ 11 AttackState success d=0.5 hp=1 seen=1 dot=0.95 look=0.2");
        trace += &line(15340, "ZBITE @ 11 d=0.5 look=0.2");
        trace += &line(15600, "DAMAGE hp=88.0->86.0 wounds=2->3");
        let ev = events(&trace);
        let mut out = BTreeMap::new();
        bite_lands(&ev, &mut out);
        assert_eq!(out.get("biteLand").map(|v| v.iter().map(|x| (x * 1000.0).round()).collect::<Vec<_>>()), Some(vec![600.0, 620.0, 600.0]));
        let mut tally = Guard::default();
        guard(&ev, &Sides { front: 0.7, behind: -0.5 }, 0.6, &mut tally);
        // Zombie 10's bite, with the survivor idle, landed with no guard up and hurt.
        assert_eq!((tally.swing, tally.shove, tally.turned, tally.side, tally.open), ([1, 0], [0, 0], [1, 1], [1, 1], [1, 1]));
    }

    #[test]
    fn percentiles_take_the_nearest_rank() {
        // 21 values 0.0, 0.1, ... 2.0: the 5th percentile is rank 1 (0.1), the median rank
        // 10 (1.0), the 95th rank 19 (1.9).
        let v: Vec<f64> = (0..21).map(|i| i as f64 / 10.0).collect();
        assert_eq!(percentile(&v, 0.05), 0.1);
        assert_eq!(percentile(&v, 0.5), 1.0);
        assert_eq!(percentile(&v, 0.95), 1.9);
    }
}
