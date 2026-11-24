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
use std::collections::{BTreeMap, HashMap};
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
    ("recoil", "s the survivor reels after a bite or a crawler's attack"),
    ("bump", "s a bump halts the survivor when it does not end in a fall (until it moves or idles again)"),
    ("fall", "s from a bump that ends in a fall until the survivor has got up (moves or idles again)"),
    ("turn", "radians a second the survivor's look closes on a new facing during a strike, until the guard's cone covers it"),
    ("turnIdle", "the same standing idle (a floor strike turns it not at all)"),
    ("idleWait", "s from becoming idle, the look off the facing, until the body starts to turn"),
    ("idleWaitAbout", "the same when it is off by more than a turn-around's twist (the engine turns about then)"),
    ("biteLand", "s from a standing zombie's bite starting until the survivor is seen hurt by it"),
    ("turnCarry", "s from a strike pressed while the look was still turning until the look is no farther off its facing than at the press (the body carrying on its turn first)"),
    ("turnCarryAngle", "radians the look got farther off its facing meanwhile"),
    ("damage", "a killed zombie's health over the damage the engine's formula expects of all the blows that killed it (under 1, they were expected to do more than it had)"),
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
const UNCLUSTERED: &[&str] = &["idleWait", "idleWaitAbout", "turnCarry", "turnCarryAngle", "damage"];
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
    /// For each swing the trace says: whether the survivor aimed at the floor as it pressed
    /// (since run m13; none: not told).
    floors: Vec<(u64, Option<bool>)>,
    /// A blow that hit a zombie: when, which, how far off it was, its health before it.
    hits: Vec<(u64, String, f64, f64)>,
    /// A zombie's health and whether it crawls, as its state changed: when, which, the state.
    healths: Vec<(u64, String, String, f64, bool)>,
    /// The survivor's damage multipliers and its endurance, as a status line gave them.
    mods: Vec<(u64, f64, f64)>,
    /// When a crawler's attack started: when, which.
    crawls: Vec<(u64, String)>,
    /// When a zombie near the survivor died.
    deaths: Vec<u64>,
    /// When the survivor was seen hurt by a zombie.
    damage: Vec<u64>,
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
                    ev.hits.push((t, id.to_string(), d, hp));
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

/// A melee weapon's script values that decide its blow's damage (the generated `weapons.lua`).
#[derive(Clone, Copy)]
struct Weapon {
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
            Some((name.to_string(), Weapon { least: num(line, "minDamage")?, most: num(line, "maxDamage")?, range: num(line, "range")? }))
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
}

