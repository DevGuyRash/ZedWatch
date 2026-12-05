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
    conditions: BTreeMap<String, String>,
    /// Its conditions and events by the id a child node overrides them by (`x_name`).
    by_id: BTreeMap<String, Entry>,
}

/// A condition or event of a node, as far as it or its parents give it: what it is about, its
/// value, and, for an event, when in the clip it comes.
#[derive(Clone, Debug, Default)]
struct Entry {
    event: bool,
    name: Option<String>,
    value: Option<String>,
    time: Option<f64>,
}

impl Node {
    /// When in the clip the node's event `name` comes, and its value.
    fn event(&self, name: &str) -> Option<&Entry> {
        self.by_id.values().find(|e| e.event && e.name.as_deref() == Some(name))
    }

    /// When its blow is checked.
    fn collision(&self) -> Option<f64> {
        self.event("AttackCollisionCheck").and_then(|e| e.time)
    }

    fn melee_delay(&self) -> Option<f64> {
        self.event("SetMeleeDelay").and_then(|e| e.value.as_deref()).and_then(|v| v.parse().ok())
    }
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
    // A block without an id of its own gets one no child can name.
    let mut unnamed = 0;
    let mut id = |block: &str| {
        block.find("x_name=\"").and_then(|i| block[i + 8..].split('"').next()).map(str::to_string).unwrap_or_else(|| {
            unnamed += 1;
            format!("~{unnamed}")
        })
    };
    let own = |v: Option<&str>| v.map(str::to_string);
    for c in blocks(&top, "m_Conditions") {
        node.by_id.insert(id(c), Entry { event: false, name: own(tag(c, "m_Name")), value: own(tag(c, "m_Value")), time: None });
    }
    for e in blocks(&top, "m_Events") {
        let time = tag(e, "m_TimePc").and_then(|v| v.parse::<f64>().ok());
        node.by_id.insert(id(e), Entry { event: true, name: own(tag(e, "m_EventName")), value: own(tag(e, "m_ParameterValue")), time });
    }
    (node, extends)
}

/// Load a node and resolve its parents (in the same folder): a condition or event of the node that
/// shares its id with one of a parent's changes only what it gives.
fn load_node(path: &Path) -> Result<Node> {
    let mut node = load_raw(path)?;
    node.conditions = node
        .by_id
        .values()
        .filter(|e| !e.event)
        .filter_map(|e| Some((e.name.clone()?, e.value.clone()?)))
        .collect();
    Ok(node)
}

