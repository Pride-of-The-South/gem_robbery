Config = {}

-- =============================================================================
-- POST-ROBBERY STORE LOCKDOWN (SQL-TRACKED IRL DURATION ACROSS RESTARTS)
-- =============================================================================
-- Seconds after all robbers leave the interior before the store closes & locks front doors
Config.ClosureDelaySec = 60

-- Random IRL lockdown duration once a robbed store closes (persisted in SQL `gem_robbery_locks`)
Config.StoreLockMinSec = 2 * 3600 -- 7200s (2 hours IRL)
Config.StoreLockMaxSec = 4 * 3600 -- 14400s (4 hours IRL)

-- Immortal, immovable security guard stationed outside a robbed & closed store
Config.ClosedGuard = {
    enabled  = true,
    model    = `s_m_m_security_01`,
    scenario = 'WORLD_HUMAN_GUARD_STAND',
}

-- =============================================================================
-- 24/7 STORE CLERK APPEARANCE (RANDOMIZED DIVERSE FREEMODE PED + UNIFORM)
-- =============================================================================
-- Replaces the fixed vanilla `mp_m_shopkeep_01` stereotype with randomized male
-- and female freemode peds wearing a 24/7 colour-matched retail uniform.
-- Swap `top` (comp 11) or `vest` (comp 9) to custom streamed 24/7 apron/shirt
-- drawable IDs once custom clothing assets are added.
Config.ClerkUniform = {
    useFreemodeClerks = true,
    male = {
        arms  = { 0,  0 }, -- Short-sleeve bare arms
        shirt = { 15, 0 }, -- No undershirt
        top   = { 9,  2 }, -- Green collared retail polo (24/7 green)
        pants = { 10, 0 }, -- Dark work trousers
        shoes = { 1,  0 }, -- Work sneakers
        vest  = { 0,  0 }, -- Optional custom apron overlay (comp 9)
    },
    female = {
        arms  = { 14, 0 }, -- Short-sleeve bare arms
        shirt = { 15, 0 }, -- No undershirt
        top   = { 14, 2 }, -- Green retail polo/work top (24/7 green)
        pants = { 6,  0 }, -- Dark work trousers
        shoes = { 1,  0 }, -- Work sneakers
        vest  = { 0,  0 }, -- Optional custom apron overlay (comp 9)
    },
}

-- =============================================================================
-- MAP BLIPS FOR ALL CONFIGURED 24/7 SUPERMARKETS
-- =============================================================================
Config.Blips = {
    enabled     = true,
    sprite      = 52,   -- Classic 24/7 Convenience Store icon
    scale       = 0.72,
    shortRange  = true,
    openColor   = 2,    -- Green (open)
    openAlpha   = 255,
    openLabel   = '24/7 Supermarket',
    closedColor = 40,   -- Muted dark grey (robbed & closed)
    closedAlpha = 135,
    closedLabel = '24/7 Supermarket (Closed)',
}

-- =============================================================================
-- SAFE CODE, STICKY BOMB & ZIP TIE CONFIGURATION (ewe-inventory)
-- =============================================================================
Config.StickyBombItem        = 'sticky_bomb'
Config.ZipTieItem            = 'zip_tie'
Config.SafeNoteChance        = 0.75 -- 75% chance one clue spot holds the 4-digit safe code
Config.ClerkCodeChance       = 0.75 -- 75% chance intimidating clerk reveals code (guaranteed on 2nd try or if no note)

-- Flat desk paper models (tries first available in cdimage; avoids floating handheld notepad!)
Config.NoteModels = {
    `prop_amanda_note_01`,
    `prop_cs_documents_01`,
}

-- Server-synced NPC intimidation bar, personalities & crowd-control tuning
Config.BarRefillRate             = 0.45 -- Per second refill while any crew member aims at the NPC
Config.BarWarningShotBoost       = 0.35 -- Instant intimidation boost on nearby warning shot
Config.ClerkDrainMinSec          = 6    -- Random min seconds for clerk bar to drain when looked away
Config.ClerkDrainMaxSec          = 14   -- Random max seconds for clerk bar to drain when looked away
Config.ShopperDrainMinSec        = 7    -- Random min seconds for shopper bar to drain when looked away
Config.ShopperDrainMaxSec        = 15   -- Random max seconds for shopper bar to drain when looked away
Config.NerveTelegraphThreshold   = 0.35 -- Below 35% bar, NPC visibly fidgets / glances around before acting

