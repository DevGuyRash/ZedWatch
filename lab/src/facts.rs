//! Facts ZedWatch takes from the installed game's own files instead of hard-coding them.
//!
//! For every melee weapon type the engine knows (the `Weapon` variable its animation sets
//! switch on: 2handed, 1handed, heavy, knife, spear, chainsaw), the attack's animation clip
//! and how fast it plays, the moment in the clip its blow is checked (`AttackCollisionCheck`),
//! the melee delay after it, the same for its floor attack and its missed swing, and the shove
//! made with that weapon in hand; the zombies' bites, standing and crawling, from their attack
//! animations; and the engine's combat configuration, read by running the game's own code in
//! its JVM (tools/FactsProbe.java). These go to `GameFacts.lua`, which ships with the mod: Lua
//! inside the game cannot read the animation files, and the weapon types are the engine's own,
//! so a weapon added by the game or a mod gets its type's facts. Every melee weapon's script
//! values go to the arena's `weapons.lua`, so the arena can fight with any of them.
//!
//! `zw-lab facts` writes both files; `zw-lab facts --check` fails when the committed files no
//! longer match what the installed game would produce (a game update changed a fact).

use anyhow::{Context, Result, bail};
use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// The engine's melee weapon types, as `WeaponType.getType()` names them, with the file-name
/// prefix of their animation nodes under `AnimSets/player/melee`.
const TYPES: &[(&str, &str)] = &[
    ("2handed", "2H"),
    ("1handed", "1H"),
    ("heavy", "Heavy"),
    ("knife", "Knife"),
    ("spear", "Spear"),
    ("chainsaw", "Chainsaw"),
];

/// An animation node with its parent (`x_extends`) resolved: the fields the decision code
/// needs, each from the nearest node that defines it.
#[derive(Clone, Debug, Default)]
struct Node {
    name: String,
    anim: Option<String>,
    /// `None`: the node plays at the CombatSpeed variable; `Some(x)`: at a fixed speed.
    fixed_speed: Option<Option<f64>>,
    collision: Option<f64>,
    melee_delay: Option<f64>,
    conditions: BTreeMap<String, String>,
}

/// The content of the top-level `<tag>` of `xml`, skipping nested blocks that reuse tag names.
fn top_level(xml: &str) -> String {
    let mut out = xml.to_string();
    for block in ["m_2DBlends", "m_Transitions", "m_2DBlendTri", "m_SubStateBoneWeights"] {
        loop {
            let Some(start) = out.find(&format!("<{block}")) else { break };
            let close = format!("</{block}>");
            let Some(end) = out[start..].find(&close) else { break };
            out.replace_range(start..start + end + close.len(), "");
        }
    }
    out
}

fn tag<'a>(xml: &'a str, name: &str) -> Option<&'a str> {
    let open = format!("<{name}>");
    let start = xml.find(&open)? + open.len();
    let end = xml[start..].find(&format!("</{name}>"))?;
    Some(xml[start..start + end].trim())
}

fn blocks<'a>(xml: &'a str, name: &str) -> Vec<&'a str> {
    let mut out = Vec::new();
    let mut rest = xml;
    let close = format!("</{name}>");
    while let Some(start) = rest.find(&format!("<{name}")) {
        let body = &rest[start..];
        let Some(end) = body.find(&close) else { break };
        out.push(&body[..end]);
        rest = &body[end + close.len()..];
    }
    out
}

/// Parse one animation node file, without its parent.
fn parse_node(xml: &str) -> (Node, Option<String>) {
    let extends = xml
        .find("x_extends=\"")
        .and_then(|i| xml[i + 11..].split('"').next().map(str::to_string));
    let top = top_level(xml);
    let mut node = Node { name: tag(&top, "m_Name").unwrap_or_default().to_string(), ..Default::default() };
    node.anim = tag(&top, "m_AnimName").map(str::to_string);
    node.fixed_speed = tag(&top, "m_SpeedScale").map(|v| v.parse::<f64>().ok());
    for c in blocks(&top, "m_Conditions") {
        if let (Some(n), Some(v)) = (tag(c, "m_Name"), tag(c, "m_Value")) {
            node.conditions.insert(n.to_string(), v.to_string());
        }
    }
    for e in blocks(&top, "m_Events") {
        let name = tag(e, "m_EventName").unwrap_or_default();
        let time = tag(e, "m_TimePc").and_then(|v| v.parse::<f64>().ok());
        let value = tag(e, "m_ParameterValue").unwrap_or_default();
        match name {
            "AttackCollisionCheck" => node.collision = node.collision.or(time),
            "SetMeleeDelay" => node.melee_delay = node.melee_delay.or(value.parse::<f64>().ok()),
            _ => {}
        }
    }
    (node, extends)
}

