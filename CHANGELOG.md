# Changelog

## Unreleased

- The guide leads you round ground too steep to climb instead of straight at it. It searches for the shortest way on foot (A*) over the slopes and water in the game's own map files, points along it, and counts the yards you'll walk. It can't see walls, fences, most buildings, bridges or trees yet, and points straight where there's no way on foot. The map isn't in the download: `tools/terrain/build_land.py` makes it from your own game.

- Caves, mines, dens and the cities set into the ground have a map of their own: points on their floors with real heights, joined to the hillside at each mouth. One search runs over both, so the guide leads you to the mouth ("N yd to the cave mouth"), along the tunnels ("inside") and back out ("to the way out"). Ironforge and the Undercity work the same way, though the game calls Ironforge outdoors. Standing on a cave's roof no longer counts as arriving. The game doesn't tell addons how high you are, so a step with a cave under it is taken to be in the cave; `above = true` on a step says otherwise.

- Slopes are judged on the triangles the game draws the ground with, so narrow paths up steep hills are no longer missed.

- The way on foot is drawn as dots on the map and the minimap, from big and yellow where you go next to small and violet at the far end, so you can see why the arrow points away from the pin. In a cave, dots on a floor above or below yours are small and faint until you get there. In a cave the yards line also says whether to go up or down from here, and how far above or below you the spot is. The yards line says "round the steep ground" when the walk is much longer than the straight line.

- A camp on a steep shelf is reached from the nearest ground you can walk on. The guide used to lead to a cave mouth up to 300 yards away.

- A quest stop's title carries the name of its quest. Once everything it asks for is done the name turns green with a tick and "done", or "handed in" after that. If you pass a stop whose quest is ready to hand in, the guide names it while you're within 400 yards. Stops where you pick quests up move on by themselves once you have them all, and a hand-in waits until you've taken the quest that follows. A quest you haven't picked up says "(not in your log)", or which stop gives it when the run has one.

- "Today: fun" is now a fresh run each day, made while the game is closed, and another once you've played most of it. It knows what you enjoy, doesn't repeat the last five runs, and may add one dungeon whose boss drops a blueprint that sells, with the chance and today's price. If making one fails, it tries again an hour later instead of waiting for your quest log to change. Dungeon quests the game can't place now lead to the dungeon's entrance; they used to be left out.

- A place can be picked out for one character: Wayfinder switches to it once, the next time that character logs in, and nobody else sees it (`sent.json`, read by tools/today.py).

- Click a quest stop's title or note to open that quest in your quest log. If you don't have the quest, or have handed it in, it says so. Dragging from the text still moves Wayfinder.

- Other addons can send Wayfinder one place on any map (`WayfinderGo(map, x, y, title)`). Threads uses it for "Show me the way".

- Point at Wayfinder's map pin, on the big map or the minimap, and it names the stop it marks instead of "Map Pin". The big map adds the stop's note and which route it's on. A pin you placed yourself keeps the game's own text.

- Quest stops tick themselves off: hand a quest in and the route moves to the next stop. A stop that's only about collecting something moves on once you have it. Going back to a finished stop says "Handed in", not "pick it up from its giver again".

- Opening a trainer's window no longer moves a nearby vendor or quest stop to the trainer, or ticks it off. Vendor stops already moved this way go back to where the vendor stands.
- "Today: vendor to AH" now covers Darnassus, Ironforge, Stormwind and any vendor you've met elsewhere, in the shortest order to walk (every order tried, up to 11 stops). It leaves out what you already hold, counts how often your own listings sell, ignores price spikes, and is offered to every character. Recipes that sell only once or twice a day count too, one of each, and each stop lists everything worth buying there.
- The map pin comes down within 40 yards of a stop, so it no longer covers a quest giver's "?" or "!" standing there. Wayfinder's arrow still points, and the pin goes back up once you are 60 yards away.

- Your race picks your guide at every size: the wisp for a night elf, the arrow for everyone else. The wisp is blue-green, with blue-green motes, and keeps that colour for every class (Gather mode still tints it by herb or ore).
- Wayfinder folds twice: the - button (or /wf fold) first leaves your guide and its title, then only the guide. Clicking the guide opens it all out again. Folded all the way down with nowhere to point, the guide stays faintly in view facing ahead, so there is always something to click. Each character remembers its own fold; an existing fold carries over as the first level.