-- Individual NPC personality traits rolled server-side per store reset:
-- shapes reaction delay, nerve drain speed, and panic/phone/melee tendencies!
Config.NpcPersonalities = {
    timid    = { drainMult = 1.35, reactionMin = 180, reactionMax = 380, meleeMult = 0.0,  phoneMult = 0.55 },
    nervous  = { drainMult = 1.00, reactionMin = 240, reactionMax = 520, meleeMult = 0.40, phoneMult = 1.00 },
    stubborn = { drainMult = 0.85, reactionMin = 420, reactionMax = 780, meleeMult = 1.40, phoneMult = 0.90 },
    sneaky   = { drainMult = 0.78, reactionMin = 260, reactionMax = 560, meleeMult = 0.30, phoneMult = 1.45 },
    brave    = { drainMult = 0.72, reactionMin = 300, reactionMax = 620, meleeMult = 2.20, phoneMult = 0.80 },
}

-- Shopkeeper drained-bar outcomes:
-- • If store alarm is STILL ACTIVE -> chance to hit panic button (otherwise falls through below)
-- • If alarm is DISABLED (or panic misses) -> cowering / pulling phone (no alarm) / rare melee weapon
Config.ClerkPanicChance          = 0.65 -- Chance to hit panic button ONLY while alarm is active
Config.ClerkPhoneChance          = 0.35 -- Chance to pull phone & call cops (interruptible, no alarm)
Config.ClerkMeleeChance          = 0.10 -- Rare chance clerk grabs a melee weapon behind counter
Config.ClerkMeleeWeapon          = `WEAPON_BAT`
Config.ClerkRearNoticeMinSec     = 2    -- Random min seconds before an idle clerk notices a front-door intruder in staff area
Config.ClerkRearNoticeMaxSec     = 5    -- Random max seconds before clerk alerts police & trips alarm
Config.WitnessCallDurationMs     = 6000 -- Interruptible 6s 911 phone call window (cops only, no alarm)
Config.UnsilencedKillAlertChance = 0.55 -- Chance killing an NPC with an unsilenced firearm notifies police

-- Cash payout ranges
Config.Payouts = {
    register = { min = 180, max = 420 },
    safe     = { min = 950, max = 1850 },
    wallet   = { min = 45,  max = 160 },
}

-- Hold-to-interact durations (ms)
Config.HoldTimes = {
    register   = 3800,
    safe       = 5200,
    alarm      = 3200,
    dvr        = 3500,
    wallet     = 1400,
    searchClue = 1500,
    demandCode = 1800,
    plantBomb  = 2600,
    zipTie     = 2000,
    clerkTill  = 3600,
}

-- Reaction delay before an unrestrained clerk hits the silent panic button
Config.ClerkPanicDelayMs = 6000