/// Load a node and resolve its parents (in the same folder).
fn load_node(path: &Path) -> Result<Node> {
    let xml = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let (mut node, extends) = parse_node(&xml);
    if let Some(parent) = extends {
        let base = load_node(&path.with_file_name(parent))?;
        node.anim = node.anim.or(base.anim);
        node.fixed_speed = node.fixed_speed.or(base.fixed_speed);
        node.collision = node.collision.or(base.collision);
        node.melee_delay = node.melee_delay.or(base.melee_delay);
        for (k, v) in base.conditions {
            node.conditions.entry(k).or_insert(v);
        }
    }
    Ok(node)
}

/// Seconds an animation clip runs at speed 1: its last key over its ticks per second.
fn clip_seconds(path: &Path) -> Result<f64> {
    let text = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let mut ticks_per_second = 4800.0;
    if let Some(i) = text.find("\nAnimTicksPerSecond") {
        let body = &text[i..];
        if let Some(open) = body.find('{') {
            let value: String = body[open + 1..].chars().take_while(|c| *c != ';').collect();
            if let Ok(v) = value.trim().parse::<f64>() {
                ticks_per_second = v;
            }
        }
    }
    let mut last = 0.0f64;
    let mut rest = text.as_str();
    while let Some(i) = rest.find("AnimationKey") {
        let body = &rest[i..];
        let Some(open) = body.find('{') else { break };
        let Some(close) = body[open..].find('}') else { break };
        // keyType; nKeys; then one "tick;count;values;;" per key.
        let inner = &body[open + 1..open + close];
        let fields: Vec<&str> = inner.split(';').map(str::trim).collect();
        if fields.len() > 2 {
            let mut k = 2;
            while k < fields.len() {
                let field = fields[k].trim_start_matches(',').trim();
                if let Ok(tick) = field.parse::<f64>() {
                    last = last.max(tick);
                    // skip "count;values;" and the empty field after ";;"
                    k += 3;
                } else {
                    k += 1;
                }
            }
        }
        rest = &body[open + close..];
    }
    if last <= 0.0 {
        bail!("no animation keys in {}", path.display());
    }
    Ok(last / ticks_per_second)
}

fn find_clip(index: &BTreeMap<String, PathBuf>, anim: &str) -> Result<f64> {
    let path = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
    clip_seconds(path)
}

fn clip_index(media: &Path) -> Result<BTreeMap<String, PathBuf>> {
    let mut index = BTreeMap::new();
    let mut stack = vec![media.join("anims_X")];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir).with_context(|| format!("read {}", dir.display()))? {
            let path = entry?.path();
            if path.is_dir() {
                stack.push(path);
            } else if path.extension().is_some_and(|e| e.eq_ignore_ascii_case("x")) {
                let stem = path.file_stem().unwrap_or_default().to_string_lossy().to_lowercase();
                index.entry(stem).or_insert(path);
            }
        }
    }
    Ok(index)
}

/// One timed animation: the clip at speed 1, how fast it plays, when its blow is checked.
struct Timing {
    clip: f64,
    speed: Option<f64>,
    hit: Option<f64>,
    delay: Option<f64>,
}

fn timing(node: &Node, index: &BTreeMap<String, PathBuf>) -> Result<Timing> {
    let anim = node.anim.as_deref().with_context(|| format!("node {} has no clip", node.name))?;
    Ok(Timing {
        clip: find_clip(index, anim)?,
        speed: node.fixed_speed.flatten(),
        hit: node.collision,
        delay: node.melee_delay,
    })
}

