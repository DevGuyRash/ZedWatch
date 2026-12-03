-- ZedWatch settings: the single place every user-facing option is declared (Build 42
-- ModOptions, shown under Options > Mods > ZedWatch). Other modules read `Options.values()`.

require "PZAPI/ModOptions"
local Trigger = require "ZedWatch/Trigger"
local Combat = require "ZedWatch/Combat"

local Options = {}

local settings = PZAPI.ModOptions:getOptions("ZedWatch")
if not settings then
    settings = PZAPI.ModOptions:create("ZedWatch", "ZedWatch")
end

local function get(id) return settings:getOption(id) end

local function tick(id, label, default, help)
    return get(id) or settings:addTickBox(id, label, default, help)
end

local function slider(id, label, lo, hi, step, default, help)
    return get(id) or settings:addSlider(id, label, lo, hi, step, default, help)
end

if not get("toggleKey") then
    settings:addDescription("ZedWatch keeps you alive around zombies. It steps in automatically when you are stuck in a stationary task, asleep or away, and you can switch it on yourself with the key below. It keeps control until you take it back on purpose: press the key again, or hold a movement key.")
end

local toggleKey = get("toggleKey") or settings:addKeyBind("toggleKey", "Take control / give control back",
    Keyboard.KEY_INSERT, "Press once to let ZedWatch take over right now. Press again to take control back.")

-- The options screen shows no help for combo boxes or sliders: what a player needs to know
-- about them goes in a description line or the label itself. No % in any text (the game's
-- translator takes it for a format placeholder and the options panel fails to build).
local auto = get("autoLevel")
if not auto then
    settings:addDescription("Automatic takeover: Never (only the key above), Asleep or away, Busy/sitting/idle (default: also when you stand still or sit while zombies close in), or Any danger (even while you walk around). It never takes over while you drive.")
    auto = settings:addComboBox("autoLevel", "Automatic takeover",
        "When ZedWatch may take control without being asked. It never takes over while you drive.")
    for _, label in ipairs(Trigger.LEVELS) do auto:addItem(label, label == Trigger.LEVELS[3]) end
end

local combat = get("combatLevel")
if not combat then
    settings:addDescription("Fight back: Never (it still shoves off a zombie about to bite), Only when cornered, Winnable fights (default: one zombie at a time, never when a second could reach you mid-swing; deals with a lone zombie close by), or Clear the area (also seeks out lone zombies nearby).")
    combat = settings:addComboBox("combatLevel", "Fight back",
        "When ZedWatch may fight instead of only running. It swings, shoves and stomps only when no other zombie can reach you before the move is done, and runs when a fight cannot be won.")
    for _, label in ipairs(Combat.LEVELS) do combat:addItem(label, label == Combat.LEVELS[3]) end
end
local rest = tick("rest", "Sit down to recover endurance when safe", true,
    "With nothing close, ZedWatch sits on the ground to recover endurance faster, and stands up as soon as anything approaches.")
local decisionLog = tick("decisionLog", "Write a decision log", true,
    "Writes what ZedWatch sees and decides to Zomboid/Lua/ZedWatch/decisions.log: what each zombie is doing (idle, chasing, searching, coming to a noise), every plan with the options it weighed and why it chose, the weapon it equipped and why, and when it rests or gets up.")
local swapWeapons = tick("swapWeapons", "Switch to a better or unbroken weapon", true,
    "When it is safe, ZedWatch switches to the melee weapon you would fight best with, from your hotbar, inventory, bags (and bags in them), or the floor and containers next to you. Bare hands count too: it keeps them, or what you hold, when nothing does better. A gun in your hands counts as empty hands.")

local salvage = tick("salvage", "Go back for a broken weapon's parts", true,
    "When a weapon breaks while ZedWatch is fighting and its head, blade or other parts fall to the ground, ZedWatch goes back for them once nothing is after you and the walk there is safe, if you have room for them.")
local markDrops = tick("markDrops", "Mark where a broken weapon's parts fell", true,
    "Shows a ring on the ground where a broken weapon's head, blade or other parts fell, until they are picked up or you leave the area.")
local dropBroken = tick("dropBroken", "Drop the handle a broken weapon leaves", false,
    "When a weapon breaks while ZedWatch is fighting and leaves its handle, ZedWatch drops the handle on the floor once it is safe. Off: the handle stays in your inventory.")

local holdRelease = slider("holdRelease", "Hold movement to take control back (seconds, 0 = key only)", 0, 5, 0.25, 1.5,
    "Holding a movement key this long gives control back. Brief or accidental key presses are ignored. 0 disables taking control back by moving; use the key instead.")
local aimRelease = tick("aimRelease", "Aiming gives control back", true,
    "Holding the aim button for a moment hands control back so you can fight.")
local fightTakeover = tick("fightTakeover", "Pull me out when overwhelmed in a fight", false,
    "While you fight, ZedWatch only warns. With this on, it takes over if you are nearly surrounded and exhausted or swarmed.")
