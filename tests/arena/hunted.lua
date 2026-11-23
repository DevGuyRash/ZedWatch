-- Arrangements the arena's hunt found the brain losing (`zw-lab arena --hunt N`): the
-- scenario and the round (Arena.variant). Every ratchet run plays them all. They stay
-- open targets until a change survives one; mark it `survived = false` then, and losing
-- it again fails the arena.
return {
    { scenario = "crawler-underfoot", round = 23, survived = false },
    { scenario = "shambler-file", round = 11, survived = false },
    { scenario = "window-breach", round = 11, survived = false },
    { scenario = "window-breach", round = 12, survived = false },
    { scenario = "window-breach", round = 28, survived = false },
}