fn num(v: f64) -> String {
    let s = format!("{v:.4}");
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s.is_empty() || s == "-" { "0".to_string() } else { s.to_string() }
}

fn lua_timing(t: &Timing) -> String {
    let mut s = format!("clip = {}", num(t.clip));
    match t.speed {
        Some(v) => write!(s, ", speed = {}", num(v)).ok(),
        None => write!(s, ", speed = \"combat\"").ok(),
    };
    if let Some(h) = t.hit {
        write!(s, ", hit = {}", num(h)).ok();
    }
    if let Some(d) = t.delay {
        write!(s, ", delay = {}", num(d)).ok();
    }
    s
}

/// `GameFacts.lua`: the melee animation facts per weapon type, the zombies' bites, and the
/// engine's combat configuration (read by running the game's code, `probe`).
fn game_facts(media: &Path, probe: &str) -> Result<String> {
    let index = clip_index(media)?;
    let melee = media.join("AnimSets/player/melee");
    let mut out = String::new();
    out.push_str(
        "-- Generated by `zw-lab facts` from the game's animation sets and clips: do not edit.\n\
         -- Per melee weapon type (the engine's WeaponType names): the attack clip's length in\n\
         -- seconds at speed 1, how fast it plays (\"combat\": at the character's combat speed),\n\
         -- the share of the clip at which its blow is checked (AttackCollisionCheck), and the\n\
         -- melee delay after it; the same for the floor attack and the missed swing; and the\n\
         -- shove made with that weapon in hand (\"default\": bare hands and types without one).\n\
         -- Zombie bites, standing and crawling: the start, success and fail clips and their\n\
         -- speeds, when the bite lands in the success clip, and how long a zombie must have\n\
         -- seen its target before it starts one. The engine's combat configuration\n\
         -- (CombatConfigKey): each key's default as the game ships it. Bare hands' reach and\n\
         -- cone (the shove's, from its item script). The float constants the engine\n\
         -- formulas Rules mirrors load, in bytecode order (every numeric one for the rules\n\
         -- written with small literals: the bite's sides, and when a bite lands).\n\
         return {\n    attacks = {\n",
    );
    for (ty, prefix) in TYPES {
        let dir = if *ty == "1handed" || *ty == "knife" { "1handed" } else if *ty == "heavy" { "heavy" } else { "2handed" };
        let default = melee.join(dir).join(format!("{prefix}Default.xml"));
        if !default.is_file() {
            continue;
        }
        let node = load_node(&default)?;
        if node.conditions.get("Weapon").map(String::as_str) != Some(*ty) {
            bail!("{} is not the {ty} attack (Weapon={:?})", default.display(), node.conditions.get("Weapon"));
        }
        let main = timing(&node, &index)?;
        write!(out, "        [\"{ty}\"] = {{ {}", lua_timing(&main))?;
        for (suffix, key) in [("OnFloor", "floor"), ("Miss", "miss")] {
            let path = melee.join(dir).join(format!("{prefix}{suffix}.xml"));
            if path.is_file() {
                let t = timing(&load_node(&path)?, &index)?;
                write!(out, ", {key} = {{ {} }}", lua_timing(&t))?;
            }
        }
        out.push_str(" },\n");
    }
    out.push_str("    },\n    shoves = {\n");
    let shoves = media.join("AnimSets/player/shove");
    let mut names: Vec<PathBuf> = std::fs::read_dir(&shoves)?.filter_map(|e| e.ok().map(|e| e.path())).collect();
    names.sort();
    for path in names {
        if path.extension().is_none_or(|e| e != "xml") {
            continue;
        }
        let node = load_node(&path)?;
        let key = match node.conditions.get("Weapon") {
            Some(w) if !w.is_empty() => w.clone(),
            _ if node.name == "ShoveDefault" => "default".to_string(),
            _ => continue,
        };
        let Ok(t) = timing(&node, &index) else { continue };
        writeln!(out, "        [\"{key}\"] = {{ {} }},", lua_timing(&t))?;
    }
    // Zombie bites, standing and crawling: the start clip (its outcome is set at its end), the
    // success clip (the bite lands at its AttackCollisionCheck), the fail clip, and how long the
    // zombie must have seen its target before the start node plays.
    out.push_str("    },\n    bites = {\n");
    let sets = media.join("AnimSets");
    for (key, dir, start, success, fail) in [
        ("standing", "zombie/attack", "start.xml", "success.xml", "fail.xml"),
        ("crawler", "zombie-crawler/attack", "crawlerattack_start.xml", "crawlerattack_success.xml", "crawlerattack_fail.xml"),
    ] {
        let dir = sets.join(dir);
        let mut parts = Vec::new();
        for (name, file) in [("start", start), ("success", success), ("fail", fail)] {
            let node = load_node(&dir.join(file))?;
            let anim = node.anim.as_deref().with_context(|| format!("bite node {file} has no clip"))?;
            // Zombie nodes play at their own fixed speed (1 when they give none).
            let speed = match node.fixed_speed {
                None => 1.0,
                Some(Some(v)) => v,
                Some(None) => bail!("bite node {file} plays at a variable speed"),
            };
            let mut s = format!("{name} = {{ clip = {}, speed = {}", num(find_clip(&index, anim)?), num(speed));
            if let Some(h) = node.collision {
                write!(s, ", hit = {}", num(h))?;
            }
            s.push_str(" }");
            parts.push(s);
            if name == "start" {
                if let Some(seen) = node.conditions.get("targetSeenTime") {
                    parts.push(format!("seen = {seen}"));
                }
            }
        }
        writeln!(out, "        {key} = {{ {} }},", parts.join(", "))?;
    }
    out.push_str("    },\n    combat = {\n");
    let mut keys = 0;
    for line in probe.lines() {
        let mut f = line.split_whitespace();
        if f.next() != Some("config") {
            continue;
        }
        let (Some(key), Some(default)) = (f.next(), f.next().and_then(|v| v.parse::<f64>().ok())) else {
            bail!("unreadable probe line: {line}");
        };
        writeln!(out, "        {key} = {},", num(default))?;
        keys += 1;
    }
    if keys == 0 {
        bail!("the facts probe listed no combat configuration");
    }
    // Bare hands, the engine's shove: its reach and cone (BareHands' item script).
    let items = weapon_items(media)?;
    let hands = items.iter().find(|w| w.name == "BareHands").context("no BareHands item script")?;
    let value = |k: &str| hands.fields.get(k).and_then(|v| v.parse::<f64>().ok()).with_context(|| format!("BareHands has no {k}"));
    writeln!(out, "    }},\n    bareHands = {{ range = {}, angle = {}, hits = {} }},", num(value("MaxRange")?), num(value("MinAngle")?), num(value("MaxHitcount")?))?;
    out.push_str("    formulas = {\n");
    // The float constants of the engine formulas Rules mirrors, in bytecode order. Rules reads
    // them by position, so a formula whose shape changed must be re-read by hand first.
    for line in probe.lines() {
        let mut f = line.split_whitespace();
        if f.next() != Some("formula") {
            continue;
        }
        let name = f.next().with_context(|| format!("unreadable probe line: {line}"))?;
        let values: Vec<f64> = f.map(|v| v.parse::<f64>()).collect::<Result<_, _>>().with_context(|| format!("unreadable probe line: {line}"))?;
        let expected = FORMULA_SHAPES.iter().find(|(n, _)| *n == name).map(|(_, k)| *k);
        if expected != Some(values.len()) {
            bail!("{name} now loads {} constants (Rules expects {expected:?}): re-read it and update Rules before regenerating", values.len());
        }
        writeln!(out, "        [\"{name}\"] = {{ {} }},", values.iter().map(|v| num(*v)).collect::<Vec<_>>().join(", "))?;
    }
    out.push_str("    },\n    moodles = {\n");
    // Every moodle's level thresholds, from the first level to the last.
    let mut moodles = 0;
    for line in probe.lines() {
        let mut f = line.split_whitespace();
        if f.next() != Some("moodle") {
            continue;
        }
        let name = f.next().with_context(|| format!("unreadable probe line: {line}"))?;
        let values: Vec<f64> = f.map(|v| v.parse::<f64>()).collect::<Result<_, _>>().with_context(|| format!("unreadable probe line: {line}"))?;
        writeln!(out, "        {name} = {{ {} }},", values.iter().map(|v| num(*v)).collect::<Vec<_>>().join(", "))?;
        moodles += 1;
    }
    if moodles == 0 {
        bail!("the facts probe listed no moodles");
    }
    out.push_str("    },\n    fields = {\n");
    // The constants of another class an engine rule names, in the order it loads them.
    for line in probe.lines() {
        let mut f = line.split_whitespace();
        if f.next() != Some("fields") {
            continue;
        }
        let (Some(name), Some(_owner)) = (f.next(), f.next()) else { bail!("unreadable probe line: {line}") };
        let values: Vec<&str> = f.collect();
        let expected = FIELD_SHAPES.iter().find(|(n, _)| *n == name).map(|(_, k)| *k);
        if expected != Some(values.len()) {
            bail!("{name} now names {} constants (Rules expects {expected:?}): re-read it and update what reads it before regenerating", values.len());
        }
        writeln!(out, "        [\"{name}\"] = {{ {} }},", values.iter().map(|v| format!("\"{v}\"")).collect::<Vec<_>>().join(", "))?;
    }
    out.push_str("    },\n}\n");
    Ok(out)
}