impl BlowModel {
    fn read(facts: &str) -> Result<BlowModel> {
        let hit = formula(facts, "CombatManager.getHitDamage")?;
        let reach = formula(facts, "CombatManager.getRangeDel")?;
        let combat = |key: &str| -> Result<f64> {
            let at = facts.find(&format!(" {key} = ")).with_context(|| format!("GameFacts.lua has no {key}: run `zw-lab facts`"))? + key.len() + 4;
            facts[at..].split(|c: char| !c.is_ascii_digit() && c != '.').next().and_then(|v| v.parse().ok()).with_context(|| format!("{key} in GameFacts.lua is no number"))
        };
        let (Some(split), [_, _, factor, least, close, ..]) = (hit.first(), reach.as_slice()) else {
            bail!("getHitDamage or getRangeDel in GameFacts.lua has an unexpected shape");
        };
        Ok(BlowModel {
            base: combat("BASE_WEAPON_DAMAGE_MULTIPLIER")?,
            split: *split,
            received: combat("NON_PLAYER_RECEIVED_DAMAGE_MULTIPLIER")?,
            reduction: combat("GLOBAL_MELEE_DAMAGE_REDUCTION_MULTIPLIER")?,
            factor: *factor,
            least: *least,
            close: *close,
        })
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

/// What a zombie that died had left to lose, against what the formula expects of the blows that
/// killed it (`BlowModel`): its health before the survivor's blows over the damage they were
/// together expected to do, for each zombie that died of weapon blows the formula can speak for,
/// all of them. Each hit it alone, standing, not aimed at the floor, by a survivor over `fresh`
/// endurance. A single blow rolls too widely to judge by (and the engine's critical hits and the
/// part it lands on are not in the formula), but a kill is what a plan counts on: with the least
/// of these shares the model predicts at least the blows each of these kills took (the killing
/// blow's excess counts against its share). A zombie that lived, or that died otherwise, has no
/// kill to judge by.
fn damages(ev: &Events, model: &BlowModel, weapons: &HashMap<String, Weapon>, fresh: f64, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut zombies: Vec<&str> = ev.hits.iter().map(|h| h.1.as_str()).collect();
    zombies.sort_unstable();
    zombies.dedup();
    'zombies: for id in zombies {
        let hits: Vec<_> = ev.hits.iter().filter(|h| h.1 == id).collect();
        let last = hits[hits.len() - 1].0;
        // Dead: no more of it alive in the trace, and a death before the survivor's next hit.
        let next = ev.hits.iter().map(|h| h.0).filter(|t| *t > last).min().unwrap_or(u64::MAX);
        if ev.healths.iter().any(|h| h.1 == id && h.0 >= last && h.3 > 0.0) || !ev.deaths.iter().any(|t| (last..next).contains(t)) {
            continue;
        }
        let (mut health, mut expected) = (None, 0.0);
        for (t, _, d, hp) in hits {
            // The strike it belongs to, and when the next one is pressed.
            let Some(k) = ev.strikes.iter().rposition(|s| s.0 <= *t) else { continue 'zombies };
            let (pressed, weapon, shove) = &ev.strikes[k];
            if *shove || !weapons.contains_key(weapon) {
                continue;
            }
            let ends = ev.strikes.get(k + 1).map_or(u64::MAX, |s| s.0);
            let alone = !ev.hits.iter().any(|h| (*pressed..ends).contains(&h.0) && h.1 != id);
            let standing_aim = ev.floors.iter().find(|f| (*pressed..ends).contains(&f.0)).and_then(|f| f.1) == Some(false);
            let down = ev.healths.iter().rev().find(|h| h.1 == id && h.0 <= *t).is_some_and(|h| h.4 || on_floor(&h.2));
            let status = ev.mods.iter().rev().find(|m| m.0 <= *t);
            let (true, true, false, Some((_, mods, endurance))) = (alone, standing_aim, down, status) else { continue 'zombies };
            if *endurance <= fresh {
                continue 'zombies;
            }
            health = health.or(Some(*hp));
            expected += model.blow(&weapons[weapon], *d) * mods;
        }
        if let Some(health) = health {
            out.entry("damage").or_default().push(health / expected);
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

/// Add one trace's durations to `out`.
fn durations(text: &str, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut last: HashMap<Option<String>, (u64, String)> = HashMap::new();
    // A bump under way for the survivor: when it began, and whether it turned into a fall.
    let mut bump: Option<(u64, bool)> = None;
    for (t, who, state) in changes(text) {
        if who.is_none() {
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
                    (Some(_), "ZombieHitReactionState") if RECOVERED.contains(&state.as_str()) => Some("hitReaction"),
                    (Some(_), "StaggerBackState") if RECOVERED.contains(&state.as_str()) => Some("shoveStagger"),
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

fn num(v: f64) -> String {
    let s = format!("{v:.3}");
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s.is_empty() { "0".to_string() } else { s.to_string() }
}

/// The nearest-rank percentile of sorted values.
fn percentile(sorted: &[f64], p: f64) -> f64 {
    sorted[((sorted.len() - 1) as f64 * p).round() as usize]
}

/// Sorted readings within half and twice their median, and how many fell outside.
fn cluster(sorted: &[f64]) -> (Vec<f64>, usize) {
    let median = percentile(sorted, 0.5);
    let kept: Vec<f64> = sorted.iter().copied().filter(|v| *v >= median / 2.0 && *v <= median * 2.0).collect();
    let aside = sorted.len() - kept.len();
    (kept, aside)
}

/// Below this client frame rate a run's timings are the machine's, not the engine's: a starved
/// game stretched a zombie's hit reaction to 6.8 s in run m7, at 5 frames a second.
const MIN_FPS: f64 = 15.0;

/// A run's median client frame rate while the trace is active: frames (the log's `f:`) over
/// the trace's own millisecond stamps, in 30 s windows.
fn fps(text: &str) -> Option<f64> {
    let mut pts: Vec<(u64, u64)> = Vec::new();
    for line in text.lines() {
        let Some(f) = line.find(" f:") else { continue };
        let Some(z) = line.find("[ZWLAB] ") else { continue };
        let frame = line[f + 3..].split(|c: char| !c.is_ascii_digit()).next().and_then(|v| v.parse().ok());
        let stamp = line[z + 8..].split_whitespace().nth(1).filter(|v| v.len() == 13).and_then(|v| v.parse().ok());
        if let (Some(frame), Some(stamp)) = (frame, stamp) {
            pts.push((frame, stamp));
        }
    }
    let mut rates = Vec::new();
    let mut i = 0;
    while i < pts.len() {
        let mut j = i;
        while j < pts.len() && pts[j].1.saturating_sub(pts[i].1) < 30_000 {
            j += 1;
        }
        if j < pts.len() && pts[j].1 > pts[i].1 && pts[j].0 >= pts[i].0 {
            rates.push((pts[j].0 - pts[i].0) as f64 / ((pts[j].1 - pts[i].1) as f64 / 1000.0));
        }
        i = j.max(i + 1);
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
/// by the game build of the newest one, so a run in an updated game starts the record afresh.
/// `facts` is GameFacts.lua (the sides of a bite, what a blow does); `weapon_table` is the
/// generated weapons.lua (what each weapon rolls).
fn measured(dirs: &[PathBuf], facts: &str, weapon_table: &str) -> Result<String> {
    let sides = Sides::read(facts)?;
    let (blow, arms, fresh, over) = (BlowModel::read(facts)?, weapons(weapon_table), fresh(facts)?, crawler_over(facts)?);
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
    let Some(newest) = logs.iter().filter(|l| l.1.is_some()).max_by_key(|l| l.0).and_then(|l| l.1.clone()) else {
        bail!("no traced runs (client.log naming the game build) in the evidence directories");
    };
    let mut values: BTreeMap<&'static str, Vec<f64>> = BTreeMap::new();
    let (mut runs, mut starved) = (Vec::new(), Vec::new());
    let mut traced = Vec::new();
    let mut wounded = Wounds::default();
    for (_, b, name, text) in &logs {
        if b.as_deref() == Some(newest.as_str()) {
            // A run whose game was starved of the machine is left out (and named).
            if fps(text).is_some_and(|f| f < MIN_FPS) {
                starved.push(name.clone());
                continue;
            }
            durations(text, &mut values);
            let ev = events(text);
            turns(&ev, sides.cone(), &mut values);
            idle_waits(&ev, sides.cone(), about, &mut values);
            carries(&ev, goes_on, &mut values);
            bite_lands(&ev, &mut values);
            damages(&ev, &blow, &arms, fresh, &mut values);
            crawls(&ev, over, &mut wounded, &mut values);
            traced.push(ev);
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
        let land = percentile(&cluster(&v).0, 0.5);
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
        let (kept, aside) = if UNCLUSTERED.contains(name) { (v.clone(), 0) } else { cluster(&v) };
        writeln!(
            out,
            "    {name} = {{ n = {}, aside = {aside}, min = {}, median = {}, max = {} }}, -- {about}",
            kept.len(),
            num(kept[0]),
            num(percentile(&kept, 0.5)),
            num(kept[kept.len() - 1])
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
    writeln!(out, "    build = \"{newest}\",")?;
    writeln!(out, "    runs = {{ {} }},", runs.iter().map(|r| format!("\"{r}\"")).collect::<Vec<_>>().join(", "))?;
    // Runs left out because the game ran under MIN_FPS frames a second.
    writeln!(out, "    starved = {{ {} }},", starved.iter().map(|r| format!("\"{r}\"")).collect::<Vec<_>>().join(", "))?;
    out.push_str("}\n");
    Ok(out)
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

pub fn run(given: &[PathBuf], check: bool) -> Result<()> {
    let root = crate::package::repo_root();
    let path = root.join("mod/ZedWatch/common/media/lua/client/ZedWatch/Measured.lua");
    let facts = std::fs::read_to_string(root.join("mod/ZedWatch/common/media/lua/client/ZedWatch/GameFacts.lua")).context("read GameFacts.lua")?;
    let weapons = std::fs::read_to_string(root.join("tests/arena/weapons.lua")).context("read weapons.lua")?;
    let text = measured(&evidence(&root, given)?, &facts, &weapons)?;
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
    fn reactions_that_end_in_recovery_are_measured_and_cut_ones_are_not() {
        // Zombie 7 reels 1.8 s from a blow and lunges again; zombie 8 reels 0.4 s and is
        // knocked down (cut short); a shove staggers zombie 7 for 0.69 s; the survivor reels
        // 1.5 s from a bite.
        let trace = "\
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
        durations(trace, &mut out);
        assert_eq!(out.get("hitReaction"), Some(&vec![1.8]));
        assert_eq!(out.get("shoveStagger").map(|v| (v[0] * 1000.0).round()), Some(690.0));
        assert_eq!(out.get("recoil"), Some(&vec![1.5]));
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
        durations(trace, &mut out);
        assert_eq!(out.get("bump").map(|v| (v[0] * 1000.0).round()), Some(470.0));
        assert_eq!(out.get("fall").map(|v| (v[0] * 1000.0).round()), Some(2670.0));
        assert_eq!(out.get("bump").map(Vec::len), Some(1));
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
        let (kept, aside) = cluster(&v);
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
    fn a_kill_is_judged_by_the_zombies_health_over_what_its_blows_were_expected_to_do() {
        // The formula's blow: the axe's mean roll 1.4, at weapon level 0 (x 0.3) for a first
        // target (/ 0.5), x 1.5 received x 0.15 melee reduction, 0.189, times 2 x distance over
        // its 1.2 reach: at 1.2 tiles 0.378, and 1 x 0.189 closer than 0.18 (a factor under 0.3).
        let facts = "\n        [\"CombatManager.getHitDamage\"] = { 0.5, 0.1 },\n\
                     \x20       [\"CombatManager.getRangeDel\"] = { 1, 0.5, 2, 0.3, 1, 1, 0, 1000 },\n\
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
        // Zombie 5 takes three blows, 1.134 expected of them, to its health of 1: 1 / 1.134.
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
        // Zombie 11 is shoved, and pushed bare-handed, before one blow kills it: 1 / 0.378.
        trace += &(press(16_000, "Axe true", false) + &hit(16_100, 11, 1.0) + &alive(16_140, 11, "StaggerBackState", 1.0));
        trace += &(press(17_500, "BareHands false", false) + &hit(17_600, 11, 1.0) + &alive(17_640, 11, "StaggerBackState", 1.0));
        trace += &(axe(19_000, false) + &hit(19_100, 11, 1.0) + &died(19_900));
        // Zombie 12 is killed by a tired survivor (endurance 0.75 is a level of the moodle).
        trace += &(line(20_500, "ACK @ ok status end=0.750 mods=1.000") + &axe(21_000, false) + &hit(21_100, 12, 1.0) + &died(21_900));
        // Zombie 13 by a survivor whose own multipliers double its blow: 1 / 0.756.
        trace += &(line(22_500, "ACK @ ok status end=1.000 mods=2.000") + &axe(23_000, false) + &hit(23_100, 13, 1.0) + &died(23_900));
        let mut out = BTreeMap::new();
        damages(&events(&trace), &model, &arms, fresh(facts).unwrap(), &mut out);
        let mut got = out.get("damage").cloned().unwrap_or_default();
        got.sort_by(f64::total_cmp);
        let want = [1.0 / 1.134, 1.0 / 0.756, 1.0 / 0.378];
        assert_eq!(got.len(), want.len(), "{got:?}");
        assert!(got.iter().zip(want).all(|(g, w)| (g - w).abs() < 1e-9), "{got:?}");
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
