# CopyMeChat

Copy text out of the World of Warcraft chat box. Written for Retail (Midnight)
and WoW: Forever.

## Why there is a popup

Addons cannot write to your computer's clipboard. The one clipboard function the
game has is protected and only Blizzard's own UI can use it. So CopyMeChat does
what every chat-copy addon does: it opens a small box with the text already
selected, and you press **Ctrl+C** (**Cmd+C** on Mac). The box closes itself right
after you copy.

## Install

Copy the `CopyMeChat` folder into the AddOns folder of the client you play:

| Client | Folder |
|---|---|
| Retail | `World of Warcraft/_retail_/Interface/AddOns/` |
| WoW: Forever | `World of Warcraft/_forever_/Interface/AddOns/` |

You should end up with `.../AddOns/CopyMeChat/CopyMeChat.toc`. Restart the
game or type `/reload`.

### If the game says it is out of date

A game update can change the client's interface number, and the game flags any
addon whose list does not include it. Nothing can prevent that in advance, but the
fix takes a minute:

1. In game, type `/dump select(4, GetBuildInfo())`. It prints a number such as `120105`.
2. Open `CopyMeChat.toc` in any text editor and add that number to the end of the
   `## Interface:` line, separated by a comma. Save and `/reload`.

`/copyme status` also prints that number. The list already holds Retail 12.0.0 to
12.2.0 and Forever (16001). The Classic clients are not listed because the code has
not been tried on them; if you want to try, add their numbers the same way.

## Using it

| Do this | You get |
|---|---|
| Click the gray `[c]` next to a message | A box with that line. Buttons switch between **Full line**, **Message** and **Name**. |
| Right-click a player name in chat | **Copy Name** at the bottom of Blizzard's menu. |
| Click **Copy** (top-right of a chat window) or type `/copyme window` | The whole window's history as plain text. |

Copies are plain text: colors and icons are removed, `[Item]` links become their
names, raid icons become `{rt1}` to `{rt8}`.

## Commands

`/copyme` or `/copymechat`

- `/copyme window` copy the current chat window
- `/copyme marker on|off` show or hide the `[c]` markers
- `/copyme text <chars>` change the marker text
- `/copyme color RRGGBB` change the marker color
- `/copyme pos before|after` put the marker before or after the message
- `/copyme autoclose on|off` close the box after Ctrl+C
- `/copyme status` game version, interface number, what is hooked, and the last error
- `/copyme reset` restore defaults

## How it copes with game updates

- Each game function the addon relies on is looked up first. If a client lacks one,
  only the feature that needs it switches off (for example, no right-click entry),
  and the rest keeps working.
- The code that touches every chat line is wrapped so it cannot block or garble
  chat. After 5 errors it switches the markers off for the session and says so in
  chat; `/copyme marker on` tries again.
- Window copy and the Name button in the copy box work even where the right-click
  menu cannot be extended.

## Limits

- While Blizzard locks chat away from addons (Midnight and WoW: Forever use the same
  "secret value" rules), message text cannot be read. The addon then adds no markers
  and skips those lines in window copy. The check is live, so it works again as soon
  as the lockdown ends.
- Click markers only appear on messages from other players and channels
  (say, yell, whisper, party, raid, instance, guild, officer, channels). System
  messages, loot and the combat log have no marker; use window copy for those.
- Messages shown before you installed or reloaded have no marker. Window copy
  still gets them.
- Battle.net friend names are hidden by the game from addons in some cases, so
  the **Name** button can be unavailable for those whispers.
- Not tested in game yet, on any client. If something breaks, run
  `/console scriptErrors 1` and `/reload`, repeat what you did, and note the red
  error text (or the `/copyme status` output).