/// The engine rules that name constants of another class, and how many each loads.
const FIELD_SHAPES: &[(&str, usize)] = &[("CombatManager.getDamage", 4)];

/// The engine formulas Rules mirrors and how many constants each loads: the float ones, or for
/// a rule written with small literals (testDotSideEnum, triggerPlayerReaction) every numeric one.
const FORMULA_SHAPES: &[(&str, usize)] = &[
    ("IsoGameCharacter.calculateCombatSpeed", 12),
    ("IsoZombie.getShouldAttack", 5),
    ("IsoGameCharacter.testDotSideEnum", 4),
    ("AttackState.triggerPlayerReaction", 10),
    ("IsoGameCharacter.shouldBeTurningAround", 2),
    ("CombatManager.getNearestMeleeTargetPosAndDot", 1),
    ("CombatManager.getHitDamage", 15),
    ("CombatManager.getDamage", 6),
    ("CombatManager.getRangeDel", 8),
    ("IsoGameCharacter.processHitDamage", 10),
    ("IsoPlayer.calculateCritChance", 39),
];

/// A melee weapon's script values the decision code reads from the item in game.
#[derive(Default)]
struct Weapon {
    name: String,
    fields: BTreeMap<String, String>,
}

fn parse_items(text: &str) -> Vec<Weapon> {
    let mut out = Vec::new();
    let mut current: Option<Weapon> = None;
    for raw in text.lines() {
        let line = raw.trim();
        if let Some(name) = line.strip_prefix("item ") {
            current = Some(Weapon { name: name.trim().to_string(), ..Default::default() });
        } else if line == "}" {
            if let Some(w) = current.take() {
                out.push(w);
            }
        } else if let Some(w) = current.as_mut() {
            if let Some((k, v)) = line.trim_end_matches(',').split_once('=') {
                w.fields.insert(k.trim().to_string(), v.trim().to_string());
            }
        }
    }
    out
}

