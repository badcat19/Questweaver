# Questweaver

A levelling journey from 1 to 60 for **WoW: Forever**: it plans the best quests for your level, race and class and keeps up with what you actually do. It also shows every quest chain, zone by zone, finds quest rewards that are upgrades for you, and helps you play with RestedXP.

Free, GPL v3. By gr55nh0rn. Download on [CurseForge](https://www.curseforge.com/wow/addons/questweaver) or from [Releases](https://github.com/badcat19/Questweaver/releases).

**Needs [QuestieDB](https://www.curseforge.com/wow/addons/questiedb).** RestedXP Guides and TomTom are optional.

## What it does

### Your journey, from any level to 60

Press **Start my journey** (or type `/qw journey`). Questweaver picks the best place to quest for you and tells you, step by step, which quest to pick up, where to go and where to hand it in, with flights and class training on the way. A small tracker shows the step you're on and an arrow points the way.

- **It follows you.** Pick up a quest yourself, finish something early or wander off: the route fits it in.
- **Less time on boats and zeppelins.** It finishes the good quests on your side of the world before sending you across the sea.
- **Your race and class.** Class quests come from your own home town, when you can do them.
- **You decide.** Right-click a step to skip it, do it next, do it later or leave it out. Add any quest or whole chain to your journey; "Start over" on the Journey page clears it.
- **Better gear on the way.** A step whose quest gives an upgrade for you, or a bigger bag, tells you which reward to pick.
- **Weapon tips** (off unless you turn them on): a line when a quest gives a weapon much better than yours that you'd keep for levels.
- Automation (accept, hand in, take the flight) is off unless you turn it on.

### Quest chains for every zone

Each zone's chains are drawn as a diagram: what unlocks what, what you've done and what you can pick up now. Click a quest to put a map pin on its quest giver. The last quests of a chain show what they reward. Search any quest by name or ID.

### Quest rewards

**Gear for me** lists quest rewards that are better than what you wear. Pick slots and stats with the icon buttons (several at once), or browse all rewards, bags (biggest first) and the rest; "Dungeons only" shows just the dungeon quests. Weapons are compared by their damage too. Tick **Want** on the rewards you're after and **Make my journey** plans them all in one route, dungeon quests included.

### Quest chains into your journey

Click **Add to journey** on an open chain, or right-click a chain or a quest, to add one quest, the whole chain, or the quest that gives a reward you want. A whole chain stays on top of your journey until it's done; "Do it later" on one of its quests lets it go.

### Level 60

The **Endgame** page shows dungeon keys, attunements and Tier 0 / 0.5, what you've done and what's next, and can add them to your journey.

### Looks

With EllesmereUI installed, Questweaver uses its look. In Options > AddOns > Questweaver > Look you can also pick EllesmereUI Dark (near-black windows, thin gray lines) or Forever, the game's own look.

### With RestedXP *(optional)*

You choose per character: level with RestedXP or with the journey. With RestedXP, Questweaver lists the quests your guide expects but you skipped and builds a short catch-up guide, makes guides for Forever's new zones (Riverglades, Mount Hyjal), and tells you which quest items in your bags you still need.

### Quiet by default

Nothing appears on screen unless you open Questweaver, except the minimap button, the RestedXP check when a new guide loads, a welcome window once for a new character and the journey tracker while your journey is on. Chat messages, sounds and tooltip lines are off unless you turn them on.

## Install

1. Close the game and install QuestieDB (the CurseForge app does this for you).
2. Unzip Questweaver so that this file ends up at
   `World of Warcraft\_forever_\Interface\AddOns\Questweaver\Questweaver.toc`
   (the folder is called `Questweaver`, not `Questweaver\Questweaver`).
3. Start the game and check that Questweaver and QuestieDB are enabled in the AddOns list.

## Commands

| Command | What it does |
|---|---|
| `/qw` | open Questweaver |
| `/qw journey` | start your journey or show its tracker (`/qw journey off` pauses it) |
| `/qw share` | the wrong steps you reported, to post on the Discord |
| `/qw zoneguide` | RestedXP guide for the zone you're in |
| `/qw guide`, `/qw plan` | RestedXP check, full plan for the loaded guide |
| `/qw catchup`, `/qw back` | catch-up guide, back to your guide |
| `/qw bags` | quest items you still need |
| `/qw settings` | settings (also in Options > AddOns) |
| `/qw status`, `/qw selftest` | diagnostics for bug reports |

## Found a wrong step or a bug?

Click **Report** on the journey tracker where it happens, type `/qw share` and post the text in #wrong-steps on the [Questweaver Discord](https://discord.gg/v9sKvVBpJ7), or open an [issue here](https://github.com/badcat19/Questweaver/issues). Say your level, race and class. For Lua errors, BugSack and BugGrabber catch the text for you.

## Good to know

- **The journey and guides are planned by the addon, not hand-written.** The journey was tested by levelling 18 race and class combinations from 1 to 60 in a simulation with QuestieDB's data. Nobody has played it by hand from level 22 on yet, so please report odd steps.
- **The quest data is QuestieDB's**, read through its public API, so the Questie team's fixes reach you without a Questweaver update. Where Forever changed a quest and QuestieDB doesn't know yet, Questweaver learns from what quest givers actually offer.
- **RestedXP:** the RestedXP features read RestedXP's internal guide data, which isn't an official interface, so a RestedXP update can break them until Questweaver is updated. Questweaver never copies, changes or shares RestedXP's guides.
- Questweaver never deletes items. "Safe to delete" only means no quest in our data needs it.

## Support

Questweaver is free, and every feature stays free. If it saves you time and you'd like to say thanks, you can [buy me a coffee](https://buymeacoffee.com/gr55nh0rn). Thank you!

## License and credits

Questweaver is free software under the GNU GPL v3 (see `LICENSE.txt`).

The quest, NPC, object, item, zone and quest XP data comes from **QuestieDB**, the database of the [Questie](https://github.com/Questie/Questie) project. Only one small list ships with Questweaver: `Data\Hidden.lua`, the quests Questie hides because they aren't in the game. The Questie team allows reuse under the GNU GPL v3; their license notes that not every past contributor has confirmed this yet. Thanks to the Questie team and its contributors (Muehe, Logon, TheCrux/BreakBB, Drejjmit, Cheeq, TechnoHunter, Yttrium and many others) for the data, and for the advice to use QuestieDB directly.

A few quest rewards QuestieDB doesn't have yet (like the Hyjal Postal Satchel) were checked against Wowhead's WoW: Forever pages and are listed in `Rewards.lua` until QuestieDB has them.

The walking distances (`Data\Roads.lua`) were worked out from the terrain data of [Shortest Path Forever](https://github.com/cjber/shortest-path-forever) by Cillian Berragan (GPL-3.0-or-later), which is built from the game's files. Thank you!

Questweaver is not affiliated with or endorsed by the Questie project or RestedXP.

Questweaver was written by gr55nh0rn with the help of an AI assistant (Claude).
