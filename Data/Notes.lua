-- Questweaver - notes: where to look when the map isn't enough
-- The quest data only has map coordinates: no floors, no towers, no caves under your feet. When
-- something is easy to miss (an envelope up in a tower, a chest in a cellar), a short note shows
-- under the step in the journey tracker.
--
--   [questId] = { accept = "...", objectives = "...", turnin = "..." }  (any of the three)
--
-- Only from someone who found it in game. Players can send new ones on the Questweaver Discord.

local ADDON, ns = ...
ns.Data = ns.Data or {}

ns.Data.notes = {
    -- Durotar, The Admiral's Orders: starts from the Aged Envelope in Tiragarde Keep; the arrow
    -- says "here" on the ground floor, it's upstairs (found in game, 2026-11-30)
    [830] = { accept = "The Aged Envelope is up in the tower of Tiragarde Keep." },
}