/// The engine's WeaponType for a weapon's script (WeaponType.getWeaponType(HandWeapon)).
fn weapon_type(w: &Weapon) -> &'static str {
    let anim = w.fields.get("SwingAnim").map(|s| s.to_lowercase()).unwrap_or_default();
    let two = w.fields.get("TwoHandWeapon").is_some_and(|v| v.eq_ignore_ascii_case("true"));
    if anim == "stab" {
        "knife"
    } else if anim == "heavy" {
        "heavy"
    } else if anim == "throw" {
        "throwing"
    } else if two && anim == "spear" {
        "spear"
    } else if w.name == "Chainsaw" {
        "chainsaw"
    } else if two {
        "2handed"
    } else {
        "1handed"
    }
}

/// The arena's `weapons.lua`: every melee weapon in the game's item scripts.
/// Every weapon item the game's scripts define, parsed.
fn weapon_items(media: &Path) -> Result<Vec<Weapon>> {
    let mut files = Vec::new();
    let mut stack = vec![media.join("scripts")];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir)? {
            let path = entry?.path();
            if path.is_dir() {
                stack.push(path);
            } else if path.extension().is_some_and(|e| e == "txt") {
                files.push(path);
            }
        }
    }
    files.sort();
    let mut items = Vec::new();
    for file in files {
        let text = std::fs::read_to_string(&file).unwrap_or_default();
        if !text.contains("base:weapon") {
            continue;
        }
        items.extend(parse_items(&text).into_iter().filter(|w| w.fields.get("ItemType").is_some_and(|t| t == "base:weapon")));
    }
    Ok(items)
}