-- =============================================================================
-- RIGID-BODY `v_shop_247` MLO BLUEPRINT BUILDER
-- =============================================================================
-- All 9 vanilla 24/7 Supermarkets share the exact same `v_shop_247` MLO mesh,
-- rotated around Z by `yawDeg` relative to Strawberry (Innocence Blvd).
-- Local offsets below are measured relative to Strawberry's verified clerk
-- anchor `(24.47, -1346.62, 29.50)` so every store's interior props, NPCs,
-- cameras, exit teleport, and rotated rear-office zone align to centimeters!
local function build247Store(def)
    local ox, oy, oz = def.origin.x, def.origin.y, def.origin.z
    local yaw = def.yawDeg or 0.0
    local rad = math.rad(yaw)
    local cosA, sinA = math.cos(rad), math.sin(rad)

    local function toV3(lx, ly, lz)
        return vector3(
            ox + (lx * cosA - ly * sinA),
            oy + (lx * sinA + ly * cosA),
            oz + lz
        )
    end

    local function toV4(lx, ly, lz, lh)
        return vector4(
            ox + (lx * cosA - ly * sinA),
            oy + (lx * sinA + ly * cosA),
            oz + lz,
            (lh + yaw) % 360.0
        )
    end

    local shopperModels = def.shopperModels or { `a_f_y_hipster_02`, `a_m_y_hipster_01` }

    return {
        label                = def.label,
        securityTier         = def.securityTier or 'low',
        origin               = def.origin,
        yawDeg               = yaw,
        center               = toV3(3.50, -0.27, 0.00),
        radius               = 18.0,
        cctvType             = def.cctvType or 'local', -- 'local' (wipeable at DVR) | 'cloud' (instant cloud upload)
        staffDoorId          = def.staffDoorId,         -- Managed by gem_accesscontrol!
        frontDoorModels      = { `v_ilev_247door`, `v_ilev_247door_r` },
        frontDoorFallbackPos = toV3(2.61, -3.08, 0.00),
        outsideFallbackPos   = toV4(0.78, -4.58, -0.17, 180.0),
        closedGuardPos       = toV4(2.60, -4.15, -0.17, 180.0),

        -- Optional armed security guard (set guardPos = vector4(...) on higher-tier stores)
        guardModel           = def.guardModel,
        guardPos             = def.guardPos,

        -- Clerk & shopper NPCs (network-synced once by server across all players)
        clerkModel           = def.clerkModel, -- nil = random diverse freemode ped in Config.ClerkUniform
        clerkPos             = vector4(ox, oy, oz, def.clerkHeading or ((271.66 + yaw) % 360.0)),
        shoppers             = {
            { model = shopperModels[1], coords = toV4(5.23,  1.27, 0.00, 180.0) },
            { model = shopperModels[2], coords = toV4(6.73, -1.13, 0.00,  90.0) },
        },

        -- Interior aisle/shelf waypoints shoppers naturally stroll between while idle
        browseSpots          = {
            toV4(5.23,  1.27, 0.00, 180.0), -- Center drinks aisle
            toV4(6.73, -1.13, 0.00,  90.0), -- Back-right shelf
            toV4(3.88, -1.58, 0.00, 270.0), -- Front snacks aisle
            toV4(6.68,  2.42, 0.00,   0.0), -- Rear coolers
            toV4(1.68,  0.12, 0.00,  90.0), -- Checkout queue facing counter
        },

        -- Store-local Rear/Back-Office bounding box (evaluated after inverse-rotating player by -yawDeg!)
        -- Zero PolyZone dependency, 0.000 ms, exact at ANY store rotation!
        rearBounds           = {
            minX = -1.20, maxX =  9.20,
            minY =  5.02, maxY = 11.00,
            minZ = -1.50, maxZ =  3.50,
        },

        -- Built-in MLO prop anchors (auto-discovery locks GI dead-center on real prop faces!)
        safePos              = toV3(3.71, 7.82, -0.48), -- Built-in back-office safe (upgraded via CreateModelHide + p_v_43_safe_s)
        alarmPos             = toV3(1.42, 4.94,  0.59), -- v_res_tre_alarmbox beside the staff door
        cctvRackPos          = toV3(4.55, 7.82,  0.45), -- Stacked green CCTV monitors beside beige CRT
        dvrFallbackPos       = toV3(5.08, 7.67,  0.15), -- Office desk PC fallback (used for desk note anchor)

        -- Script-spawned flat paper clues seated flush on verified solid counter/desk surfaces
        codeSpots            = {
            {
                id               = 'counter_note',
                label            = 'Inspect Counter Note',
                area             = 'front',
                anchor           = 'till',
                candidateOffsets = {
                    vector2(0.42, -0.02),
                    vector2(-0.42, -0.02),
                    vector2(0.36, 0.08),
                },
                fallbackPos      = toV3(0.68, 0.57, 0.25),
            },
            {
                id               = 'office_note',
                label            = 'Inspect Office Note',
                area             = 'rear',
                anchor           = 'dvr',
                candidateOffsets = {
                    vector2(0.34, -0.22),
                    vector2(-0.30, -0.26),
                    vector2(0.26, -0.30),
                },
                fallbackPos      = toV3(5.21, 7.34, 0.05),
            },
        },

        -- Built-in ceiling CCTV camera coordinates (shoot near to disable!)
        cameras              = {
            { pos = toV3(2.08, -1.58, 1.95) }, -- Front shop ceiling camera
            { pos = toV3(5.48,  5.02, 1.85) }, -- Back office ceiling camera
        },
    }
