**Everybody needs to update.** 1.5.0 cannot play with older versions. The browser version is updated too.

## New
- **Every player is their own player, with their own screen.** Anybody can pick Sonic, Tails or Knuckles, the host included, and several players may pick the same one. Every player has their own controller, rings, score, lives and a camera that follows their own character, in the browser as well as on Windows. At bosses and in cutscenes everybody gathers and shares one camera.
- **More room in the level for three or four players:** 145 objects instead of 90, so enemies, platforms and rings no longer disappear when the group is spread out.
- Everybody has their own lives. A player who dies comes back at the starpost or beside a teammate, without restarting the level for the others. Without lives left, you watch until the next act. The level restarts only when nobody is left, and it keeps running while player 1 is out.
- No more Ready button. Joining is all a friend has to do; the host presses START GAME when they like.
- Level springs and spikes work for players 3 and 4.
- **Bosses wait for everybody.** The first player at a boss arena starts a 30 second countdown on every screen; when everybody is there, or the time is up, the fight starts and whoever is still away is brought to the arena. Players who are dead or out of lives never hold it up.

## Changed
- The team combos, team moves and shared power-ups are gone, with their settings. Rescuing a partner (hold Down + Y), shared checkpoints and the regroup at bosses stay. Tails carries like in the original game.

## Fixed
- A new game started with a short freeze and then a repair, or a wrongly shown "Waiting for a player" message, for the friend. The host sent old inputs the friend refused, until frame 29.
- Every frame the game asked the graphics card about 30 things it did not need to know, and each question makes a browser wait. They are gone; in our tests the browser version now sits idle most of the time instead of waiting on the graphics card.
- A friend joining a game that was already running could crash, and was dropped half a minute later.
- When player 2 played another character than Tails and died, player 1 lost a life.

## Good to know
- Every boss waits up to 30 seconds for the players who are not at the arena (the countdown shows on every screen); then the fight starts and they are brought there.
- Hydrocity 2, IceCap 1 and Sky Sanctuary start with one shared camera until their special scrolling ends.
- Many level mechanisms (buttons, breakable walls, most zone gadgets) still react only to players 1 and 2.
- Online play through the relay server adds delay, about a quarter of a second in some places.
- Tested on one computer, also through the public relay, but not yet between two homes.