fn load_raw(path: &Path) -> Result<Node> {
    let xml = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let (mut node, extends) = parse_node(&xml);
    if let Some(parent) = extends {
        let base = load_raw(&path.with_file_name(parent))?;
        node.anim = node.anim.or(base.anim);
        node.fixed_speed = node.fixed_speed.or(base.fixed_speed);
        for (id, theirs) in base.by_id {
            let mine = node.by_id.entry(id).or_insert_with(|| theirs.clone());
            mine.event = theirs.event;
            mine.name = mine.name.take().or(theirs.name);
            mine.value = mine.value.take().or(theirs.value);
            mine.time = mine.time.or(theirs.time);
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

/// How far a clip carries its character (the bone whose motion the engine takes as the
/// character's own, `Translation_Data`), from its first key to its last, in clip units.
fn root_travel(path: &Path) -> Result<f64> {
    let text = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let Some(bone) = text.find("{ Translation_Data }") else { return Ok(0.0) };
    let Some(open) = text[bone..].find("AnimationKey T").and_then(|i| text[bone + i..].find('{').map(|j| bone + i + j + 1)) else {
        return Ok(0.0);
    };
    let Some(close) = text[open..].find('}') else { return Ok(0.0) };
    // keyType; nKeys; then "tick;3;x,y,z;;" per key.
    let mut keys = text[open..open + close].split(";;").filter_map(|row| {
        let values = row.rsplit(';').next()?;
        let v: Vec<f64> = values.split(',').filter_map(|v| v.trim().parse().ok()).collect();
        (v.len() == 3).then(|| (v[0], v[1], v[2]))
    });
    let Some(first) = keys.next() else { return Ok(0.0) };
    let last = keys.last().unwrap_or(first);
    Ok(((last.0 - first.0).powi(2) + (last.1 - first.1).powi(2) + (last.2 - first.2).powi(2)).sqrt())
}

/// A transform, row vectors (as DirectX has them).
type M = [[f64; 4]; 4];
const IDENTITY: M = [[1.0, 0.0, 0.0, 0.0], [0.0, 1.0, 0.0, 0.0], [0.0, 0.0, 1.0, 0.0], [0.0, 0.0, 0.0, 1.0]];

fn mul(a: &M, b: &M) -> M {
    let mut out = [[0.0; 4]; 4];
    for (i, row) in out.iter_mut().enumerate() {
        for (j, cell) in row.iter_mut().enumerate() {
            *cell = (0..4).map(|k| a[i][k] * b[k][j]).sum();
        }
    }
    out
}

/// A clip's bones: the frame tree (each frame's name, parent and own transform), each animated bone's
/// keys by kind (R: rotation w, x, y, z; S: scale; T: place), each a tick and its values, and the
/// clip's last tick.
struct Rig {
    frames: Vec<(String, Option<usize>, M)>,
    keys: BTreeMap<String, BTreeMap<char, Vec<(f64, Vec<f64>)>>>,
    last: f64,
}

impl Rig {
    fn load(path: &Path) -> Result<Rig> {
        let text = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?.replace('\r', "");
        let anim_at = text.rfind("AnimationSet").with_context(|| format!("no animation set in {}", path.display()))?;
        let start = text.find("Frame Dummy01").with_context(|| format!("no frames in {}", path.display()))?;
        let mut frames: Vec<(String, Option<usize>, M)> = Vec::new();
        let mut open: Vec<Option<usize>> = Vec::new();
        let body = &text[start..anim_at];
        let mut i = 0;
        while i < body.len() {
            let rest = &body[i..];
            if let Some(head) = rest.strip_prefix("FrameTransformMatrix") {
                let from = head.find('{').context("a frame transform without a body")?;
                let to = head.find(";;").context("a frame transform without an end")?;
                let v: Vec<f64> = head[from + 1..to].split(',').filter_map(|x| x.trim().parse().ok()).collect();
                if let (16, Some(f)) = (v.len(), open.iter().rev().find_map(|f| *f)) {
                    for (k, x) in v.iter().enumerate() {
                        frames[f].2[k / 4][k % 4] = *x;
                    }
                }
                // Past the matrix and its closing brace.
                i += "FrameTransformMatrix".len() + to;
                i += body[i..].find('}').context("a frame transform without a closing brace")? + 1;
            } else if let Some(head) = rest.strip_prefix("Frame ") {
                let from = head.find('{').context("a frame without a body")?;
                let parent = open.iter().rev().find_map(|f| *f);
                frames.push((head[..from].trim().to_string(), parent, IDENTITY));
                open.push(Some(frames.len() - 1));
                i += "Frame ".len() + from + 1;
            } else {
                match rest.as_bytes()[0] {
                    b'{' => open.push(None),
                    b'}' => {
                        open.pop();
                    }
                    _ => {}
                }
                i += rest.chars().next().map_or(1, char::len_utf8);
            }
        }
        let mut keys: BTreeMap<String, BTreeMap<char, Vec<(f64, Vec<f64>)>>> = BTreeMap::new();
        let mut last = 0.0f64;
        for block in text[anim_at..].split("Animation {").skip(1) {
            let Some(name) = block.split('{').nth(1).and_then(|b| b.split('}').next()).map(|n| n.trim().to_string()) else { continue };
            for key in block.split("AnimationKey ").skip(1) {
                let Some(kind) = key.trim_start().chars().next() else { continue };
                let Some(inner) = key.find('{').map(|o| &key[o + 1..]) else { continue };
                let inner = &inner[..inner.find('}').unwrap_or(inner.len())];
                // nKeys; then per key "tick;count;values;;" (the key type precedes the brace).
                let mut rows = Vec::new();
                for row in inner.split(";;") {
                    let mut parts = row.rsplit(';');
                    let values: Vec<f64> = parts.next().unwrap_or("").split(',').filter_map(|v| v.trim().parse().ok()).collect();
                    let tick = parts.nth(1).and_then(|t| t.rsplit(',').next()).and_then(|t| t.trim().parse::<f64>().ok());
                    if let (Some(tick), false) = (tick, values.is_empty()) {
                        last = last.max(tick);
                        rows.push((tick, values));
                    }
                }
                keys.entry(name.clone()).or_default().insert(kind, rows);
            }
        }
        Ok(Rig { frames, keys, last })
    }

    /// A bone's keyed values at `tick`: between two keys, on the straight line between them.
    fn keyed(rows: &[(f64, Vec<f64>)], tick: f64) -> Option<Vec<f64>> {
        let after = rows.iter().position(|r| r.0 >= tick);
        match after {
            None => rows.last().map(|r| r.1.clone()),
            Some(0) => rows.first().map(|r| r.1.clone()),
            Some(k) => {
                let ((t0, v0), (t1, v1)) = (&rows[k - 1], &rows[k]);
                if v0.len() != v1.len() || t1 <= t0 {
                    return Some(v1.clone());
                }
                let f = (tick - t0) / (t1 - t0);
                // The nearer of a rotation's two signs.
                let flip = if v0.len() == 4 && v0.iter().zip(v1).map(|(a, b)| a * b).sum::<f64>() < 0.0 { -1.0 } else { 1.0 };
                Some(v0.iter().zip(v1).map(|(a, b)| a + (b * flip - a) * f).collect())
            }
        }
    }

    /// Where the bones are at `tick`, in the model's own frame (x to the side, y up, z along the
    /// body, forward being down it): the bones' transforms multiplied down the frame tree, each bone's own from the
    /// clip or the frame's.
    fn at(&self, tick: f64) -> BTreeMap<String, [f64; 3]> {
        let local = |name: &str, own: &M| -> M {
            let Some(k) = self.keys.get(name) else { return *own };
            let get = |kind: char, n: usize| k.get(&kind).and_then(|rows| Rig::keyed(rows, tick)).filter(|v| v.len() == n);
            let place = get('T', 3).map_or([own[3][0], own[3][1], own[3][2]], |v| [v[0], v[1], v[2]]);
            let scale = get('S', 3).map_or([1.0; 3], |v| [v[0], v[1], v[2]]);
            let mut m = IDENTITY;
            if let Some(q) = get('R', 4) {
                let n = q.iter().map(|x| x * x).sum::<f64>().sqrt();
                let (w, x, y, z) = (q[0] / n, q[1] / n, q[2] / n, q[3] / n);
                let r = [
                    [1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y - z * w), 2.0 * (x * z + y * w)],
                    [2.0 * (x * y + z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z - x * w)],
                    [2.0 * (x * z - y * w), 2.0 * (y * z + x * w), 1.0 - 2.0 * (x * x + y * y)],
                ];
                for a in 0..3 {
                    m[a][..3].copy_from_slice(&r[a]);
                }
            }
            for a in 0..3 {
                for cell in m[a][..3].iter_mut() {
                    *cell *= scale[a];
                }
                m[3][a] = place[a];
            }
            m
        };
        let mut world: Vec<M> = Vec::with_capacity(self.frames.len());
        let mut out = BTreeMap::new();
        for (name, parent, own) in &self.frames {
            let mine = local(name, own);
            let w = parent.map_or(mine, |p| mul(&mine, &world[p]));
            out.insert(name.clone(), [w[3][0], w[3][1], w[3][2]]);
            world.push(w);
        }
        out
    }
}

/// How many moments of a clip its lean is read at.
const LEAN_SAMPLES: usize = 48;

/// How much nearer than its own place the nearest of the three points a blow's distance is measured to
/// (CombatManager.getNearestTargetPosAndDot: the middle of its head, its pelvis, its own place) is on
/// a standing character, for one a clip unit ahead of it, at the share `share` of its clip.
fn lean_at(rig: &Rig, share: f64) -> Result<f64> {
    let bones = rig.at(rig.last * share);
    let at = |bone: &str| bones.get(bone).copied().with_context(|| format!("the clip has no {bone}"));
    let (head, nub, pelvis) = (at("Bip01_Head")?, at("Bip01_HeadNub")?, at("Bip01_Pelvis")?);
    let mid = [(head[0] + nub[0]) / 2.0, (head[2] + nub[2]) / 2.0];
    // Forward is down the z axis (the way its root carries a walking clip).
    let off = |x: f64, z: f64| (x * x + (1.0 + z).powi(2)).sqrt();
    Ok(1.0 - off(mid[0], mid[1]).min(off(pelvis[0], pelvis[2])).min(1.0))
}

/// The least and the most of that over the clip.
fn lean(path: &Path) -> Result<(f64, f64)> {
    let rig = Rig::load(path)?;
    let (mut least, mut most) = (f64::INFINITY, 0.0f64);
    for k in 0..=LEAN_SAMPLES {
        let l = lean_at(&rig, k as f64 / LEAN_SAMPLES as f64).with_context(|| path.display().to_string())?;
        least = least.min(l);
        most = most.max(l);
    }
    Ok((least, most))
}

/// The seconds between the moments a reaction's lean is given at.
const REEL_STEP: f64 = 0.1;

/// The least and the most of that over the clips of `nodes`, every REEL_STEP from their start, at their
/// nodes' speeds, as long as one of them runs.
fn reel_leans(nodes: &[PathBuf], index: &BTreeMap<String, PathBuf>) -> Result<Vec<(f64, f64)>> {
    let mut clips = Vec::new();
    for path in nodes {
        let node = load_node(path)?;
        let Some(anim) = node.anim.as_deref() else { continue };
        let clip = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
        let speed = match node.fixed_speed {
            None => 1.0,
            Some(Some(v)) => v,
            Some(None) => bail!("{} plays at a variable speed", path.display()),
        };
        clips.push((Rig::load(clip)?, clip_seconds(clip)? / speed));
    }
    let mut out = Vec::new();
    loop {
        let t = out.len() as f64 * REEL_STEP;
        let (mut least, mut most) = (f64::INFINITY, f64::NEG_INFINITY);
        for (rig, seconds) in clips.iter().filter(|(_, s)| t <= *s) {
            let l = lean_at(rig, t / seconds)?;
            least = least.min(l);
            most = most.max(l);
        }
        if most < least {
            return Ok(out);
        }
        out.push((least, most));
    }
}

/// The bones a floor blow looks for, in the engine's order (CombatManager.calculateHitData), with
/// the part each stands for.
const FLOOR_BONES: &[(&str, &str)] = &[
    ("Bip01_Head", "head"),
    ("Bip01_Spine", "body"),
    ("Bip01_L_Calf", "legs"),
    ("Bip01_R_Calf", "legs"),
    ("Bip01_L_Foot", "legs"),
    ("Bip01_R_Foot", "legs"),
];

/// How fast a node moves its character, in tiles a second: how far its clip carries it over the
/// clip's length, at the node's speed, times the animation sets' motion scale.
fn pace(node: &Node, index: &BTreeMap<String, PathBuf>, scale: f64) -> Result<f64> {
    let anim = node.anim.as_deref().with_context(|| format!("node {} has no clip", node.name))?;
    let path = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
    let speed = match node.fixed_speed {
        None => 1.0,
        Some(Some(v)) => v,
        Some(None) => bail!("node {} moves at a variable speed", node.name),
    };
    Ok(root_travel(path)? / clip_seconds(path)? * speed * scale)
}

/// Zombies' paces by walk type (the engine's own `zombieWalkType`, which Lua reads from a zombie),
/// from their movement nodes: the fastest that fits it, out of trees. Returns the paces by walk
/// type and the one of the nodes that name none.
fn paces(dir: &Path, index: &BTreeMap<String, PathBuf>, scale: f64) -> Result<(BTreeMap<String, f64>, f64)> {
    let (mut by_type, mut other) = (BTreeMap::new(), 0.0f64);
    let mut files: Vec<PathBuf> = std::fs::read_dir(dir)?.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| p.extension().is_some_and(|e| e == "xml")).collect();
    files.sort();
    for path in files {
        let node = load_node(&path)?;
        // A node of a zombie in trees, or one that only others build on.
        if node.conditions.get("intrees").is_some_and(|v| v == "true") || node.anim.is_none() {
            continue;
        }
        let v = pace(&node, index, scale)?;
        match node.conditions.get("zombieWalkType") {
            Some(ty) => {
                let best = by_type.entry(ty.clone()).or_insert(0.0f64);
                *best = best.max(v);
            }
            None => other = other.max(v),
        }
    }
    Ok((by_type, other))
}

/// How a zombie leans (`lean`) by walk type, over the movement nodes of `dir` that fit it, out of trees,
/// and over those that name none.
#[allow(clippy::type_complexity)]
fn leans(dir: &Path, index: &BTreeMap<String, PathBuf>) -> Result<(BTreeMap<String, (f64, f64)>, Option<(f64, f64)>)> {
    let (mut by_type, mut other): (BTreeMap<String, (f64, f64)>, Option<(f64, f64)>) = (BTreeMap::new(), None);
    let mut files: Vec<PathBuf> = std::fs::read_dir(dir)?.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| p.extension().is_some_and(|e| e == "xml")).collect();
    files.sort();
    let wider = |a: Option<(f64, f64)>, b: (f64, f64)| Some(a.map_or(b, |a| (a.0.min(b.0), a.1.max(b.1))));
    for path in files {
        let node = load_node(&path)?;
        let Some(anim) = node.anim.as_deref() else { continue };
        if node.conditions.get("intrees").is_some_and(|v| v == "true") {
            continue;
        }
        let clip = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
        let l = lean(clip)?;
        match node.conditions.get("zombieWalkType") {
            Some(ty) => {
                let now = wider(by_type.get(ty).copied(), l);
                by_type.extend(now.map(|v| (ty.clone(), v)));
            }
            None => other = wider(other, l),
        }
    }
    Ok((by_type, other))
}

