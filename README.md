# gem_robbery

GTA 6-inspired convenience store robbery system covering all 9 vanilla `v_shop_247` Supermarkets across Los Santos and Blaine County. Built for FiveM (GTA V Enhanced / OneSync) with server-authoritative co-op synchronization, SQL-persisted IRL store lockdowns, and clean integration hooks for EWE (`ewe-core`, `ewe-inventory`, `ewe-ui`, and future shop resources).

---

## Dependencies & Integrations

| Resource | Role | Required |
| --- | --- | --- |
| `gem_interaction` | World-anchored `O` / `[E]` / `[G]` interaction prompts | **Yes** |
| `gem_police` | Wanted stars, 7 evidence badges, CCTV evidence wipe, police dispatch | **Yes** |
| `gem_accesscontrol` | Locked `v_ilev_247_offdorr` staff doors (`lockpick` / break-in kick) | Recommended |
| `oxmysql` | Persists 2–4h IRL store lockdowns (`gem_robbery_locks`, falls back to JSON) | Recommended |
| `ewe-core` | Command registration (`RegisterCommand`) | Optional |
| `ewe-inventory` | `cash` payouts, `sticky_bomb`, `zip_tie` item registration & checks | Optional |
| `ewe-ui` | Notifications, safe keypad `InputDialog`, alarm bypass `SkillCheck` | Optional |
| `gem_247_interior` (0.2.1+) | Adds `v_res_tre_alarmbox` alarm panel beside the back-room staff door | Optional |

---

## Configured Stores (`Config.Stores`)

All 9 vanilla `v_shop_247` Supermarkets are generated from a single rigid-body MLO blueprint (`build247Store` in `config.lua`) rotated by each branch's exact yaw (`yawDeg`), so props, NPCs, cameras, door anchors, and Front-of-House vs. Back-Office zones (`rearBounds`) align accurately at every rotation:

| Store ID | Location | Staff Door ID (`gem_accesscontrol`) |
| --- | --- | --- |
| `strawberry_247` | Innocence Blvd (Strawberry) | `strawberry_247_staff` |
| `vinewood_247` | Clinton Ave (Downtown Vinewood) | `vinewood_247_staff` |
| `tataviam_247` | Palomino Fwy (Tataviam Mountains) | `tataviam_247_staff` |
| `banham_247` | Ineseno Rd (Banham Canyon) | `banham_247_staff` |
| `chumash_247` | Barbareno Rd (Chumash) | `chumash_247_staff` |
| `harmony_247` | Route 68 (Harmony) | `harmony_247_staff` |
| `senora_247` | Senora Fwy (Grand Senora Desert) | `senora_247_staff` |
| `sandy_247` | Niland Ave (Sandy Shores) | `sandy_247_staff` |
| `chiliad_247` | Senora Fwy (Mount Chiliad) | `chiliad_247_staff` |

---

## Robbery Lifecycle & Mechanics

1. **Pre-Robbery & Entry:**
   - Stores display a short-range green `24/7 Supermarket` map blip (sprite `52`).
   - Randomized diverse freemode clerks (`mp_m_freemode_01` / `mp_f_freemode_01`) wear the 24/7 retail uniform (`Config.ClerkUniform`); shoppers naturally browse store aisles.
   - Cash registers (`prop_till_01`) always show `[E] Empty Cash Register` even before a robbery begins; cracking a register, pulling a firearm inside, forcing the staff door, or sneaking into the back office starts the robbery.