fn weapons(media: &Path) -> Result<String> {
    let mut list = Vec::new();
    for w in weapon_items(media)? {
        let ranged = w.fields.get("Ranged").is_some_and(|v| v.eq_ignore_ascii_case("true"));
        let damage = w.fields.get("MaxDamage").and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0);
        let ty = weapon_type(&w);
        if !ranged && damage > 0.0 && ty != "throwing" && w.fields.contains_key("MaxRange") {
            list.push((w, ty));
        }
    }
    list.sort_by(|a, b| a.0.name.cmp(&b.0.name));
    let mut out = String::from(
        "-- Generated by `zw-lab facts` from the game's item scripts: do not edit.\n\
         -- Every melee weapon, with the engine's weapon type and the script values ZedWatch reads\n\
         -- from the item in game (Sense.weaponProfile).\n\
         return {\n",
    );
    let f = |w: &Weapon, k: &str, d: &str| w.fields.get(k).cloned().unwrap_or_else(|| d.to_string());
    let n = |w: &Weapon, k: &str, d: f64| w.fields.get(k).and_then(|v| v.parse::<f64>().ok()).unwrap_or(d);
    for (w, ty) in &list {
        let categories: Vec<String> = f(w, "Categories", "")
            .split(';')
            .filter(|c| !c.is_empty())
            .map(|c| format!("\"{}\"", c.trim().trim_start_matches("base:")))
            .collect();
        writeln!(
            out,
            "    {{ name = \"{}\", type = \"{ty}\", range = {}, minRange = {}, angle = {}, hits = {}, baseSpeed = {}, \
             minDamage = {}, maxDamage = {}, twoHanded = {}, categories = {{ {} }}, knockdown = {}, pushBack = {}, \
             enduranceMod = {}, crit = {}, critMultiplier = {}, condition = {} }},",
            w.name,
            num(n(w, "MaxRange", 1.0)),
            num(n(w, "MinRange", 0.0)),
            num(n(w, "MinAngle", 1.0)),
            num(n(w, "MaxHitcount", 1.0)),
            num(n(w, "BaseSpeed", 1.0)),
            num(n(w, "MinDamage", 0.0)),
            num(n(w, "MaxDamage", 0.0)),
            f(w, "TwoHandWeapon", "false").to_lowercase() == "true",
            categories.join(", "),
            num(n(w, "KnockdownMod", 1.0)),
            num(n(w, "PushBackMod", 1.0)),
            num(n(w, "EnduranceMod", 1.0)),
            num(n(w, "CriticalChance", 0.0)),
            num(n(w, "CritDmgMultiplier", 2.0)),
            num(n(w, "ConditionMax", 10.0)),
        )?;
    }
    out.push_str("}\n");
    Ok(out)
}