/// When the nodes of `dirs` set whether a zombie is on the floor to `value` (SetOnFloor), in seconds from
/// their start: the least and the most. A node that does not is no part of it, or counts by its `whole` clip.
fn floor_times(dirs: &[PathBuf], index: &BTreeMap<String, PathBuf>, value: &str, whole: bool) -> Result<(f64, f64)> {
    let (mut least, mut most) = (f64::INFINITY, 0.0f64);
    for dir in dirs {
        let mut files: Vec<PathBuf> = std::fs::read_dir(dir)?.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| p.extension().is_some_and(|e| e == "xml")).collect();
        files.sort();
        for path in files {
            let node = load_node(&path)?;
            let sets = node.by_id.values().find(|e| e.event && e.name.as_deref() == Some("SetOnFloor") && e.value.as_deref() == Some(value)).and_then(|e| e.time);
            let (Some(at), Some(anim)) = (sets.or(whole.then_some(1.0)), node.anim.as_deref()) else { continue };
            let speed = match node.fixed_speed {
                None => 1.0,
                Some(Some(v)) => v,
                Some(None) => bail!("{} plays at a variable speed", path.display()),
            };
            let t = at * find_clip(index, anim)? / speed;
            least = least.min(t);
            most = most.max(t);
        }
    }
    if most <= 0.0 {
        bail!("no node sets SetOnFloor to {value} in {dirs:?}");
    }
    Ok((least, most))
}

/// How long a node plays, at its own speed (1 when it gives none).
fn seconds(node: &Node, index: &BTreeMap<String, PathBuf>) -> Result<f64> {
    let anim = node.anim.as_deref().with_context(|| format!("node {} has no clip", node.name))?;
    let speed = match node.fixed_speed {
        None => 1.0,
        Some(Some(v)) => v,
        Some(None) => bail!("node {} plays at a variable speed", node.name),
    };
    Ok(find_clip(index, anim)? / speed)
}

/// The share of a clip by which it has carried its character as far as it does (`root_travel`).
fn root_still(rig: &Rig) -> f64 {
    let at = |share: f64| rig.at(rig.last * share).get("Translation_Data").copied().unwrap_or_default();
    let last = at(1.0);
    let off = |p: [f64; 3]| ((p[0] - last[0]).powi(2) + (p[2] - last[2]).powi(2)).sqrt();
    let samples = 100;
    (0..=samples).map(|k| k as f64 / samples as f64).find(|s| off(at(*s)) < 0.01).unwrap_or(1.0)
}

/// A zombie's climb (the nodes of `dir`): how long it takes it to come over the top (`start`), and, by what
/// becomes of it (the engine's outcome), from there on: when it is done (`over`), from when till when it lies
/// on the floor (`floor`), how far it comes (`travel`, tiles) and by when (`still`), and, lunging, when its hand is
/// checked against the survivor (`check`), how far it has come by then (`reached`) and how far off its own place
/// the hand is then at least and at most (`hand`, clip units, as the poses), over the ways it may lunge.
fn climb(dir: &Path, index: &BTreeMap<String, PathBuf>, scale: f64) -> Result<String> {
    let mut files: Vec<PathBuf> = std::fs::read_dir(dir)?.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| p.extension().is_some_and(|e| e == "xml")).collect();
    files.sort();
    let mut parts = Vec::new();
    for path in files {
        let node = load_node(&path)?;
        let Some(anim) = node.anim.as_deref() else { continue };
        let condition = |end: &str| node.conditions.iter().find(|(n, _)| n.starts_with("Climb") && n.ends_with(end)).map(|(_, v)| v.as_str());
        if condition("Started") == Some("false") {
            // It goes over into the next node as that blends in, where the node says so.
            let xml = top_level(&std::fs::read_to_string(&path)?);
            let early = if tag(&xml, "m_EarlyTransitionOut") == Some("true") { tag(&xml, "m_BlendTime").and_then(|v| v.parse().ok()).unwrap_or(0.0) } else { 0.0 };
            parts.push(format!("start = {}", num(seconds(&node, index)? - early)));
            continue;
        }
        let Some(outcome) = condition("Outcome").filter(|o| ["success", "lunge", "obstacle"].contains(o)) else { continue };
        let clip = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
        let lasts = seconds(&node, index)?;
        let floor = |value: &str| node.by_id.values().find(|e| e.event && e.name.as_deref() == Some("OnFloor") && e.value.as_deref() == Some(value)).and_then(|e| e.time);
        let (Some(from), Some(to)) = (floor("true"), floor("false")) else { bail!("{} does not say when it is on the floor", path.display()) };
        let mut part = format!(
            "{outcome} = {{ over = {}, floor = {{ {}, {} }}, travel = {}, still = {}",
            num(lasts),
            num(lasts * from),
            num(lasts * to),
            num(root_travel(clip)? * scale),
            num(lasts * root_still(&Rig::load(clip)?))
        );
        if let Some(check) = node.event("CheckAttack").and_then(|e| e.time) {
            // The ways it lunges: the clips the node blends.
            let xml = std::fs::read_to_string(&path)?;
            let mut anims: Vec<String> = blocks(&xml, "m_2DBlends").iter().filter_map(|b| tag(b, "m_AnimName").map(str::to_string)).collect();
            anims.push(anim.to_string());
            let (mut least, mut most, mut reached) = (f64::INFINITY, 0.0f64, 0.0f64);
            for a in anims {
                let path = index.get(&a.to_lowercase()).with_context(|| format!("no clip {a}"))?;
                let rig = Rig::load(path)?;
                let (from, bones) = (rig.at(0.0), rig.at(rig.last * check));
                let at = |bones: &BTreeMap<String, [f64; 3]>, bone: &str| bones.get(bone).copied().with_context(|| format!("{a} has no {bone}"));
                let hand = at(&bones, "Bip01_R_Hand")?;
                let hand = (hand[0] * hand[0] + hand[2] * hand[2]).sqrt();
                (least, most) = (least.min(hand), most.max(hand));
                let (r0, r1) = (at(&from, "Translation_Data")?, at(&bones, "Translation_Data")?);
                reached = reached.max(((r1[0] - r0[0]).powi(2) + (r1[2] - r0[2]).powi(2)).sqrt() * scale);
            }
            write!(part, ", check = {}, reached = {}, hand = {{ {}, {} }}", num(lasts * check), num(reached), num(least), num(most))?;
        }
        part.push_str(" }");
        parts.push(part);
    }
    if parts.len() < 4 {
        bail!("{} has fewer than the four climbing nodes looked for: {parts:?}", dir.display());
    }
    Ok(parts.join(", "))
}