- A quest stop the game can't place now says whether the quest is in your log: "Not in your quest log: pick it up from its giver again, or Next to skip", or, if you have it, to go to its zone until the quest shows on the map. It used to say "drop a map pin at the trainer". A fun route's extra stop without coordinates says where to go.

## 0.3.0 (2026-12-05)

- A run for the end of Gaxim Rustfizzle's explosives chain in Stonetalon, "Gaxim's covert ops: blow up the Venture Co.": Covert Ops - Alpha at the lumber mill and Covert Ops - Beta at Windshear Mine, with how the red and blue NG-5 charges and detonators work. Each step is found live from the quest's own pin, since no coordinates for these places are published.

- A quest stop with no coordinates (a fun route written before your quest places were saved) is now found live from the game's own quest pin, or its next waypoint, as Quest mode does. The fun route had switched on at login with nothing to point at, which made Wayfinder look switched off.
- The mode button now goes round four: Quest, Gather, Fun and Vendor. Fun and Vendor pick today's two runs, and are skipped until they have been written; /wf mode fun and /wf mode vendor choose them. The button says Fun or Vendor whenever you are on one of those runs, however you picked it.
- Today's routes: after each logout, tools/today.py writes Today.lua with two runs at the top of the list. "Today: fun" is picked from your quest log by Claude Code (run headless, web lookups only) with each quest's place from the game's own map pins, saved by ProfessionLedger. "Today: vendor to AH" buys from Darnassus vendors what sells clearly dearer at the Darnassus auction house and moves there daily. Each new fun route is switched to once at login; your /wf here fixes carry over. A scheduled task runs it every 15 minutes while WoW is closed; Today.lua is a new file, so restart the client once.
- Wayfinder folds: the small - button at its top right (or /wf fold) tucks away the lines and buttons under the title, leaving the arrow and where it points; + unfolds it. It stays folded across reloads.
- A Darnassus run, "Darnassus: vendor to AH": Hot Spices and Soothing Spices from Fyldan, Dust of Decay from Mythrin'dir, then the auction house and its mailbox, with how many to buy and what to post at.

## 0.2.2 (2026-11-28)

- Gather mode and gather runs count a spot as visited from 80 yards, not 30: close enough to see on the minimap whether anything has spawned there, so empty spots no longer pull you on long detours.

## 0.2.1 (2026-11-28)

- Gather mode knows every zone: it reads nodes-only lists of herb and ore spots (kept out of the run menu) as well as the gather runs, and tours the 60 spots nearest you.
- Gather mode works out world positions only for your zone's spots, so thousands of known spots cost nothing elsewhere.

## 0.2.0 (2026-11-28)

- Quest mode (`/wf mode`, or the run menu): your quests on this continent as the shortest walk from where you stand (nearest neighbour, then 2-opt), worked out again when the quest log changes or you reach a stop.
- Gather mode (`/wf mode` again): the herb and ore spots known in your zone, kept to your gathering professions, nearest first; the arrow or wisp is leaf green when a herb is next and copper when ore is next. Saved per character; `/wf mode off` goes back to the runs.
- A mode button beside Next: left-click switches between Quest and Gather mode (it shows which you are in), right-click goes back to your runs.

## 0.1.0 (2026-11-20)

- A see-through arrow points to the next waypoint and counts down the yards, across zones on the same continent.
- The arrow takes your class colour with a thin dark rim, and comes up to full while the mouse is on it.
- Night elves get a glowing wisp with circling motes instead of the arrow; `/wf wisp` switches for any race.
- Each step sets the game's own map pin, so the in-world marker shows too.
- Gather runs move on as you pass a spot or any of the next few, and loop back to the start.
- Trainer runs save where the trainer really stands and move on when you close their window.
- `/wf way <x> <y> [title]` adds your own waypoints; `/wf here` and a dropped map pin fix a step's position.
- Each run belongs to a character and only shows on it; each character keeps its own run and progress.
- Click the run name or right-click the compass-star minimap button to pick a run or start one over.
- Click the arrow and your race's worker answers; click too often and they file a grievance. `/wf voice` and `/wf sound`.
- A catch-up line builds a run of waiting errands, fitted to the time left in a dungeon or PvP queue.
- Queue waits are logged, so the estimate becomes the median of your own last waits.
- Hidden in arenas and battlegrounds, back afterwards.
- Buttons fit their text; text and buttons sit lower at rest and come up on mouseover.
- Runs for Chalice on WoW Forever: Cooking to 100, Gather: Teldrassil, Mine: Teldrassil, and the Auberdine loop of 60 herb and copper spots in Darkshore.