/// Write (or with `check`, compare) the generated files.
/// `lab/engine-fingerprints.txt`: the probe's fingerprints of the engine code Rules values were
/// read from.
fn fingerprints(probe: &str) -> Result<String> {
    let mut out = String::from(
        "# Generated by `zw-lab facts` from the installed game's code: do not edit. A fingerprint of\n\
         # every engine method (all its overloads) or state class (.*) a Rules value was read from:\n\
         # a hash of its instructions with their constants, calls, fields and branches, not its line\n\
         # numbers. When a game update changes one, `zw-lab facts` stops and names it: re-read that\n\
         # code, update what the note names, then accept with `zw-lab facts --accept-engine`.\n",
    );
    let mut count = 0;
    for line in probe.lines() {
        let mut f = line.splitn(4, ' ');
        if f.next() != Some("fingerprint") {
            continue;
        }
        let (Some(name), Some(hash), what) = (f.next(), f.next(), f.next().unwrap_or("")) else {
            bail!("unreadable probe line: {line}");
        };
        writeln!(out, "{name} {hash}  {what}")?;
        count += 1;
    }
    if count == 0 {
        bail!("the facts probe fingerprinted no engine code");
    }
    Ok(out)
}

/// The engine code whose fingerprint differs between two fingerprint files (changed, added or
/// gone), with what depends on it.
fn changed_code(current: &str, fresh: &str) -> Vec<String> {
    let entries = |text: &str| -> BTreeMap<String, (String, String)> {
        text.lines()
            .filter(|l| !l.starts_with('#') && !l.trim().is_empty())
            .filter_map(|l| {
                let mut f = l.splitn(3, ' ');
                Some((f.next()?.to_string(), (f.next()?.to_string(), f.next().unwrap_or("").trim().to_string())))
            })
            .collect()
    };
    let (old, new) = (entries(current), entries(fresh));
    let mut out = Vec::new();
    for (name, (hash, what)) in &new {
        if old.get(name).map(|o| &o.0) != Some(hash) {
            out.push(format!("{name} ({what})"));
        }
    }
    for name in old.keys().filter(|n| !new.contains_key(*n)) {
        out.push(format!("{name} (no longer fingerprinted)"));
    }
    out
}

pub fn run(game_dir: &Path, check: bool, accept_engine: bool) -> Result<()> {
    let media = game_dir.join("media");
    let root = crate::package::repo_root();
    let probe = crate::kahlua::probe(game_dir)?;
    // Engine code a Rules value was read from: a change needs a person to re-read it first.
    let engine = root.join("lab/engine-fingerprints.txt");
    let fresh = fingerprints(&probe)?;
    let changed = changed_code(&std::fs::read_to_string(&engine).unwrap_or_default(), &fresh);
    if !changed.is_empty() && !accept_engine {
        bail!(
            "engine code Rules was read from changed in the installed game: {}. Re-read it, update what each note names, \
             then run `zw-lab facts --accept-engine`",
            changed.join("; ")
        );
    }
    let outputs = [
        (root.join("mod/ZedWatch/common/media/lua/client/ZedWatch/GameFacts.lua"), game_facts(&media, &probe)?),
        (root.join("tests/arena/weapons.lua"), weapons(&media)?),
        (engine, fresh),
    ];
    let mut stale = Vec::new();
    for (path, text) in &outputs {
        let current = std::fs::read_to_string(path).unwrap_or_default();
        if check {
            if &current != text {
                stale.push(path.display().to_string());
            }
        } else if &current != text {
            std::fs::write(path, text).with_context(|| format!("write {}", path.display()))?;
            println!("wrote {}", path.display());
        } else {
            println!("unchanged {}", path.display());
        }
    }
    if !stale.is_empty() {
        bail!("the installed game's facts differ from the committed ones (run `zw-lab facts`): {}", stale.join(", "));
    }
    if check {
        println!("game facts match the installed game");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn changed_engine_code_is_named_with_what_depends_on_it() {
        let old = "# header\nIsoZombie.getShouldAttack aaaaaaaaaaaa  bite reach\nLungeState.* bbbbbbbbbbbb  lunge range\nGone.x cccccccccccc  old\n";
        let new = "# header\nIsoZombie.getShouldAttack aaaaaaaaaaaa  bite reach\nLungeState.* dddddddddddd  lunge range\nNew.y eeeeeeeeeeee  added\n";
        assert_eq!(changed_code(old, new), vec!["LungeState.* (lunge range)", "New.y (added)", "Gone.x (no longer fingerprinted)"]);
        assert!(changed_code(new, new).is_empty());
    }
}