2. **Server-Synced Intimidation Bars, Personalities & Living AI:**
   - Each clerk and shopper rolls an individual personality (`timid`, `nervous`, `stubborn`, `sneaky`, `brave` in `Config.NpcPersonalities`) that shapes their staggered reaction delay (`180–780ms`), nerve drain rate, and panic/phone/melee likelihood.
   - NPCs use live facial expression rigs (`SetFacialIdleAnimOverride`), gun-barrel head tracking, and diegetic low-nerve telegraphing (fidgeting/cowering shift & nervous vocal cue below `35%` bar before hitting the panic button or pulling a phone).
   - Active robberies display a native 3D-welded overhead compliance bar (`SetDrawOrigin` + `DrawRect`, zero NUI IPC lag) above live, unrestrained clerks and shoppers.
   - Aiming a weapon at an NPC (by any crew member) refills their bar, interrupts active 911 calls, and re-rolls a random drain window (`6–14s` clerk, `7–15s` shoppers).
   - **Clerk Demand Empty Register (`mp_am_hold_up`):** Clerk fills a physical cash bag (`prop_poly_bag_01`) and drops it onto the counter as a co-op `[E] Grab Cash Bag` pickup — letting one player keep aiming while a partner snatches the bag (or grab it one-handed).
   - **Clerk bar drained:** if the store alarm is still active, chance to hit the **panic button** (alarm + cops). If the alarm panel was disabled, never sounds the alarm — rolls between cowering, pulling a phone (`6s` interruptible 911 call, cops only), or a rare melee weapon (`WEAPON_BAT`).
   - **Shopper bar drained:** plays a `6s` interruptible phone call -> calls police (does not trigger the store alarm).
   - **Zip-tying** smoothly transitions the NPC to their knees (`random@arrests`) and removes their bar. **Killing** an NPC removes their bar; killing with an **unsilenced firearm** rolls `Config.UnsilencedKillAlertChance` to alert police.
3. **Physical Action Props & Back Room (Alarm, CCTV DVR & Safe):**
   - Every action uses smooth approach/turning (no heading snaps) and physical handheld props: cash bundles (`prop_anim_cash_pile_01` / `02`) while scooping registers/safes, instant drawer pop (`prop_till_01_dam`), hacking phone (`prop_npc_phone_02`) on alarm/DVR, waist-level note inspection (`prop_amanda_note_01`), and handheld C4 (`prop_bomb_01_s`) while planting on the safe.
   - **Alarm Panel:** Located beside the back-room side of the staff door (`v_res_tre_alarmbox` / `toV3(1.42, 4.94, 0.59)`). Bypassing via skill check silences the store.
   - **CCTV:** Ceiling cameras record evidence to `gem_police` once robbery starts (shootable to disable; local footage wipeable at the back-office green monitor rack).
   - **Safe:** Static MLO safe is hidden (`CreateModelHide`) and upgraded locally to an animated `p_v_43_safe_s`. Players enter the 4-digit code (found on flush counter/office clue notes or demanded from the clerk at gunpoint) — playing the door-open succeed reaction only after server confirmation — or breach with a `sticky_bomb`, wait ~2s for the door swing, then `[E] Grab Cash`.
4. **Post-Robbery Closure & SQL Lockdown:**
   - `Config.ClosureDelaySec` (`60s`) after all robbers leave the interior, the store locks down for a random IRL duration between `Config.StoreLockMinSec` (**2 hours**) and `Config.StoreLockMaxSec` (**4 hours**), stored in MySQL (`gem_robbery_locks`) so lockdowns persist across server restarts.
   - On closure: all peds inside the interior are deleted, front & staff doors are repaired and locked shut, damaged tills reset, an immortal immovable security guard (`Config.ClosedGuard`) is posted outside the entrance, GI displays `"Store closed due to an incident"`, and the map blip turns muted grey (`24/7 Supermarket (Closed)`).

---

## Integration Guide for Shop Scripts (e.g. `ewe-shops`)

Keep store purchasing in a separate resource and query `gem_robbery` via its exports/events:

### Server Exports

```lua
local rob = exports['gem_robbery']

-- Check whether a store is currently locked down after a robbery
local isClosed, reopenUnixTime = rob:IsStoreClosed('strawberry_247')

-- Check whether a robbery is actively in progress
local active = rob:IsStoreRobberyActive('strawberry_247')

-- Read full store status snapshot (active, closed, clerkState, safeState, reopenAt, etc.)
local state = rob:GetStoreState('strawberry_247')

-- Get the current networked clerk ped NetID (or nil if not spawned / store closed)
local clerkNetId = rob:GetStoreClerkNetId('strawberry_247')

-- List all configured stores with coords, staffDoorId, and live closed/active flags
local stores = rob:GetAllStores()

-- Administratively clear SQL lockdown and reopen/reset a store immediately
local ok = rob:ResetStore('strawberry_247')
```