local assist = tick("assist", "Threat warnings while you play", true,
    "Show where pursuers are, what is behind you and the safest direction, without taking control.")
local hud = tick("hud", "Show the ZedWatch status line", true, "A short status line at the top of the screen.")
local threatRing = tick("threatRing", "Show where zombies are around you", true,
    "Arrows around your character point at the zombies near you, on screen or not: red attacking, orange chasing, yellow searching for you, violet coming to a noise you made, faint grey not yet aware of you but near enough to see you. Bigger means it could reach you sooner; a number counts how many are that way. Shown with the status line.")
local allowSprint = tick("allowSprint", "Allow sprinting", true,
    "ZedWatch sprints only when walking or jogging cannot keep a safe gap.")
local minSprint = slider("minSprintEndurance", "Endurance reserve before sprinting (percent; below it, only to escape)", 0, 80, 5, 25,
    "Below this, ZedWatch sprints only when jogging would let a zombie reach you within two seconds.")
local allowSneak = tick("allowSneak", "Sneak when unseen", true,
    "Sneak past zombies that have not noticed you, when no pursuer is close enough for the slower pace to matter.")
local closeDoors = tick("closeDoors", "Close and lock doors behind me", true,
    "Close doors between you and pursuers, and lock them from inside when hiding in a building.")
local climb = tick("climb", "Use sheet ropes and ladders", true,
    "Climb a sheet rope or ladder out of reach (zombies cannot follow), or down one to get away, when the climb is fast enough and the fall risk low. Upstairs with enough sheet rope or rope, it ties its own escape rope to a window; windows with nothing to tie to also need a hammer and nails.")
local throw = tick("throw", "Throw explosives I carry", true,
    "Throw a pipe bomb, or another explosive you carry that goes off by itself, where the zombies after you will be when it goes off. It throws only when that removes more of them than fighting or getting away would, never where the blast could reach you, and only as Fight back allows. Fire burns a zombie too slowly to stop it, so a molotov is almost never worth a throw; smoke bombs and noise makers are never thrown.")
local windows = tick("windows", "Use windows as exits", true,
    "Open, or if necessary break, a window to escape. Broken glass is cleared first when there is time.")
local glassEmergency = tick("glassEmergency", "Climb through broken glass in emergencies", true,
    "When a zombie is about to reach you, climb through a broken window without clearing the glass (risk of cuts).")
local organize = tick("organize", "Move loose items into my bags when over-encumbered", true,
    "When it is safe, move items you are not holding or wearing into worn bags to reduce encumbrance.")
local afk = slider("afkSeconds", "Count me as away after (seconds without input)", 15, 600, 15, 60,
    "After this long without keyboard or mouse input you count as away from the keyboard.")

local function num(option, default)
    return tonumber(option:getValue()) or default
end

-- Values set by code (other mods, the test lab) take precedence over the menu.
Options.overrides = {}

function Options.values()
    -- The combo box stores a 1-based index; anything else in a saved file (0, 5, 2.5) is
    -- corrupt and falls back to the default instead of silently changing takeover behaviour.
    local level = 2
    local selected = auto:getValue()
    if type(selected) == "number" and selected == math.floor(selected) and selected >= 1 and selected <= #Trigger.LEVELS then
        level = selected - 1
    elseif auto.setValue then
        auto:setValue(3)
    end
    local combatLevel = 2
    local cv = combat:getValue()
    if type(cv) == "number" and cv == math.floor(cv) and cv >= 1 and cv <= #Combat.LEVELS then
        combatLevel = cv - 1
    elseif combat.setValue then
        combat:setValue(3)
    end
    Options._values = {
        combatLevel = combatLevel,
        rest = rest:getValue() == true,
        swapWeapons = swapWeapons:getValue() == true,
        salvage = salvage:getValue() == true,
        markDrops = markDrops:getValue() == true,
        dropBroken = dropBroken:getValue() == true,
        autoLevel = math.max(0, math.min(3, level)),
        holdRelease = num(holdRelease, 1.5),
        aimRelease = aimRelease:getValue() == true,
        fightTakeover = fightTakeover:getValue() == true,
        assist = assist:getValue() == true,
        hud = hud:getValue() == true,
        threatRing = threatRing:getValue() == true,
        allowSprint = allowSprint:getValue() == true,
        minSprintEndurance = num(minSprint, 25) / 100,
        allowSneak = allowSneak:getValue() == true,
        closeDoors = closeDoors:getValue() == true,
        windows = windows:getValue() == true,
        climb = climb:getValue() == true,
        throw = throw:getValue() == true,
        glassEmergency = glassEmergency:getValue() == true,
        organize = organize:getValue() == true,
        afkSeconds = num(afk, 60),
        reclaimCooldown = 20,
        decisionLog = decisionLog:getValue() == true,
        debug = false,
    }
    local values = Options._values
    for k, v in pairs(Options.overrides) do values[k] = v end
    return values
end

function Options.toggleKey()
    return toggleKey:getValue()
end

return Options