/// A movement node's 2D blend as the engine picks in it (Anim2DBlendPicker): each clip at its point, X the node's first
/// scalar (WalkInjury: how the legs are hurt, negative the left one) and Y its second (WalkSpeed), with its pace there
/// (its root's travel over its length, at the point's own speed scale and the sets' MotionScale), and the triangles the
/// node blends within, by the points' places in the list (1 on), as a Lua table.
fn limp_grid(path: &Path, index: &BTreeMap<String, PathBuf>, scale: f64) -> Result<String> {
    let xml = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let mut ids = Vec::new();
    let mut points = Vec::new();
    for body in blocks(&xml, "m_2DBlends") {
        let id = body.split("referenceID=\"").nth(1).and_then(|r| r.split('"').next()).with_context(|| format!("{}: a 2D blend without its id", path.display()))?;
        let anim = tag(body, "m_AnimName").with_context(|| format!("{}: a 2D blend without its clip", path.display()))?;
        let field = |name: &str| -> Result<f64> { tag(body, name).and_then(|v| v.parse().ok()).with_context(|| format!("{}: {anim} has no {name}", path.display())) };
        let clip = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
        let pace = root_travel(clip)? / clip_seconds(clip)? * field("m_SpeedScale")? * scale;
        ids.push(id.to_string());
        points.push(format!("{{ {}, {}, {} }}", num(field("m_XPos")?), num(field("m_YPos")?), num(pace)));
    }
    let mut tris = Vec::new();
    for body in blocks(&xml, "m_2DBlendTri") {
        let mut corner = Vec::new();
        for n in ["node1", "node2", "node3"] {
            let id = tag(body, n).with_context(|| format!("{}: a blend triangle without {n}", path.display()))?;
            let k = ids.iter().position(|i| i == id).with_context(|| format!("{}: a blend triangle names no point {id}", path.display()))?;
            corner.push((k + 1).to_string());
        }
        tris.push(format!("{{ {} }}", corner.join(", ")));
    }
    if points.is_empty() || tris.is_empty() {
        bail!("{} has no 2D blend", path.display());
    }
    Ok(format!("{{ points = {{ {} }}, tris = {{ {} }} }}", points.join(", "), tris.join(", ")))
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
        hit: node.collision(),
        delay: node.melee_delay(),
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
         -- melee delay after it; the same for the floor attack and the missed swing; of the other\n\
         -- attacks the engine may play (overhead, stab, critical ...) the one that lands latest\n\
         -- and the longest clip, where they differ; and the\n\
         -- shove made with that weapon in hand (\"default\": bare hands and types without one);\n\
         -- the stomp on a zombie on the floor; the throw, and when what is thrown leaves the hand.\n\
         -- Zombie bites, standing and crawling: the start, success and fail clips and their\n\
         -- speeds, when the bite lands in the success clip, and how long a zombie must have\n\
         -- seen its target before it starts one. How fast zombies go (tiles a second), by walk\n\
         -- type, walking at the survivor and lunging, and a crawler. How much nearer than its\n\
         -- own place a lunging zombie's head or pelvis is to one a clip unit ahead (its head\n\
         -- leans forward): the least and the most over its clip; on one reeling from a blow the\n\
         -- least over the last fifth of its reaction and the most over its last half; on one\n\
         -- that bites. Where the bones are that\n\
         -- decide which part a floor blow hits, in the engine's order, on a zombie lying on its\n\
         -- back or its front and on a crawler: the part, how far toward its head, how far to the\n\
         -- side. How a crawler reels from a blow, on its back and on its front. How a zombie\n\
         -- climbs over a fence and in through a window: the seconds until it has come over the\n\
         -- top, and from then until it is done, from when till when it lies on the floor, how\n\
         -- far it comes (tiles) and by when, and when a lunging one's hand is checked against the\n\
         -- survivor, how far it has come by then and how far off its own place the hand is; how\n\
         -- long the survivor reels from that, and one struck as it lies there until it lies\n\
         -- as one knocked down does. The engine's\n\
         -- combat configuration\n\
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
        // The other attacks the engine may play for the type (overhead, uppercut, stab, critical):
        // the one that lands latest and the longest, where they differ from the default.
        let (mut late, mut long) = (main.clip * main.hit.unwrap_or(0.0), main.clip);
        let (mut late_at, mut variants): (Option<Timing>, Vec<PathBuf>) = (None, std::fs::read_dir(melee.join(dir))?.filter_map(|e| e.ok().map(|e| e.path())).collect());
        variants.sort();
        for path in variants {
            let v = load_node(&path)?;
            let is = |k: &str, value: &str| v.conditions.iter().any(|(n, x)| n.eq_ignore_ascii_case(k) && x.eq_ignore_ascii_case(value));
            // Not a floor attack, a swing at nothing, a charge (made running), nor a stage of a jaw stab.
            if !is("Weapon", ty) || !is("AimFloorAnim", "false") || is("AttackType", "miss") || is("AttackType", "charge")
                || is("prout", "true") || is("KnifeCritStarted", "true") || is("AttackFromBehind", "true")
            {
                continue;
            }
            let t = timing(&v, &index)?;
            let lands = t.clip * t.hit.unwrap_or(0.0);
            if lands > late + 1e-6 {
                late = lands;
                late_at = Some(Timing { clip: t.clip, speed: t.speed, hit: t.hit, delay: None });
            }
            long = long.max(t.clip);
        }
        if let Some(t) = late_at {
            write!(out, ", late = {{ {} }}", lua_timing(&t))?;
        }
        if long > main.clip + 1e-6 {
            write!(out, ", long = {}", num(long))?;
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
    // The stomp (the engine's floor attack bare-handed): its clip, speed and when it lands.
    let stomp = timing(&load_node(&media.join("AnimSets/player/stomp/StompDefault.xml"))?, &index)?;
    writeln!(out, "    }},\n    stomp = {{ {} }},", lua_timing(&stomp))?;
    // The throw (any weapon of the throwing type, whatever its item): its clip, speed and when it leaves the hand.
    let throw_node = load_node(&media.join("AnimSets/player/ranged/Throw.xml"))?;
    if throw_node.conditions.get("Weapon").map(String::as_str) != Some("throwing") {
        bail!("AnimSets/player/ranged/Throw.xml is not the throwing attack (Weapon={:?})", throw_node.conditions.get("Weapon"));
    }
    writeln!(out, "    throw = {{ {} }},", lua_timing(&timing(&throw_node, &index)?))?;
    // Zombie bites, standing and crawling: the start clip (its outcome is set at its end), the
    // success clip (the bite lands at its AttackCollisionCheck), the fail clip, and how long the
    // zombie must have seen its target before the start node plays.
    out.push_str("    bites = {\n");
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
            if let Some(h) = node.collision() {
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
    // How fast zombies go, by their walk type: walking at the survivor, and lunging; a crawler's pace.
    {
        let defaults = std::fs::read_to_string(sets.join("Defaults.xml")).context("read AnimSets/Defaults.xml")?;
        let scale: f64 = tag(&defaults, "MotionScale").and_then(|v| v.parse().ok()).context("AnimSets/Defaults.xml has no MotionScale")?;
        out.push_str("    },\n    speeds = {\n");
        for (key, dir) in [("walk", "zombie/walktoward"), ("lunge", "zombie/lunge")] {
            let (by_type, other) = paces(&sets.join(dir), &index, scale)?;
            let mut parts: Vec<String> = by_type.iter().map(|(ty, v)| format!("[\"{ty}\"] = {}", num(*v))).collect();
            if other > 0.0 {
                parts.push(format!("default = {}", num(other)));
            }
            writeln!(out, "        {key} = {{ {} }},", parts.join(", "))?;
        }
        let (_, crawl) = paces(&sets.join("zombie-crawler/walktoward"), &index, scale)?;
        writeln!(out, "        crawl = {},", num(crawl))?;
    }
    // How a lunging zombie leans, by its walk type: a blow's distance is to its nearest part.
    {
        let (by_type, other) = leans(&sets.join("zombie/lunge"), &index)?;
        let mut parts: Vec<String> = by_type.iter().map(|(ty, (a, b))| format!("[\"{ty}\"] = {{ {}, {} }}", num(*a), num(*b))).collect();
        let (a, b) = other.context("no lunging node without a walk type")?;
        parts.push(format!("default = {{ {}, {} }}", num(a), num(b)));
        writeln!(out, "    }},\n    leans = {{\n        lunge = {{ {} }},", parts.join(", "))?;
        // ... and one that reels from a blow (the melee reactions, from the front), every tenth of a second
        // from its start; and one that bites.
        let pair = |v: (f64, f64)| format!("{{ {}, {} }}", num(v.0), num(v.1));
        let melee = sets.join("zombie/hitreaction/Melee");
        let hit: Vec<PathBuf> = ["HeadLeft.xml", "HeadRight.xml", "HeadTop.xml", "Uppercut.xml"].iter().map(|f| melee.join(f)).collect();
        let hit = reel_leans(&hit, &index)?;
        let row = |v: Vec<f64>| v.into_iter().map(num).collect::<Vec<_>>().join(", ");
        writeln!(
            out,
            "        hit = {{ step = {}, least = {{ {} }}, most = {{ {} }} }},",
            num(REEL_STEP),
            row(hit.iter().map(|l| l.0).collect()),
            row(hit.iter().map(|l| l.1).collect())
        )?;
        let bite = |file: &str| -> Result<(f64, f64)> {
            let anim = load_node(&sets.join("zombie/attack").join(file))?.anim.with_context(|| format!("{file} has no clip"))?;
            lean(index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?)
        };
        writeln!(out, "        bite = {{ start = {}, success = {} }},", pair(bite("start.xml")?), pair(bite("success.xml")?))?;
        // ... and one the survivor has run into.
        let bumped = |files: [&str; 2]| -> Result<(f64, f64)> {
            let (mut least, mut most) = (f64::INFINITY, 0.0f64);
            for file in files {
                let anim = load_node(&sets.join("zombie/bumped").join(file))?.anim.with_context(|| format!("{file} has no clip"))?;
                let (a, b) = lean(index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?)?;
                (least, most) = (least.min(a), most.max(b));
            }
            Ok((least, most))
        };
        writeln!(
            out,
            "        bumped = {{ front = {}, behind = {} }},",
            pair(bumped(["left.xml", "right.xml"])?),
            pair(bumped(["leftFromBehind.xml", "rightFromBehind.xml"])?)
        )?;
    }
    // Where the bones a floor blow looks for are on a zombie lying on its back or its front, and on a
    // crawler, in clip units: how far toward its head from its own place, and to the side.
    {
        out.push_str("    },\n    poses = {\n");
        for (key, node) in [
            ("back", "zombie/onground/onback.xml"),
            ("front", "zombie/onground/onfront.xml"),
            ("crawl", "zombie-crawler/walktoward/move.xml"),
        ] {
            let node = load_node(&sets.join(node))?;
            let anim = node.anim.as_deref().with_context(|| format!("the {key} pose has no clip"))?;
            let path = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
            let bones = Rig::load(path)?.at(0.0);
            let at = |bone: &str| bones.get(bone).copied().with_context(|| format!("{anim} has no {bone}"));
            let sign = at("Bip01_Head")?[2].signum();
            let mut parts = Vec::new();
            for (bone, part) in FLOOR_BONES {
                let [x, _, z] = at(bone)?;
                parts.push(format!("{{ \"{part}\", {}, {} }}", num(z * sign), num(x)));
            }
            writeln!(out, "        {key} = {{ {} }},", parts.join(", "))?;
        }
    }
    // How a crawler reels from a blow it lives through: the clip for one lying on its back and for
    // one on its front, and their speeds.
    out.push_str("    },\n    reactions = {\n");
    {
        let mut parts = Vec::new();
        for (name, file) in [("back", "hitReact_onback.xml"), ("front", "hitReact_onfront.xml")] {
            let node = load_node(&sets.join("zombie-crawler/hitreaction").join(file))?;
            let anim = node.anim.as_deref().with_context(|| format!("reaction node {file} has no clip"))?;
            let speed = match node.fixed_speed {
                None => 1.0,
                Some(Some(v)) => v,
                Some(None) => bail!("reaction node {file} plays at a variable speed"),
            };
            parts.push(format!("{name} = {{ clip = {}, speed = {} }}", num(find_clip(&index, anim)?), num(speed)));
        }
        writeln!(out, "        crawler = {{ {} }},", parts.join(", "))?;
    }
    // When a zombie knocked down counts as on the floor (its nodes' SetOnFloor; the fall's end, ZombieFallDownState's
    // exit, for a node without it), from the start of its fall (a shove's or a critical blow's), and when one
    // getting up no longer does, from the start of that: the least and the most.
    {
        let sets = sets.join("zombie");
        let melee = ["knockeddown-headLeft", "knockeddown-headRight", "knockeddown-headTop", "knockeddown-uppercut"];
        let falls: Vec<&str> = ["falldown", "staggerback-knockeddown", "staggerback-knockeddown-fromBehind"].into_iter().chain(melee).collect();
        let fall = floor_times(&falls.iter().map(|d| sets.join(d)).collect::<Vec<_>>(), &index, "true", true)?;
        let rise = floor_times(&[sets.join("getup-fromOnBack"), sets.join("getup-fromOnFront")], &index, "false", false)?;
        let pair = |v: (f64, f64)| format!("{{ {}, {} }}", num(v.0), num(v.1));
        writeln!(out, "        floor = {{ fall = {}, rise = {} }},", pair(fall), pair(rise))?;
    }
    // How long a zombie the survivor has run into reels, from the front and from behind (the shorter side).
    {
        let bumped = |files: [&str; 2]| -> Result<f64> {
            files.iter().try_fold(f64::INFINITY, |least, file| Ok(least.min(seconds(&load_node(&sets.join("zombie/bumped").join(file))?, &index)?)))
        };
        writeln!(
            out,
            "        bumped = {{ front = {}, behind = {} }},",
            num(bumped(["left.xml", "right.xml"])?),
            num(bumped(["leftFromBehind.xml", "rightFromBehind.xml"])?)
        )?;
    }
    // How a zombie climbs over a fence or in through a window, and how long the survivor reels from one's lunge.
    {
        let defaults = std::fs::read_to_string(sets.join("Defaults.xml")).context("read AnimSets/Defaults.xml")?;
        let scale: f64 = tag(&defaults, "MotionScale").and_then(|v| v.parse().ok()).context("AnimSets/Defaults.xml has no MotionScale")?;
        out.push_str("    },\n    climbs = {\n");
        for (key, dir) in [("fence", "zombie/climbfence"), ("window", "zombie/climbwindow")] {
            writeln!(out, "        {key} = {{ {} }},", climb(&sets.join(dir), &index, scale)?)?;
        }
        let stagger = |file: &str| -> Result<f64> {
            let node = load_node(&sets.join("player/bumped").join(file))?;
            seconds(&node, &index)
        };
        writeln!(out, "        stagger = {{ front = {}, behind = {} }},", num(stagger("bumpStaggerFront.xml")?), num(stagger("bumpStaggerBehind.xml")?))?;
        // A blow on one lying there (its state's way to hitreaction-gettingUp, and on to the ground).
        let struck = load_node(&sets.join("zombie/hitreaction-gettingUp/GettingUpFront.xml"))?;
        writeln!(out, "        struck = {},", num(seconds(&struck, &index)?))?;
    }
    // How long the survivor takes to climb through a window, to open one that gives at once, and to smash one (with
    // the slowest kind of weapon), by the animations it plays for each.
    {
        let player = sets.join("player");
        let node = |file: &str| load_node(&player.join(file));
        let (start, end) = (node("climbwindow/start.xml")?, node("climbwindow/end.xml")?);
        let done = end.by_id.values().find(|e| e.event && e.value.as_deref() == Some("ClimbWindowFinished=true")).and_then(|e| e.time);
        let climb = seconds(&start, &index)? + seconds(&end, &index)? * done.context("climbwindow/end.xml does not say when it is done")?;
        let open = seconds(&node("openwindow/start.xml")?, &index)? + seconds(&node("openwindow/success.xml")?, &index)?;
        let mut smash = 0.0f64;
        let mut smash_hit = f64::INFINITY;
        for entry in std::fs::read_dir(player.join("smashwindow"))? {
            let path = entry?.path();
            if path.extension().is_some_and(|e| e == "xml") {
                let clip = load_node(&path)?;
                let duration = seconds(&clip, &index)?;
                smash = smash.max(duration);
                if let Some(at) = clip.collision() {
                    smash_hit = smash_hit.min(duration * at);
                }
            }
        }
        if !smash_hit.is_finite() {
            bail!("smashwindow has no AttackCollisionCheck");
        }
        writeln!(out, "    }},\n    windows = {{ climb = {}, open = {}, smash = {}, smashHit = {} }},", num(climb), num(open), num(smash), num(smash_hit))?;
        // ... and over a low fence at a walk and on the run, and over a tall one, straight off and after a struggle.
        let over = |file: &str| -> Result<f64> {
            let clip = node(file)?;
            let over = clip.by_id.values().find(|e| e.event && e.value.as_deref() == Some("ClimbFenceFinished=true")).and_then(|e| e.time);
            Ok(seconds(&clip, &index)? * over.unwrap_or(1.0))
        };
        let walk = seconds(&node("climbfence/climbFenceStart.xml")?, &index)? + over("climbfence/climbFenceEnd.xml")?;
        let run = over("climbfence/vaultOverRun.xml")?;
        let wall = seconds(&node("climbwall/start.xml")?, &index)? + over("climbwall/success.xml")?;
        let struggle = wall + seconds(&node("climbwall/struggle.xml")?, &index)?;
        writeln!(out, "    vaults = {{ walk = {}, run = {}, wall = {}, struggle = {} }},", num(walk), num(run), num(wall), num(struggle))?;
        // How often a zombie at a door thumps it: each kind of thump (ThumpState picks one as it starts), its clip's
        // length at its speed and how many times in it its ThumpFrame event lands a blow on the door (IsoDoor.Thump).
        let mut thumps = Vec::new();
        let dir = sets.join("zombie/thump");
        let mut files: Vec<PathBuf> = std::fs::read_dir(&dir)
            .with_context(|| format!("read {}", dir.display()))?
            .filter_map(|e| e.ok().map(|e| e.path()))
            .filter(|p| p.extension().is_some_and(|e| e == "xml"))
            .collect();
        files.sort();
        for path in files {
            let clip = load_node(&path)?;
            let mut frames = clip.by_id.values().filter(|e| e.event && e.name.as_deref() == Some("ThumpFrame"))
                .map(|e| e.time.with_context(|| format!("ThumpFrame has no time in {}", path.display())))
                .collect::<Result<Vec<_>>>()?;
            if !frames.is_empty() {
                let seconds = seconds(&clip, &index)?;
                frames.sort_by(f64::total_cmp);
                let events = frames.iter().map(|t| num(t * seconds)).collect::<Vec<_>>().join(", ");
                thumps.push(format!("{} = {{ seconds = {}, hits = {}, events = {{ {} }} }}", clip.name, num(seconds), frames.len(), events));
            }
        }
        if thumps.is_empty() {
            bail!("no thump in {} lands a blow (ThumpFrame)", dir.display());
        }
        writeln!(out, "    thumps = {{ {} }},", thumps.join(", "))?;
        // How often a zombie at a car thumps its window or door (AttackVehicleState: each ThumpFrame takes the zombie's
        // strength off the window, VehicleWindow.damage), each kind of car it may stand at, as the door thumps are.
        let mut car = Vec::new();
        let dir = sets.join("zombie/attackvehicle");
        let mut files: Vec<PathBuf> = std::fs::read_dir(&dir)
            .with_context(|| format!("read {}", dir.display()))?
            .filter_map(|e| e.ok().map(|e| e.path()))
            .filter(|p| p.extension().is_some_and(|e| e == "xml"))
            .collect();
        files.sort();
        for path in files {
            let clip = load_node(&path)?;
            let hits = clip.by_id.values().filter(|e| e.event && e.name.as_deref() == Some("ThumpFrame")).count();
            // (Keyed by file: both nodes are named `thump`.)
            let stem = path.file_stem().unwrap_or_default().to_string_lossy().to_string();
            if hits > 0 {
                car.push(format!("{} = {{ seconds = {}, hits = {} }}", stem, num(seconds(&clip, &index)?), hits));
            }
        }
        if car.is_empty() {
            bail!("no thump in {} lands a blow (ThumpFrame)", dir.display());
        }
        writeln!(out, "    carThumps = {{ {} }},", car.join(", "))?;
        // Getting up, from the ground and from furniture, at its own pace and quick (PlayerGetUpState: quick when the run
        // key was pressed or the survivor panics): the shortest and the longest of each, whatever is in the hands; and
        // getting out of a car (ISExitVehicle ends when its animation sets ExitAnimationFinished).
        let span = |files: Vec<PathBuf>| -> Result<(f64, f64)> {
            let (mut least, mut most) = (f64::INFINITY, 0.0f64);
            for path in files {
                let node = load_node(&path)?;
                let t = seconds(&node, &index)?;
                least = least.min(t);
                most = most.max(t);
            }
            if most <= 0.0 {
                bail!("no get-up node found");
            }
            Ok((least, most))
        };
        let xmls = |dir: PathBuf, keep: &dyn Fn(&str) -> bool| -> Result<Vec<PathBuf>> {
            let mut found = Vec::new();
            let mut stack = vec![dir];
            while let Some(d) = stack.pop() {
                for entry in std::fs::read_dir(&d).with_context(|| format!("read {}", d.display()))? {
                    let p = entry?.path();
                    if p.is_dir() {
                        stack.push(p);
                    } else if p.extension().is_some_and(|e| e == "xml") && keep(&p.file_name().unwrap_or_default().to_string_lossy()) {
                        found.push(p);
                    }
                }
            }
            found.sort();
            Ok(found)
        };
        let getup = sets.join("player/getup");
        let ground = span(xmls(getup.clone(), &|f| f.starts_with("fromSitOnGround") && !f.starts_with("fromSitOnGroundQuick"))?)?;
        let ground_quick = span(xmls(getup.clone(), &|f| f.starts_with("fromSitOnGroundQuick"))?)?;
        let furniture = span(xmls(getup.join("fromSitOnFurniture"), &|_| true)?)?;
        let furniture_quick = span(xmls(getup.join("fromSitOnFurniture-Quick"), &|_| true)?)?;
        let pair = |p: (f64, f64)| format!("{{ {}, {} }}", num(p.0), num(p.1));
        writeln!(out, "    getUp = {{ ground = {}, groundQuick = {}, furniture = {}, furnitureQuick = {} }},",
            pair(ground), pair(ground_quick), pair(furniture), pair(furniture_quick))?;
        // (And changing seats, ISSwitchVehicleSeat: done when its animation sets SwitchSeatAnimationFinished.)
        let exit = seconds(&load_node(&sets.join("player-vehicle/exit/default.xml"))?, &index)?;
        let switch = seconds(&load_node(&sets.join("player-vehicle/switchseat/default.xml"))?, &index)?;
        writeln!(out, "    carExit = {},", num(exit))?;
        writeln!(out, "    carSwitch = {},", num(switch))?;
        // How the survivor's walk, jog and sprint go as its legs are hurt: each node's blend over WalkInjury and WalkSpeed.
        let motion: f64 = tag(&std::fs::read_to_string(sets.join("Defaults.xml")).context("read AnimSets/Defaults.xml")?, "MotionScale")
            .and_then(|v| v.parse().ok())
            .context("AnimSets/Defaults.xml has no MotionScale")?;
        writeln!(
            out,
            "    limps = {{ walk = {}, run = {}, sprint = {} }},",
            limp_grid(&player.join("movement/defaultWalk.xml"), &index, motion)?,
            limp_grid(&player.join("run/defaultRun.xml"), &index, motion)?,
            limp_grid(&player.join("sprint/defaultSprint.xml"), &index, motion)?
        )?;
        // ... and how much slower it walks and jogs among trees than on open ground: its in-trees clips' pace (their
        // speed the engine's WalkSpeedTrees, 1 for most, and a jog's 1.1 of it) over its plain ones'.
        let free = |file: &str| -> Result<f64> {
            let clip = node(file)?;
            let anim = clip.anim.as_deref().with_context(|| format!("{file} has no clip"))?;
            let path = index.get(&anim.to_lowercase()).with_context(|| format!("no clip {anim}"))?;
            Ok(root_travel(path)? / clip_seconds(path)?)
        };
        let walk_open = pace(&node("movement/defaultWalk.xml")?, &index, 1.0)?;
        let run_open = pace(&node("run/defaultRun.xml")?, &index, 1.0)?;
        writeln!(out, "    trees = {{ walk = {}, run = {} }},", num(free("movement/inTrees.xml")? / walk_open), num(free("run/inTrees.xml")? * 1.1 / run_open))?;
    }
    out.push_str("    combat = {\n");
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
    let defines = std::fs::read_to_string(media.join("lua/shared/defines.lua")).context("read endurance defines.lua")?;
    let rate = |key: &str| -> Result<f64> {
        let expr = defines.lines().filter_map(|line| line.trim().split_once('='))
            .find_map(|(name, value)| (name.trim() == key).then_some(value.split("--").next().unwrap_or("").trim().trim_end_matches(',')))
            .with_context(|| format!("defines.lua has no {key}"))?;
        let parse = |literal: &str| literal.trim().parse::<f64>().with_context(|| format!("unsupported {key} expression: {expr}"));
        if let Some((value, divisor)) = expr.split_once('/') {
            let divisor = parse(divisor)?;
            if !divisor.is_finite() || divisor <= 0.0 {
                bail!("invalid divisor for {key}: {expr}");
            }
            Ok(parse(value)? / divisor)
        } else {
            parse(expr)
        }
    };
    writeln!(out, "    endurance = {{ run = {}, sprint = {}, recover = {} }},",
        rate("RunningEnduranceReduce")?, rate("SprintingEnduranceReduce")?, rate("ImobileEnduranceIncrease")?)?;
    out.push_str("    formulas = {\n");
    write_formulas(&mut out, probe)?;
    out.push_str("    },\n    cover = {\n");
    write_cover(&mut out, probe)?;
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

fn write_formulas(out: &mut String, probe: &str) -> Result<()> {
    // The float constants of the engine formulas Rules mirrors, in bytecode order. Rules reads
    // them by position, so a formula whose shape changed must be re-read by hand first.
    let mut expected: BTreeMap<_, _> = FORMULA_SHAPES.iter().copied().collect();
    for line in probe.lines() {
        let mut f = line.split_whitespace();
        if f.next() != Some("formula") {
            continue;
        }
        let name = f.next().with_context(|| format!("unreadable probe line: {line}"))?;
        let values: Vec<f64> = f.map(|v| v.parse::<f64>()).collect::<Result<_, _>>().with_context(|| format!("unreadable probe line: {line}"))?;
        let count = expected.remove(name).with_context(|| format!("unexpected or repeated formula {name}"))?;
        if count != values.len() {
            bail!("{name} now loads {} constants (Rules expects {count}): re-read it and update Rules before regenerating", values.len());
        }
        writeln!(out, "        [\"{name}\"] = {{ {} }},", values.iter().map(|v| num(*v)).collect::<Vec<_>>().join(", "))?;
    }
    if let Some(name) = expected.keys().next() {
        bail!("the facts probe omitted formula {name}");
    }
    Ok(())
}

fn write_cover(out: &mut String, probe: &str) -> Result<()> {
    let mut sprites = BTreeMap::new();
    for line in probe.lines() {
        let mut fields = line.split_whitespace();
        if fields.next() != Some("cover") {
            continue;
        }
        let (Some(sprite), Some(percent), Some(direction), None) = (fields.next(), fields.next(), fields.next(), fields.next()) else {
            bail!("unreadable probe line: {line}");
        };
        let percent: f64 = percent.parse().with_context(|| format!("unreadable probe line: {line}"))?;
        let direction = match direction {
            "NWSE" => "all",
            "N" | "W" | "NW" | "all" => direction,
            _ => bail!("unknown cover direction: {line}"),
        };
        if !percent.is_finite() || sprites.insert(sprite, (percent, direction)).is_some() {
            bail!("invalid cover entry: {line}");
        }
    }
    if sprites.is_empty() {
        bail!("the facts probe listed no cover sprites");
    }
    for (sprite, (percent, direction)) in sprites {
        writeln!(out, "        [{sprite:?}] = {{ {}, \"{direction}\" }},", num(percent))?;
    }
    Ok(())
}

/// The engine rules that name constants of another class, and how many each loads.
const FIELD_SHAPES: &[(&str, usize)] = &[("CombatManager.getDamage", 4), ("IsoMovingObject.separate", 6), ("NetworkZombieManager.canSpotted", 5)];

/// The engine formulas Rules mirrors and how many constants each loads: the float ones, or for
/// a rule written with small literals (testDotSideEnum, triggerPlayerReaction) every numeric one.
const FORMULA_SHAPES: &[(&str, usize)] = &[
    ("CombatManager.attackCollisionCheck", 99),
    ("IsoWindow.WeaponHit", 10),
    ("WorldSoundManager.getBiggestSoundZomb", 11),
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
    ("IsoZombie.resetForReuse", 11),
    ("IsoGameCharacter.Hit", 15),
    ("CombatManager.calculateHitData", 7),
    ("CombatManager.DoSwingCollisionBoneCheck", 9),
    ("CombatManager.calculateTotalDefense", 1),
    ("CombatManager.calculateAttackVars", 3),
    ("IsoGameCharacter.isMeleeAttackRange", 3),
    ("BodyDamage.AddRandomDamageFromZombie", 150),
    ("IsoGameCharacter.getSurroundingAttackingZombies", 1),
    ("ZombieOnGroundState.startReanimateTimer", 2),
    ("ZombieOnGroundState.isCharacterStandingOnOther", 4),
    ("ZombieOnGroundState.DoCollisionBoneCheck", 4),
    ("IsoZombie.bLunge", 2),
    ("Model.vectorToWorldCoords", 3),
    ("CombatManager.pressedAttack", 6),
    ("CombatManager.processWeaponEndurance", 5),
    ("Core.getIgnoreProneZombieRange", 6),
    ("CombatManager.calculateHitInfoList", 13),
    ("GameTime.getThirtyFPSMultiplier", 1),
    ("IsoGameCharacter.attackFromWindowsLunge", 20),
    ("IsoZombie.shouldDoFenceLunge", 8),
    ("IsoZombie.isVehicleBetween", 2),
    ("NetworkZombieManager.canSpotted", 1),
    ("IsoZombie.spottedNew", 99),
    ("IsoGameCharacter.getSneakSpotMod", 12),
    ("IsoZombie.updateVisionRadius", 6),
    ("IsoZombie.getVisionRadiusAdjusted", 4),
    ("IsoPlayer.DoFootstepSound", 14),
    ("IsoGameCharacter.DoFootstepSound", 12),
    ("IsoPlayer.updateEndurance", 40),
    ("IsoGameCharacter.calculateBaseSpeed", 11),
    ("IsoGameCharacter.calculateWalkSpeed", 12),
    ("IsoGameCharacter.getPacingMod", 11),
    ("IsoGameCharacter.getRecoveryMod", 22),
    ("IsoGameCharacter.getHyperthermiaMod", 4),
    ("IsoGameCharacter.canSprint", 7),
    ("IsoGameCharacter.isRunning", 2),
    ("IsoGridSquare.getApparentZ", 11),
    ("PerformanceSettings.getLockFPS", 1),
    ("IsoDoor.initialHealth", 1),
    ("IsoMovingObject.lambda$getSurroundingThumpers$0", 1),
    ("IsoMovingObject.separate", 48),
    ("IsoMovingObject.<init>", 2),
    ("IsoZombie.<init>", 14),
    ("IsoTrap.explosion", 12),
    ("IsoTrap.drawCircleExplosion", 16),
    ("IsoPhysicsObject.update", 14),
    ("IsoGameCharacter.Throw", 6),
    ("IsoMolotovCocktail.<init>", 8),
    ("FallingConstants.<clinit>", 6),
    ("FallingConstants.getIsoImpactSpeedFromHeight", 2),
    ("IsoGameCharacter.handleLandingImpact", 76),
    ("IsoGameCharacter.ReduceHealthWhenBurning", 3),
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
             enduranceMod = {}, crit = {}, critMultiplier = {}, condition = {}, length = {}, weight = {} }},",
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
            // The item script's own defaults (Item's constructor).
            num(n(w, "WeaponLength", 0.4)),
            num(n(w, "Weight", 1.0)),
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

    /// A clip of a pelvis and a head with its nub, all children of the root: standing up straight at its start,
    /// and by tick 100 leaning 0.3 forward (down the z axis) at the head, which is a head-length long.
    fn leaning_clip() -> PathBuf {
        let matrix = |x: f64, y: f64, z: f64| format!("FrameTransformMatrix {{ 1,0,0,0,0,1,0,0,0,0,1,0,{x},{y},{z},1;; }}");
        let frames = format!(
            "Frame Dummy01 {{ {} Frame Bip01_Pelvis {{ {} }} Frame Bip01_Head {{ {} Frame Bip01_HeadNub {{ {} }} }} }}",
            matrix(0.0, 0.0, 0.0),
            matrix(0.0, 0.5, 0.0),
            matrix(0.0, 0.9, 0.0),
            matrix(0.0, 0.1, 0.0)
        );
        let keys = "AnimationSet Lean { Animation { { Bip01_Head } AnimationKey T { 2; 2; 0;3;0.0,0.9,0.0;;, 100;3;0.0,0.9,-0.3;;; } } }";
        let path = std::env::temp_dir().join(format!("zw-lean-{}.x", std::process::id()));
        std::fs::write(&path, format!("{frames} {keys}")).unwrap();
        path
    }

    #[test]
    fn a_zombie_leans_as_far_as_its_head_is_nearer_than_its_place() {
        let path = leaning_clip();
        let rig = Rig::load(&path).unwrap();
        let (middle, (least, most), half) = (rig.at(50.0), lean(&path).unwrap(), lean_at(&rig, 0.5).unwrap());
        std::fs::remove_file(&path).unwrap();
        // Half way the head is half way forward; the nub moves with it.
        assert!((middle["Bip01_Head"][2] + 0.15).abs() < 1e-9 && (middle["Bip01_HeadNub"][2] + 0.15).abs() < 1e-9);
        assert!((middle["Bip01_HeadNub"][1] - 1.0).abs() < 1e-9);
        // Upright it is no nearer than its place; at the end, 0.3.
        assert!(least.abs() < 1e-9 && (most - 0.3).abs() < 1e-9, "{least} {most}");
        // Half way, half of it.
        assert!((half - 0.15).abs() < 1e-9, "{half}");
    }

    #[test]
    fn a_missing_spotting_formula_stops_generation() {
        let probe: String = FORMULA_SHAPES.iter().filter(|(name, _)| *name != "IsoZombie.spottedNew")
            .map(|(name, size)| format!("formula {name}{}\n", " 0".repeat(*size))).collect();
        assert_eq!(write_formulas(&mut String::new(), &probe).unwrap_err().to_string(), "the facts probe omitted formula IsoZombie.spottedNew");
    }

    #[test]
    fn cover_lists_each_sprite_in_order_with_its_percentage_and_direction() {
        let mut out = String::new();
        write_cover(&mut out, "cover trashcontainers_01_08 100.0 NWSE\ncover a_sprite 45.5 NW").unwrap();
        assert_eq!(out, "        [\"a_sprite\"] = { 45.5, \"NW\" },\n        [\"trashcontainers_01_08\"] = { 100, \"all\" },\n");
    }

    #[test]
    fn cover_requires_nonempty_complete_entries() {
        for probe in ["formula IsoZombie.spottedNew 1", "cover sprite 100", "cover sprite N", "cover sprite 100 N\ncover sprite 10 W"] {
            assert!(write_cover(&mut String::new(), probe).is_err(), "{probe}");
        }
    }

    #[test]
    fn changed_engine_code_is_named_with_what_depends_on_it() {
        let old = "# header\nIsoZombie.getShouldAttack aaaaaaaaaaaa  bite reach\nLungeState.* bbbbbbbbbbbb  lunge range\nGone.x cccccccccccc  old\n";
        let new = "# header\nIsoZombie.getShouldAttack aaaaaaaaaaaa  bite reach\nLungeState.* dddddddddddd  lunge range\nNew.y eeeeeeeeeeee  added\n";
        assert_eq!(changed_code(old, new), vec!["LungeState.* (lunge range)", "New.y (added)", "Gone.x (no longer fingerprinted)"]);
        assert!(changed_code(new, new).is_empty());
    }
}