end

-- =============================================================================
-- ALL 9 VANILLA `v_shop_247` SUPERMARKETS ACROSS LOS SANTOS & BLAINE COUNTY
-- =============================================================================
Config.Stores = {
    ['strawberry_247'] = build247Store({
        label         = '24/7 Supermarket — Innocence Blvd',
        staffDoorId   = 'strawberry_247_staff',
        origin        = vector3(24.47, -1346.62, 29.50),
        clerkHeading  = 271.66,
        yawDeg        = 0.0,
        shopperModels = { `a_f_y_hipster_02`, `a_m_y_hipster_01` },
    }),

    ['vinewood_247'] = build247Store({
        label         = '24/7 Supermarket — Clinton Ave',
        staffDoorId   = 'vinewood_247_staff',
        origin        = vector3(372.66, 326.98, 103.57),
        clerkHeading  = 253.73,
        yawDeg        = 346.0,
        shopperModels = { `a_f_y_vinewood_01`, `a_m_y_vinewood_02` },
    }),

    ['tataviam_247'] = build247Store({
        label         = '24/7 Supermarket — Palomino Fwy',
        staffDoorId   = 'tataviam_247_staff',
        origin        = vector3(2556.66, 380.84, 108.62),
        clerkHeading  = 356.67,
        yawDeg        = 88.5,
        shopperModels = { `a_f_y_tourist_01`, `a_m_m_trampbeac_01` },
    }),

    ['banham_247'] = build247Store({
        label         = '24/7 Supermarket — Ineseno Rd',
        staffDoorId   = 'banham_247_staff',
        origin        = vector3(-3039.54, 584.38, 7.91),
        clerkHeading  = 17.27,
        yawDeg        = 107.8,
        shopperModels = { `a_f_y_bevhills_02`, `a_m_y_beach_01` },
    }),

    ['chumash_247'] = build247Store({
        label         = '24/7 Supermarket — Barbareno Rd',
        staffDoorId   = 'chumash_247_staff',
        origin        = vector3(-3242.97, 1000.01, 12.83),
        clerkHeading  = 357.57,
        yawDeg        = 85.5,
        shopperModels = { `a_f_y_bevhills_01`, `a_m_y_surfer_01` },
    }),

    ['harmony_247'] = build247Store({
        label         = '24/7 Supermarket — Route 68',
        staffDoorId   = 'harmony_247_staff',
        origin        = vector3(549.13, 2670.85, 42.16),
        clerkHeading  = 99.39,
        yawDeg        = 188.5,
        shopperModels = { `a_f_m_salton_01`, `a_m_m_hillbilly_01` },
    }),

    ['senora_247'] = build247Store({
        label         = '24/7 Supermarket — Senora Fwy (Desert)',
        staffDoorId   = 'senora_247_staff',
        origin        = vector3(2677.47, 3279.76, 55.24),
        clerkHeading  = 335.08,
        yawDeg        = 61.5,
        shopperModels = { `a_f_y_rurmeth_01`, `a_m_m_salton_02` },
    }),

    ['sandy_247'] = build247Store({
        label         = '24/7 Supermarket — Niland Ave',
        staffDoorId   = 'sandy_247_staff',
        origin        = vector3(1959.82, 3740.48, 32.34),
        clerkHeading  = 301.57,
        yawDeg        = 30.5,
        shopperModels = { `a_f_m_salton_01`, `a_m_m_salton_01` },
    }),

    ['chiliad_247'] = build247Store({
        label         = '24/7 Supermarket — Senora Fwy (Chiliad)',
        staffDoorId   = 'chiliad_247_staff',
        origin        = vector3(1728.07, 6415.63, 35.04),
        clerkHeading  = 242.95,
        yawDeg        = 334.6,
        shopperModels = { `a_f_y_hiker_01`, `a_m_y_hiker_01` },
    }),
}
