-- Arrangements the arena's hunt found the brain losing (`zw-lab arena --hunt N`): the
-- scenario and the round (Arena.variant). Every ratchet run plays them all. They stay
-- open targets until a change survives one; mark it `survived = true` then, and losing
-- it again fails the arena.
return {
    { scenario = "crawler-underfoot", round = 23, survived = true },
    { scenario = "shambler-file", round = 11, survived = true },
    { scenario = "sprinter-pair", round = 19, survived = false },
    { scenario = "sprinter-pair", round = 27, survived = false },
    { scenario = "window-breach", round = 10, survived = false },
    { scenario = "window-breach", round = 11, survived = true },
    { scenario = "window-breach", round = 12, survived = false },
    { scenario = "window-breach", round = 16, survived = false },
    { scenario = "window-breach", round = 25, survived = false },
    { scenario = "window-breach", round = 28, survived = true },
}