### Server Events Emitted

```lua
-- Fired when a robbery begins inside a store
AddEventHandler('gem_robbery:robberyStarted', function(storeId, reason, src) end)

-- Fired when a store locks down for its 2-4h IRL cooldown
AddEventHandler('gem_robbery:storeClosed', function(storeId, reopenUnixTime, durationSec) end)

-- Fired when a store reopens after cooldown expiry or /robreset
AddEventHandler('gem_robbery:storeReopened', function(storeId) end)
```

### Client Exports

```lua
local rob = exports['gem_robbery']

-- Returns 'outside' | 'front' | 'rear' (plus storeId if called with nil)
local area, storeId = rob:GetPlayerStoreArea()

-- Live client-side store checks (use inside your shop's gem_interaction canInteract!)
local closed = rob:IsStoreClosed('strawberry_247')
local active = rob:IsStoreRobberyActive('strawberry_247')

-- Local entity handle for the store's clerk ped (0 if not streamed / store closed)
-- Attach your "Open Shop" gem_interaction to this ped when not closed & not active!
local clerkPed = rob:GetStoreClerk('strawberry_247')

-- Live diagnostic snapshot consumed by depot_devtools
local dbg = rob:GetDebugState()
```

### Recommended Shop Prompt Pattern

- Attach your `"Browse Shop"` interaction to `exports.gem_robbery:GetStoreClerk(storeId)` (or the counter) with:
  ```lua
  canInteract = function()
      return not exports.gem_robbery:IsStoreClosed(storeId)
          and not exports.gem_robbery:IsStoreRobberyActive(storeId)
  end
  ```
- Re-check `exports.gem_robbery:IsStoreClosed(storeId)` and `IsStoreRobberyActive(storeId)` on the server before processing purchases.
- If your shop resource creates its own 24/7 map blips, set `Config.Blips.enabled = false` in `gem_robbery/config.lua` (or let `gem_robbery` own the blips so they automatically grey out during lockdowns).

---

## SQL Schema

Created automatically on startup when `oxmysql` is running:

```sql
CREATE TABLE IF NOT EXISTS `gem_robbery_locks` (
    `store_id` VARCHAR(64) NOT NULL PRIMARY KEY,
    `locked_until` BIGINT NOT NULL,
    `locked_at` BIGINT NOT NULL,
    `duration_sec` INT NOT NULL DEFAULT 7200,
    `reason` VARCHAR(64) NOT NULL DEFAULT 'robbery_completed',
    `updated_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
```

## Registered `ewe-inventory` Items

Automatically registered on startup (and on `ewe-inventory` restart):
- `sticky_bomb` (`2x1`, stackable up to 5) — blows open back-office safes
- `zip_tie` (`1x1`, stackable up to 10) — restrains clerks and witnesses
- `cash` — payout item granted on register, clerk till, safe, and wallet loots

## Customizing the 24/7 Clerk Uniform

Vanilla GTA V does not include a standalone 24/7 apron drawable for `mp_m_freemode_01` / `mp_f_freemode_01`. By default, clerks spawn as randomized diverse freemode peds wearing a 24/7 green retail polo (`Config.ClerkUniform`). When custom 24/7 shirt/apron drawables (`.ydd`/`.ytd`) are streamed, update `Config.ClerkUniform.male` and `Config.ClerkUniform.female` (`top` = comp 11, `vest` = comp 9) in `config.lua`.

## Commands

| Command | Description |
| --- | --- |
| `/robreset [storeId]` | Resets one store (or all stores), clears SQL lockdown, unlocks front doors, re-locks staff door |
| `/resetrobbery [storeId]` | Alias for `/robreset` |
| `/givestickybomb` | Grants 1x `sticky_bomb` via `ewe-inventory` |
| `/givezipties` | Grants 5x `zip_tie` via `ewe-inventory` |
| `/robdebug` | Toggles 3D anchor debug labels inside nearby stores |
| `/robprops` | Logs nearby object models/coords to F8 console |
