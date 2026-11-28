# PomPom on WoW Forever: plan

Status as of 2026-11-27. Everything below "What's built" is on `main` and pushed; nothing is released (no tag since `v1.6.3`).

## What we learned in game

Run with `/pom probe` on Bill's priest (level 60, PoM talent), grouped with Pheuz.

- **Load:** Forever (`WOW_PROJECT_ID` 18, game type `camelot`) needs `PomPom_Camelot.toc` with `## Interface: 16001` and `## AllowLoadGameType: camelot`. It ignores `## Interface-Classic_Beta`.
- **APIs:** modern engine. `GetSpellInfo` and the other spell globals are gone; use `C_Spell` / `C_SpellBook`.
- **Combat log:** blocked. `RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")` raises `ADDON_ACTION_FORBIDDEN`. BigWigs and ElvUI skip it on Forever too.
- **Spell IDs:** the cast is **401859**, the buff on the target is **401877** (TBC: 33076 / 41635). Stacks 5, duration 30.
- **Secrecy:** `C_Secrets.GetSpellAuraSecrecy` gives **2 = ContextuallySecret** for both IDs (0 NeverSecret, 1 AlwaysSecret).
- **Out of combat:** buffs are readable. Tracking works ("found on party1 | tracking: Pheuz x5").
- **In combat:** buffs are hidden. `GetUnitAuraBySpellID` and `GetAuraDataBySpellName` return nil even with PoM up. `GetAuraDataByIndex` throws on the first index for every unit and every filter (`HELPFUL|PLAYER`, `HELPFUL`, `RAID_IN_COMBAT`). So bounces can't be followed in combat.

## What's built

- Modern/Classic API shims; secret values are skipped, never compared.
- No combat log on Forever (or Retail).
- Out of combat: track PoM from the buff on the player and group (`UNIT_AURA`, roster changes, 1 s backup scan).
- In combat: no buff scans; keep the last known state. Charges show "?" and the name goes grey. Rescan when combat ends.
- Own casts restart the 30 s timer with 5 charges on the cast target. The cast comes from `UNIT_SPELLCAST_SUCCEEDED`, or from PoM's cooldown starting if the spell ID is secret.
- `/pom probe` (v6): spell IDs, secrecy, each lookup per group member, buff lists per filter, cooldown, last cast caught.

Tested in game 2026-11-28 (solo, v5): out of combat everything works; in combat the cooldown reads `<secret>`, the cast event still gives the spell ID, and the self-timed beep fired on time. v6 (recast cue) confirmed in game the same day. v7 (round icon, cooldown ring, no name or duration bar) confirmed in game: ring looks good.

## Next: test in game (v6)

`/reload`, check the probe's first line says `v6`, then in a fight:

1. At the pull with PoM off cooldown: no beep, no pulse.
2. Cast PoM: the frame shows your target's name, no badge, no gold bar; the blue bar drains over 10 s.
3. When the blue bar empties: one beep and the icon pulses until you recast.
4. Go more than 30 s without recasting: the frame stays up (doesn't go idle).
5. After combat: the badge and gold bar come back with the real holder and charges, or the frame goes idle.
6. BugSack.

## Next: code

1. **Self-timed recast cooldown: built in v5, needs an in-game check.** Test on 2026-11-28 (solo, PoM on self): in combat the cooldown reads `<secret>` (bar froze, no beep), but `UNIT_SPELLCAST_SUCCEEDED` still gives the spell ID, and out of combat the cooldown reads 10 s. So when the cooldown is secret, PomPom now times it from the last caught cast plus the last readable duration. Offline test: one beep 10 s after each cast, none early.
2. **Goal on Forever (decided 2026-11-28): keep PoM up in combat by recasting on cooldown.** Charges and holder can't be read in combat, and Bill casts on tanks anyway. Built in v6: in combat the beep and pulse fire each time the cooldown ends (no cue at the pull), the badge and gold bar are hidden, the name is the last cast target, and the frame doesn't go idle until the post-combat rescan. Needs an in-game check.

## Before releasing (tag `v1.6.4`)

- Steps above verified in game.
- Rewrite the CHANGELOG "Unreleased" section into one coherent Forever entry. It reads as a history now (one item says bounce tracking is off, a later one turns it back on).
- Decide whether to keep `/pom probe` in the release (useful for users, but noisy) or hide it behind a debug flag.
- Drop the stale `## Interface-Classic_Beta: 16001` line from `PomPom.toc` and check the packager's generated TOCs still look right.
- README: note the Forever limits (no bounce tracking in combat).
- Quick check on Classic Era / TBC Anniversary that nothing regressed: they still use the combat log path.
