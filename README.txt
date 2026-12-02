Questweaver 4.2.0 - World of Warcraft: Forever
by gr55nh0rn
================================================================

What it does
- Quest chains for every zone, drawn as a diagram, with your progress and where to pick up
  the next step (Map button sets a map pin on the quest giver).
- Quest search: type part of a quest name or its ID to see whether you've done it, and open
  its chain.
- RestedXP zone guides: the "RestedXP zone guide" button on a zone (or /qw zoneguide in the zone
  you're in) loads a RestedXP guide with every quest in that zone you can still do, in a short
  route. Made for zones RestedXP doesn't cover well, like Riverglades and Mount Hyjal.
- RestedXP guide check: opens by itself when you load a new guide (or RestedXP moves on to the
  next one) and that guide has quests you can't do; any time later, open Questweaver and click
  the RestedXP button. It lists the quests in your loaded guide you can't do yet (because you
  skipped earlier quests, e.g. replaced a part with dungeons) or never picked up.
- "Load catch-up guide": builds a RestedXP guide that does those earlier quests first
  (accept / kill / turn in, flights and travel steps), then sends you back to your zone guide.
- Quest rewards (gift box in the window's icon rail): which quests give bags, weapons and
  armor, filtered by type and what your class can use. The Guide button loads a RestedXP guide
  for that quest and everything you need before it.
- "Your bags" (/qw bags): for every quest item in your bags, whether you can delete it or still
  need it - and for which quest and which RestedXP guide. It reads ahead through the guides
  that follow your current one, so it also works when you skipped zones.
- Learns from quest givers: if an NPC doesn't offer a quest the data says they should, the
  quest is marked "not offered" until you level up.

Requirements
- QuestieDB - required. It's the Questie project's quest database, a separate addon; you don't
  need Questie itself. Questweaver reads all its quest data from it, so fixes the Questie team
  ships reach you without a Questweaver update.
- RestedXP Guides - optional, needed for the guide features.
- TomTom - optional, adds an arrow when you click Map.

Install
1. Close the game.
2. Install QuestieDB (the CurseForge app does this for you).
3. Unzip Questweaver so that this file ends up at:
   World of Warcraft\_forever_\Interface\AddOns\Questweaver\Questweaver.toc
   (The folder must be called "Questweaver", not "Questweaver\Questweaver".)
4. Start the game and make sure "Questweaver" and "QuestieDB" are enabled in the AddOns list.

Use
/qw            quest chains window (search box at the top left)
/qw zoneguide  RestedXP guide for the zone you're in (also: button on each zone in the window)
/qw guide      RestedXP check (also: RestedXP button in the window, right-click minimap button)
/qw plan       full plan for the loaded guide
/qw catchup    load the catch-up guide       /qw back   back to your RestedXP guide
/qw settings   settings (also Options > AddOns > Questweaver, or Ctrl-click minimap button)
/qw bags       which quest items in your bags you still need
/qw status     diagnostics - send a screenshot of the chat output when something doesn't work
/qw selftest   tests everything and saves the results - then /reload

Apart from its minimap button (you can hide it) and the RestedXP check when a new guide loads
(you can turn that off), Questweaver never puts anything on your screen by itself. Chat
messages, sounds and mob tooltip lines are off unless you turn them on in /qw settings.

Good to know
- Zone guides are generated from QuestieDB's data (quest givers, objectives, chains, levels and
  quest XP measured from players), not written or played by a person. The route goes to the
  nearest thing you can do next and is then shortened; quests that cost a long detour for
  little XP are left out and listed in chat. It can't know which quests are annoying, elite or
  crowded. Distances are straight lines, so it doesn't know about mountains or water in the way.
  Where you may not have the level for the next quest yet, a "reach level" step is added;
  RestedXP skips it if you're already there.
- The quest data is QuestieDB's. Where Forever's servers changed a quest and QuestieDB doesn't
  know yet, the data can be wrong; Questweaver then learns from what quest givers actually
  offer, but it can't know about changes it hasn't seen.
- The RestedXP features read RestedXP's internal guide data. That isn't an official interface,
  so a RestedXP update can break them until Questweaver is updated. Everything else keeps
  working without RestedXP.
- To find items your upcoming RestedXP guides need, Questweaver asks RestedXP to read those
  guides (the same thing RestedXP does when it moves on to the next guide). "Safe to delete"
  only means no quest or guide step in our data needs the item; it may still sell or be used
  in a profession. Questweaver never deletes anything.
- Catch-up guides are generated, not hand-written: they don't use your hearthstone, plan only
  direct flights between flight points RestedXP knows you have, and point to one spot per
  mob or object. The route uses straight-line distances, so it doesn't know about mountains
  or water in the way.

Feedback
Please send any Lua error text (install BugSack + BugGrabber to catch them), and for wrong
guide steps say which quest it was and what you expected.

License and credits
Questweaver is free software under the GNU GPL v3 - see LICENSE.txt.
Its quest, NPC, object, item, zone and quest XP data comes from QuestieDB, the database of the
Questie project (https://github.com/Questie/Questie), read through QuestieDB's public API. Only
one small list ships with Questweaver: Data\Hidden.lua, the quests Questie hides because they
aren't in the game, copied from Questie. The Questie team allows reuse under the GNU GPL v3; their
license notes that not every past contributor has confirmed this yet. Thanks to the Questie team
and its contributors (Muehe, Logon, TheCrux/BreakBB, Drejjmit, Cheeq, TechnoHunter, Yttrium and
many others) for the data, and for the advice to use QuestieDB directly.
A few quest rewards QuestieDB doesn't have yet (e.g. the Hyjal Postal Satchel) were checked against
Wowhead's WoW: Forever pages and are listed in Rewards.lua until QuestieDB has them.
Questweaver is not affiliated with or endorsed by the Questie project or RestedXP.
Questweaver was written by gr55nh0rn with the help of an AI assistant (Claude).
