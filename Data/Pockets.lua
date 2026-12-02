-- Questweaver - pockets: places you can only reach through one way in
-- A hilltop up a hidden path, a crag behind a ridge, a cave, a walled camp. On the map they
-- look close to everything around them; on foot you have to go in and out through their
-- entrance. The journey plans with these (it finishes what's inside before leaving, and
-- never jumps over a ridge to the next step), and the arrow leads you to the entrance first.
--
--   zone   area id (as in the quest data), x / y   middle of the pocket (map 0-100)
--   r      yards around the middle that are inside
--   doors  the way(s) in: { x, y } on the same map
--   src    where we know it from: a trail a player walked, a quest, or checked in game
--
-- Only places someone has walked or a quest makes clear. Shared trails and "Path blocked"
-- reports (/qw share) add more.

local ADDON, ns = ...
ns.Data = ns.Data or {}

ns.Data.pockets = {
    -- Durotar, Valley of Trials: the orc and troll starting valley, walled in by ridges. One way
    -- out: the road east past Ukor. Everything in here is done before leaving (area = true: a
    -- big place, quests in it aren't pulled to your first visit).
    { zone = 14, name = "Valley of Trials", area = true,
      poly = { { 38.6, 63.0 }, { 42.7, 52.0 }, { 45.1, 52.1 }, { 45.5, 54.1 }, { 47.0, 62.8 }, { 44.1, 77.2 },
               { 40.6, 75.4 }, { 39.5, 69.2 } },
      doors = { { 52.1, 68.3 } },
      src = "outline: QuestieDB spots of the valley quests, 1 unit margin; way out past Ukor (A Peon's Burden starts there); walked in game 2026-11-30" },
    { zone = 14, name = "Spirit Rock", x = 44.0, y = 76.0, r = 50, doors = { { 40.8, 74.4 } },
      src = "trail walked in game (hidden path up from the west), 2026-11-30" },
    { zone = 14, name = "Kolkar Crag", x = 46.6, y = 78.8, r = 80, doors = { { 51.4, 79.3 } },
      src = "Lost in the Shadows: Pal'juh is escorted out of the crag to 51.4, 79.3; not reachable from Spirit Rock" },
}
