Drop-In Co-op (part of Sonic 3 AirNet)

The co-op game scripts of Sonic 3 AirNet's online play, for up to four players. The game installs this mod itself; players do not need to set
anything up beyond joining a lobby.

WHAT EACH PLAYER SEES ONLINE
  Two players:          the host sees player 1, the friend sees their own character (player 2) on the whole screen.
                        In a few places (intros, cutscenes, boss fights, scenes with special scrolling) both see the host's view.
  Three or four players: one shared camera. Players who fall behind regroup at player 1.

CHARACTERS
  In the online lobby every player has a CHARACTER entry. The picks are fixed when the host starts the game.
  Host: Sonic or Knuckles (with Tails), or "game menu". Player 2: Tails, or any other character (the Tails body is turned into
  the picked one once player 2 has joined). Players 3 and 4: Knuckles, Sonic or an extra-slot character.
  Only player 2 can be Tails.

PLAYING
  Each player has their own rings and score.
  Players 3 and 4 hold Down + Mode for two seconds to leave.

TEAMWORK (on by default)
  RESCUE:      hold Down + Y for 2 seconds to move to your partner. The partner must be alive and standing on ordinary flat
               terrain. Not during bosses and scripted controls; 5-second cooldown. Map Y in the controller settings.
  CHECKPOINTS: either player can activate the shared starpost. A starpost reached on ordinary flat terrain also lets one player
               respawn there outside bosses while the other keeps playing. With no safe checkpoint, during bosses, on the last
               life, or after time over, the game's normal death and restart rules apply.
  BOSS REGROUP: when a boss starts, an off-screen Tails is brought to Sonic if Sonic is on safe terrain.
  CARRY:       while Tails flies, Sonic holds Up beneath him to be grabbed. Either player presses X to release.

RECONNECT
  A friend whose connection drops retries the host for up to 90 seconds, receives a fresh copy of the game and resumes.
  The host must keep the session open.

OPTIONAL ESU EXTRA-SLOT CHARACTERS (experimental)
  Slots 35 and 90 select characters only when the matching extra-character mod and Extra Slots Unlimited (ESU) are installed
  and enabled, identically for every player. The adapter uses the character mod's own startup and sprite callbacks; it includes
  no ESU scripts or artwork. Not every extra-slot character or ability is verified.

NOTES
  Mods that change the screen size while playing (like "Screen Zoom-in") turn off the friend's own view.
  Without an online session the scripts still let a second controller take over Tails (press Start), on one shared screen.
