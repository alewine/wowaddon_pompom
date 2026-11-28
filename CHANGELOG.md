# Changelog

## Unreleased
- Fix WoW Forever loading. The 1.6.3 support listed Forever only as
  `Interface-Classic_Beta: 16001`, which the live client ignores, so
  PomPom never loaded there. A `PomPom_Camelot.toc` now declares
  Interface 16001 and `AllowLoadGameType: camelot`, the way other
  Forever addons do.
- Fix the load error on Forever (`PomPom.lua:6: attempt to call a nil
  value`). Forever's modern engine moved the spell and combat log
  functions under `C_Spell`, `C_SpellBook` and `C_CombatLog`. PomPom now
  uses those when present and the old functions on Classic. If Forever
  uses a different spell ID for Prayer of Mending, PomPom finds it by
  name. Combat log events and cooldowns that Forever hides as secret
  values are skipped instead of raising errors.
- Fix `ADDON_ACTION_FORBIDDEN` on Forever. Forever, like Retail, doesn't
  let addons register the combat log, so PomPom no longer tries there.
  Bounce tracking is off on Forever for now (PomPom says so at login);
  the recast cooldown bar still works.
- Forever: track Prayer of Mending from the buff itself instead of the
  combat log. PomPom looks for your PoM on you and your group whenever
  their buffs change (and once a second as a backup), and reads the
  target, charges and expiry from the buff. Aura reads that Forever
  blocks or hides in combat are skipped, keeping the last known state.
- Add `/pom probe`, which prints what the client exposes about PoM: the
  spell ID, its aura secrecy level, and what each lookup returns on each
  group member.
- Forever, in combat: Forever hides Prayer of Mending from addons in
  combat (buff lookups return nothing, buff lists throw), so bounces
  can't be followed there. PomPom now keeps the last known state through
  combat instead of going idle, shows the charges as "?" with the name
  greyed, and restarts the 30s timer on your target whenever you cast
  PoM (seen from your own cast event, or from PoM's cooldown starting).
  It rescans as soon as combat ends.
- Forever, in combat: the recast cooldown is hidden from addons too, so the
  blue bar froze and the ready pulse and beep never fired. PomPom now times
  the cooldown itself from your last Prayer of Mending cast, using the
  cooldown it last read out of combat (10s on Forever).
- Forever, in combat: since PoM itself can't be followed there, PomPom now
  focuses on keeping it up. It beeps and pulses every time PoM comes off
  cooldown (not at the pull), whether or not it thinks PoM is still
  bouncing. The charges badge and the gold 30s bar are hidden in combat
  instead of guessed, and the name shows who you last cast PoM on. The
  frame no longer goes idle mid-fight; it resyncs from the buff when combat
  ends. Classic Era and TBC keep full bounce tracking.
- New look: a round icon ringed by the recast cooldown. A gold arc with a
  spark at its head sweeps clockwise round the icon and empties when PoM
  can be cast again; when ready, the icon and ring pulse gold. The target
  name and the gold 30s duration bar are gone (the name couldn't update in
  combat on Forever). The bounce badge stays.

## 1.6.3
- Add provisional WoW Forever support (Interface 16001). Not yet verified
  live — Forever's beta is level-capped at 30 and Prayer of Mending is a
  level-60 Holy talent, so testing has to wait until the live release and
  a priest at cap. Expected to work largely unchanged: PoM is confirmed in
  Forever's Holy tree with the same 5-bounce / 30s-per-bounce behavior as
  TBC Classic. The recast cooldown constant may need tuning once the live
  client exposes real values.
- Trim the shadow-spec availability guard and the three talent-tree event
  registrations that fed it. A priest who respecs to Shadow loses the Holy
  talent and so loses Prayer of Mending from the spellbook, which the
  existing spellbook check already catches. The only sliver the shadow
  guard uniquely caught — a dual-spec priest currently in Shadow with Holy
  as off-spec — now shows an idle tracker instead of the disabled
  "shadow spec doesn't need this" message. Removes a cross-flavor spec API
  that would otherwise have needed a Forever-specific rewrite.

## 1.6.2
- Drop the Wrath and Cata interface declarations. Those progression realms
  have moved on to Mists of Pandaria Classic, so 3.4.3 and 4.4.0 were
  advertising support for clients that no longer exist. Builds now cover
  Classic Era and TBC Anniversary, which are the two this addon is actually
  played and tested on.

## 1.6.1
- Packaged builds now cover every supported game type. The 1.6 release zip
  was Era-only: without per-flavor TOC generation the packager collapsed the
  Interface-Classic/BCC/Wrath/Cata lines down to the single plain Interface
  value and built one flavor from it.

## 1.6
- Fix the bounce badge failing to decrement as Prayer of Mending jumps.
- Reduce beep volume by 20%.
- Display name is now "PomPom" throughout, matching the addon folder.
- Update interface versions for Classic Era 1.15.9 and TBC Anniversary 2.5.6.

## 1.5
- Ship four custom `.ogg` beeps in the `sounds/` folder as the only preset options.
- Guard against out-of-range saved `soundIndex` from prior versions.

## 1.4
- Availability check: addon disables itself gracefully for non-priests, priests without Prayer of Mending, and Shadow-spec priests. Config remains accessible; options are disabled with an explanation.
- Combat fade: main tracker fades to 25% out of combat, snaps back to full on combat entry. New "Fade out of combat" toggle in config.
- Re-evaluates on spec / talent / spellbook changes.

## 1.3
- Config layout reworked: checkboxes at the top, sound picker in the middle, sliders at the bottom.
- Trimmed config frame padding.
- Restyled title: bold "PomPom" with a small-caps "PRAYER OF MENDING TRACKER" subtitle and hairline rule.

## 1.2
- Sound dropdown with a **Test** button that plays the currently-selected preset.
- Curated a new set of sound options.

## 1.1
- Added Background opacity slider.
- Play a sound the moment your recast timer expires (edge-triggered) while a PoM is still bouncing.
- Added Enable sounds toggle.

## 1.0
- Initial rewrite as a fresh addon (formerly derived from PoMTracker).
- Icon-forward layout with bounce count as a WoW-style aura badge.
- Two stacked timer bars: 10 s recast (blue) on top, 30 s bounce duration (gold) on bottom.
- Pulsing gold glow on the icon when the recast becomes available while PoM is still bouncing.
- Class-colored target name.
- `/pom` opens a config panel: Lock frame, Scale, Background opacity, Sound picker + Test.
- Draggable frame with a gold border + drag handle when unlocked.
- Self-cast only; ignores other priests' Prayer of Mending.
- Priest-only.
