-- =============================================================================
-- gem_robbery :: Server Authority, Safe Secrets, Sticky Bombs & Store Closure
-- =============================================================================
-- Keeps ALL robbery states, NPCs (clerk + shoppers), hands-up state, alarm,
-- CCTV cameras, DVR wipe, safe code discovery / sticky bomb breach, registers,
-- wallets, and 60-second post-robbery store closure 100% synced across clients.
-- Hooks straight into `ewe-core`, `ewe-inventory`, `gem_accesscontrol`, & `gem_police`.
-- =============================================================================

local storesState       = {}
local storeSecrets      = {} -- Server-only: { safeCode, noteSpotIdx } (NEVER broadcast until discovered!)
local storeNpcs         = {} -- [storeId] = { ownerSrc, clerkNet, shoppers = {} }
local storeOccupants    = {} -- [storeId] = { [src] = true }
local storeIntimidation = {} -- [storeId] = { [npcKey] = { value, drainSec, aimedBy, callEndsAt, wasAimed } }
local lastReopenSyncAt  = {} -- [storeId] = os.time() throttle for closed-store HUD countdown sync
local useOxMySQL       = false
local LOCKS_JSON_PATH  = 'data/gem_robbery_locks.json'

local function formatDurationHms(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    if h > 0 then
        return ('%dh %02dm'):format(h, m)
    end
    return ('%dm %02ds'):format(m, s)
end

local function saveLocksJsonFallback()
    if useOxMySQL then return end
    local payload = {}
    local now = os.time()
    for id, st in pairs(storesState) do
        if st and st.closed and st.reopenAt and st.reopenAt > now then
            payload[id] = {
                locked_until = st.reopenAt,
                locked_at    = st.lockedAt or now,
                duration_sec = st.lockDurationSec or (st.reopenAt - now),
                reason       = 'robbery_completed',
            }
        end
    end
    local ok, encoded = pcall(json.encode, payload)
    if ok and encoded then
        SaveResourceFile(GetCurrentResourceName(), LOCKS_JSON_PATH, encoded, -1)
    end
end

local function persistStoreLock(storeId, lockedUntil, lockedAt, durationSec, reason)
    if useOxMySQL then
        exports.oxmysql:execute([[
            INSERT INTO gem_robbery_locks (store_id, locked_until, locked_at, duration_sec, reason)
            VALUES (?, ?, ?, ?, ?)
            ON DUPLICATE KEY UPDATE
                locked_until = VALUES(locked_until),
                locked_at    = VALUES(locked_at),
                duration_sec = VALUES(duration_sec),
                reason       = VALUES(reason)
        ]], {
            tostring(storeId),
            math.floor(lockedUntil),
            math.floor(lockedAt or os.time()),
            math.floor(durationSec or 0),
            tostring(reason or 'robbery_completed'),
        })
    else
        saveLocksJsonFallback()
    end
end

local function removeStoreLock(storeId)
    if useOxMySQL then
        exports.oxmysql:execute('DELETE FROM gem_robbery_locks WHERE store_id = ?', { tostring(storeId) })
    else
        saveLocksJsonFallback()
    end
end

local function rollStoreSecret(storeId)
    local cfg = Config.Stores[storeId]
    local spots = cfg and cfg.codeSpots or {}
    local noteSpot = nil
    if #spots > 0 and math.random() <= (Config.SafeNoteChance or 0.75) then
        noteSpot = math.random(1, #spots)
    end
    return {
        safeCode    = tostring(math.random(1000, 9999)),
        noteSpotIdx = noteSpot,
    }
end

local PERSONALITY_POOL = { 'timid', 'nervous', 'nervous', 'stubborn', 'sneaky', 'brave' }

local function rollStorePersonalities(storeId)
    local cfg = Config.Stores[storeId]
    local out = {
        clerk = PERSONALITY_POOL[math.random(1, #PERSONALITY_POOL)],
    }
    for idx in ipairs(cfg and cfg.shoppers or {}) do
        out['shopper_' .. idx] = PERSONALITY_POOL[math.random(1, #PERSONALITY_POOL)]
    end
    return out
end

local function newStoreState(storeId)
    return {
        active           = false,
        startReason      = nil,
        alarmDisabled    = false,
        alarmTriggered   = false,
        cctvRecorded        = false,
        dvrWiped            = false,
        safeState           = 'locked', -- 'locked' | 'open' | 'looted'
        safeCracked         = false,
        safeLooted          = false,
        handsUp             = false,
        clerkState          = 'idle',   -- 'idle' | 'confronting' | 'alerted' | 'scared' | 'hands_up' | 'calling_911' | 'reported' | 'tied' | 'armed' | 'dead'
        clerkAlertAt        = nil,
        clerkAlertRemaining = 0,
        clerkAlertSrc       = nil,
        clerkEmptiedTill    = false,
        counterBagReady     = false,    -- true while clerk's physical cash bag is sitting on the counter awaiting pickup
        counterBagValue     = 0,
        npcPersonalities    = storeId and rollStorePersonalities(storeId) or {},
        shopperStates    = {},     -- [idx] = 'idle' | 'scared' | 'hands_up' | 'calling_911' | 'reported' | 'tied' | 'dead'
        npcBars          = {},     -- [npcKey] = { v = 0..1, aimed = bool, calling = bool, low = bool }
        codeDiscovered   = false,
        knownCode        = nil,
        searchedSpots    = {},
        clerkThreatened  = false,
        bombPlanted      = false,
        closed           = false,
        closeAt          = nil,
        closeRemaining   = 0,
        lockedAt         = nil,
        lockDurationSec  = 0,
        reopenAt         = nil,
        reopenRemaining  = 0,
        occupantsCount   = 0,
        registersLooted     = {},
        disabledCams        = {},
        walletsLooted       = {},
        locks               = {}, -- [lockKey] = { src = playerSrc, expiresAt = osTime }
    }
end

local function newNpcState()
    return {
        ownerSrc = nil,
        clerkNet = nil,
        guardNet = nil,
        shoppers = {},
    }
end

local function ensureStore(storeId)
    if not Config.Stores[storeId] then return nil end
    if not storesState[storeId] then storesState[storeId] = newStoreState(storeId) end
    if not storeSecrets[storeId] then storeSecrets[storeId] = rollStoreSecret(storeId) end
    if not storeNpcs[storeId] then storeNpcs[storeId] = newNpcState() end
    if not storeOccupants[storeId] then storeOccupants[storeId] = {} end
    if not storeIntimidation[storeId] then storeIntimidation[storeId] = {} end
    return storesState[storeId], storeNpcs[storeId], storeSecrets[storeId]
end

local function applyLoadedLockRow(storeId, lockedUntil, lockedAt, durationSec, now)
    local cfg = Config.Stores[storeId]
    if not cfg then return false end
    lockedUntil = tonumber(lockedUntil) or 0
    if lockedUntil <= now then return false end

    local st = ensureStore(storeId)
    st.active          = false
    st.handsUp         = false
    st.closed          = true
    st.closeAt         = nil
    st.closeRemaining  = 0
    st.alarmTriggered  = false
    st.lockedAt        = tonumber(lockedAt) or now
    st.lockDurationSec = tonumber(durationSec) or (lockedUntil - now)
    st.reopenAt        = lockedUntil
    st.reopenRemaining = math.max(0, lockedUntil - now)
    lastReopenSyncAt[storeId] = now

    if cfg.staffDoorId and GetResourceState('gem_accesscontrol') == 'started' then
        pcall(function() exports.gem_accesscontrol:SetDoorLocked(cfg.staffDoorId, true) end)
    end
    return true
end

local function loadStoreLocks()
    useOxMySQL = (GetResourceState('oxmysql') == 'started')
    local now = os.time()

    if useOxMySQL then
        exports.oxmysql:execute([[
            CREATE TABLE IF NOT EXISTS `gem_robbery_locks` (
                `store_id` VARCHAR(64) NOT NULL PRIMARY KEY,
                `locked_until` BIGINT NOT NULL,
                `locked_at` BIGINT NOT NULL,
                `duration_sec` INT NOT NULL DEFAULT 7200,
                `reason` VARCHAR(64) NOT NULL DEFAULT 'robbery_completed',
                `updated_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
        ]], {}, function()
            exports.oxmysql:query('SELECT store_id, locked_until, locked_at, duration_sec FROM gem_robbery_locks', {}, function(rows)
                local restored, expired = 0, 0
                local checkNow = os.time()
                if type(rows) == 'table' then
                    for _, r in ipairs(rows) do
                        if applyLoadedLockRow(r.store_id, r.locked_until, r.locked_at, r.duration_sec, checkNow) then
                            restored = restored + 1
                            print(('^3[gem_robbery]^7 Restored SQL lockdown: %s (reopens in %s)'):format(
                                tostring(r.store_id), formatDurationHms(tonumber(r.locked_until) - checkNow)
                            ))
                        else
                            expired = expired + 1
                            exports.oxmysql:execute('DELETE FROM gem_robbery_locks WHERE store_id = ?', { tostring(r.store_id) })
                        end
                    end
                end
                print(('^2[gem_robbery]^7 SQL connected (oxmysql) — %d active lockdown(s), %d expired cleaned.'):format(restored, expired))
                TriggerClientEvent('gem_robbery:syncAll', -1, storesState, storeNpcs)
            end)
        end)
    else
        local raw = LoadResourceFile(GetCurrentResourceName(), LOCKS_JSON_PATH)
        local restored = 0
        if raw and raw ~= '' then
            local ok, decoded = pcall(json.decode, raw)
            if ok and type(decoded) == 'table' then
                for id, row in pairs(decoded) do
                    if type(row) == 'table' and applyLoadedLockRow(id, row.locked_until, row.locked_at, row.duration_sec, now) then
                        restored = restored + 1
                    end
                end
            end
        end
        saveLocksJsonFallback()
        print(('^3[gem_robbery]^7 oxmysql not detected — using JSON lock fallback (%d active lockdown(s)).'):format(restored))
        TriggerClientEvent('gem_robbery:syncAll', -1, storesState, storeNpcs)
    end
end

CreateThread(function()
    math.randomseed(os.time())
    for id in pairs(Config.Stores) do
        storesState[id]    = newStoreState(id)
        storeSecrets[id]   = rollStoreSecret(id)
        storeNpcs[id]      = newNpcState()
        storeOccupants[id] = {}
    end
    Wait(350)
    loadStoreLocks()
end)

local function syncStore(storeId)
    TriggerClientEvent('gem_robbery:syncStore', -1, storeId, storesState[storeId])
end

local function syncNpcs(storeId)
    TriggerClientEvent('gem_robbery:syncNpcs', -1, storeId, storeNpcs[storeId])
end

local function broadcastFx(storeId, fxType, coords)
    TriggerClientEvent('gem_robbery:playFx', -1, storeId, fxType, coords)
end

local function notifyPlayer(src, msg, kind)
    TriggerClientEvent('gem_robbery:notify', src, tostring(msg):gsub('~[a-zA-Z]~', ''), kind or 'info')
end

local function notifyStoreCrew(storeId, msg, kind, excludeSrc)
    local cfg = Config.Stores[storeId]
    if not cfg then return end
    local occ = storeOccupants[storeId] or {}
    local notified = {}
    for sid in pairs(occ) do
        if sid ~= excludeSrc and GetPlayerPing(sid) > 0 then
            notified[sid] = true
            notifyPlayer(sid, msg, kind)
        end
    end
    -- Also include crew members standing just outside/within store radius
    for _, rawId in ipairs(GetPlayers()) do
        local sid = tonumber(rawId)
        if sid and sid ~= excludeSrc and not notified[sid] then
            local ped = GetPlayerPed(rawId)
            if ped and ped ~= 0 and DoesEntityExist(ped) and #(GetEntityCoords(ped) - cfg.center) <= (cfg.radius + 6.0) then
                notifyPlayer(sid, msg, kind)
            end
        end
    end
end

local function releaseStoreLock(storeId, lockKey, onlySrc)
    local st = storesState[storeId]
    if not st or not st.locks or not lockKey then return false end
    local entry = st.locks[lockKey]
    if not entry then return false end
    if onlySrc and entry.src ~= onlySrc then return false end
    st.locks[lockKey] = nil
    return true
end

local function isTargetAlreadyDone(st, lockKey)
    if not st or not lockKey then return false end
    local regKey = lockKey:match('^register:(.+)$')
    if regKey then
        return st.registersLooted[regKey] == true
    end
    if lockKey == 'alarm' then
        return st.alarmDisabled == true
    elseif lockKey == 'dvr' then
        return st.dvrWiped == true
    elseif lockKey == 'safe' then
        return st.safeCracked == true or st.safeState == 'open' or st.safeState == 'looted' or st.bombPlanted == true
    elseif lockKey == 'safe_cash' then
        return st.safeState ~= 'open' or st.safeLooted == true
    elseif lockKey == 'clerk_till' then
        return st.clerkEmptiedTill == true or (st.clerkState ~= 'hands_up' and st.clerkState ~= 'scared')
    elseif lockKey == 'counter_bag' then
        return st.counterBagReady ~= true
    elseif lockKey == 'clerk_tie' then
        return st.clerkState == 'tied' or st.clerkState == 'dead'
    elseif lockKey == 'clerk_code' then
        return st.codeDiscovered == true or st.safeCracked == true
    end
    local spotIdx = tonumber(lockKey:match('^note:(%d+)$'))
    if spotIdx then
        return st.searchedSpots[spotIdx] == true or st.codeDiscovered == true or st.safeCracked == true
    end
    local wKey = lockKey:match('^wallet:(.+)$')
    if wKey then
        return st.walletsLooted[wKey] == true
    end
    local shIdx = tonumber(lockKey:match('^shopper_tie:(%d+)$'))
    if shIdx then
        local ss = st.shopperStates[shIdx]
        return ss == 'tied' or ss == 'dead'
    end
    return false
end

RegisterNetEvent('gem_robbery:tryClaimLock', function(reqId, storeId, lockKey, durationMs)
    local src = source
    local st = ensureStore(storeId)
    if not st or st.closed or type(lockKey) ~= 'string' or lockKey == '' then
        TriggerClientEvent('gem_robbery:lockResult', src, reqId, false, 'unavailable')
        return
    end
    st.locks = st.locks or {}

    if isTargetAlreadyDone(st, lockKey) then
        TriggerClientEvent('gem_robbery:lockResult', src, reqId, false, 'done')
        return
    end

    local now = os.time()
    local existing = st.locks[lockKey]
    if existing and existing.src ~= src and existing.expiresAt and existing.expiresAt > now and GetPlayerPing(existing.src) > 0 then
        TriggerClientEvent('gem_robbery:lockResult', src, reqId, false, 'busy')
        return
    end

    local ttl = math.max(3, math.min(20, math.ceil((tonumber(durationMs) or 4000) / 1000) + 3))
    st.locks[lockKey] = {
        src       = src,
        expiresAt = now + ttl,
    }
    syncStore(storeId)
    TriggerClientEvent('gem_robbery:lockResult', src, reqId, true)
end)

RegisterNetEvent('gem_robbery:releaseLock', function(storeId, lockKey)
    if releaseStoreLock(storeId, lockKey, source) then
        syncStore(storeId)
    end
end)

-- =============================================================================
-- ewe-inventory DYNAMIC ITEM REGISTRATION & HELPERS
-- =============================================================================
local function registerRobberyItems()
    if GetResourceState('ewe-inventory') ~= 'started' then return end
    local ok, err = pcall(function()
        exports['ewe-inventory']:RegisterItem(Config.StickyBombItem or 'sticky_bomb', {
            Label       = 'Sticky Bomb',
            Description = 'Remote C4 explosive capable of blowing open safes.',
            Image       = 'https://cfx-nui-gem_shops/web/images/sticky_bomb.svg',
            Width       = 2,
            Height      = 1,
            Stackable   = true,
            MaxStack    = 5,
        })
        exports['ewe-inventory']:RegisterItem(Config.ZipTieItem or 'zip_tie', {
            Label       = 'Zip Ties',
            Description = 'Heavy-duty nylon ties to restrain clerks and witnesses.',
            Image       = 'https://cfx-nui-gem_shops/web/images/zip_tie.svg',
            Width       = 1,
            Height      = 1,
            Stackable   = true,
            MaxStack    = 10,
        })
    end)
    if not ok then
        print(('^3[gem_robbery]^7 Could not register robbery items in ewe-inventory: %s'):format(tostring(err)))
    end
end

CreateThread(function()
    Wait(500)
    registerRobberyItems()
end)

AddEventHandler('onResourceStart', function(res)
    if res == 'ewe-inventory' then
        SetTimeout(400, registerRobberyItems)
    elseif res == 'oxmysql' then
        SetTimeout(400, loadStoreLocks)
    end
end)

local function playerHasItem(src, item)
    if GetResourceState('ewe-inventory') ~= 'started' then return false end
    local ok, has = pcall(function()
        return exports['ewe-inventory']:HasItem(src, item, 1, nil, 'carried')
    end)
    return ok and has == true
end

local function consumeItem(src, item)
    if GetResourceState('ewe-inventory') ~= 'started' then return false end
    local okP, resP = pcall(function()
        return exports['ewe-inventory']:RemoveItem(src, item, 1, nil, 'pockets')
    end)
    if okP and resP == true then return true end

    local okB, resB = pcall(function()
        return exports['ewe-inventory']:RemoveItem(src, item, 1, nil, 'backpack')
    end)
    if okB and resB == true then return true end

    local okA, resA = pcall(function()
        return exports['ewe-inventory']:RemoveItem(src, item, 1)
    end)
    return okA and resA == true
end

local function playerHasStickyBomb(src)
    return playerHasItem(src, Config.StickyBombItem or 'sticky_bomb')
end

local function consumeStickyBomb(src)
    return consumeItem(src, Config.StickyBombItem or 'sticky_bomb')
end

local function playerHasZipTie(src)
    return playerHasItem(src, Config.ZipTieItem or 'zip_tie')
end

local function consumeZipTie(src)
    return consumeItem(src, Config.ZipTieItem or 'zip_tie')
end

local function sendGearStatus(src)
    if not src or src <= 0 then return end
    local hasBomb = playerHasStickyBomb(src)
    local hasZip  = playerHasZipTie(src)
    TriggerClientEvent('gem_robbery:stickyStatus', src, hasBomb)
    TriggerClientEvent('gem_robbery:gearStatus', src, hasBomb, hasZip)
end

local function sendStickyStatus(src)
    sendGearStatus(src)
end

local function grantCash(src, amount, reasonLabel)
    if amount <= 0 then return end
    local deposited = false
    if GetResourceState('ewe-inventory') == 'started' then
        local ok, res = pcall(function()
            return exports['ewe-inventory']:AddItem(src, 'cash', amount)
        end)
        deposited = (ok and res == true)
    end
    if deposited then
        notifyPlayer(src, ('+$%d (%s)'):format(amount, reasonLabel), 'success')
    else
        notifyPlayer(src, ('+$%d (%s — inventory not ready)'):format(amount, reasonLabel), 'warning')
    end
    print(('^2[gem_robbery]^7 Player %s looted $%d (%s | inv=%s)'):format(
        GetPlayerName(src) or tostring(src), amount, reasonLabel, tostring(deposited)
    ))
end

local function triggerStoreAlarm(src, storeId, reason, starsOverride)
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed then return end
    if st.alarmDisabled and not starsOverride then return end

    if not st.alarmTriggered then
        st.alarmTriggered = true
        st.active = true
        if st.clerkState == 'idle' or st.clerkState == 'alerted' then
            st.clerkState = 'scared'
        end
        syncStore(storeId)
        broadcastFx(storeId, 'alarm_triggered', { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z })
    end

    if GetResourceState('gem_police') == 'started' then
        exports.gem_police:ReportCrime(src, {
            type     = reason or 'STORE_ROBBERY_ALARM',
            stars    = starsOverride or 2,
            coords   = { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z },
            location = cfg.label,
            evidence = {
                cctv_local = (cfg.cctvType == 'local' and not st.dvrWiped),
                cctv_cloud = (cfg.cctvType == 'cloud'),
            },
        })
    end
end

-- =============================================================================
-- STORE RESET (RE-ROLLS SAFE CODE, UNLOCKS FRONT DOORS, RE-LOCKS STAFF DOOR)
-- =============================================================================
local function deleteNetPedSafe(netId)
    if not netId or netId == 0 then return end
    local ent = NetworkGetEntityFromNetworkId(netId)
    if ent and ent ~= 0 and DoesEntityExist(ent) then
        DeleteEntity(ent)
    end
end

local function despawnStoreNpcs(storeId)
    local oldNpcs = storeNpcs[storeId]
    if oldNpcs then
        deleteNetPedSafe(oldNpcs.clerkNet)
        deleteNetPedSafe(oldNpcs.guardNet)
        for _, sNet in pairs(oldNpcs.shoppers or {}) do
            deleteNetPedSafe(sNet)
        end
    end
    storeNpcs[storeId] = newNpcState()
    syncNpcs(storeId)
end

local function resetStore(storeId)
    local cfg = Config.Stores[storeId]
    if not cfg then return end

    despawnStoreNpcs(storeId)
    storesState[storeId]       = newStoreState(storeId)
    storeSecrets[storeId]      = rollStoreSecret(storeId)
    storeOccupants[storeId]    = {}
    storeIntimidation[storeId] = {}
    lastReopenSyncAt[storeId]  = nil
    removeStoreLock(storeId)
    syncStore(storeId)
    TriggerClientEvent('gem_robbery:syncBars', -1, storeId, {})
    if cfg.staffDoorId and GetResourceState('gem_accesscontrol') == 'started' then
        pcall(function() exports.gem_accesscontrol:SetDoorLocked(cfg.staffDoorId, true) end)
    end
    TriggerEvent('gem_robbery:storeReopened', storeId)
end

-- =============================================================================
-- HOOK INTO gem_accesscontrol: STAFF DOOR FORCE / LOCKPICK DETECTION
-- =============================================================================
local function findMatchingStoreForDoor(doorId, coords)
    for storeId, cfg in pairs(Config.Stores) do
        local matched = (cfg.staffDoorId and cfg.staffDoorId == doorId)
        if not matched and coords then
            local d = #(vector3(coords.x, coords.y, coords.z) - cfg.center)
            if d <= cfg.radius then matched = true end
        end
        if matched then
            return storeId, cfg
        end
    end
    return nil, nil
end

AddEventHandler('gem_accesscontrol:doorForced', function(src, doorId, coords)
    local storeId = findMatchingStoreForDoor(doorId, coords)
    if not storeId then return end
    local st = ensureStore(storeId)
    if st and not st.closed then
        st.active = true
        st.startReason = st.startReason or 'staff_door'
        st.closeAt = nil
        st.closeRemaining = 0
        if st.clerkState == 'idle' then
            st.clerkState = 'scared'
        end
        syncStore(storeId)
        if not st.alarmDisabled then
            triggerStoreAlarm(src, storeId, 'FORCED_STAFF_DOOR')
            notifyPlayer(src, 'Staff door forced open — store alarm triggered!', 'error')
        end
    end
end)

local function handleStaffDoorLockpickCheck(src, doorId, coords)
    local storeId = findMatchingStoreForDoor(doorId, coords)
    if not storeId then return end
    local st = ensureStore(storeId)
    if not st or st.closed then return end
    if st.clerkState == 'idle' then
        TriggerClientEvent('gem_robbery:checkClerkSawLockpick', src, storeId, coords)
    end
end

AddEventHandler('gem_accesscontrol:doorLockpickAttempt', handleStaffDoorLockpickCheck)
AddEventHandler('gem_accesscontrol:doorLockpicked', handleStaffDoorLockpickCheck)

RegisterNetEvent('gem_robbery:clerkSpottedLockpick', function(storeId)
    local src = source
    local st = ensureStore(storeId)
    if not st or st.closed or st.clerkState ~= 'idle' then return end

    st.active = true
    st.startReason = st.startReason or 'clerk_caught'
    st.closeAt = nil
    st.closeRemaining = 0
    st.clerkState = 'confronting'
    syncStore(storeId)
    notifyPlayer(src, 'The clerk spotted you picking the staff door! Hold them up before they hit the alarm!', 'error')

    SetTimeout(3500, function()
        local cur = storesState[storeId]
        if not cur or cur.closed or cur.clerkState ~= 'confronting' then return end
        if math.random() <= (Config.ClerkMeleeChance or 0.10) then
            cur.clerkState = 'armed'
            syncStore(storeId)
            notifyStoreCrew(storeId, 'The clerk grabbed a bat behind the counter!', 'error')
            if not cur.alarmDisabled then
                triggerStoreAlarm(src, storeId, 'CLERK_CAUGHT_LOCKPICK')
            end
        elseif not cur.alarmDisabled then
            triggerStoreAlarm(src, storeId, 'CLERK_CAUGHT_LOCKPICK')
            notifyStoreCrew(storeId, 'The clerk hit the silent panic button!', 'error')
        else
            cur.clerkState = 'calling_911'
            local intim = storeIntimidation[storeId] or {}
            storeIntimidation[storeId] = intim
            intim['clerk'] = {
                value      = 0.0,
                drainSec   = 10.0,
                aimedBy    = {},
                callEndsAt = GetGameTimer() + (Config.WitnessCallDurationMs or 6000),
                wasAimed   = false,
            }
            cur.npcBars = cur.npcBars or {}
            cur.npcBars['clerk'] = { v = 0.0, aimed = false, calling = true }
            syncStore(storeId)
            notifyStoreCrew(storeId, 'The clerk pulled out a phone to call 911 — aim at them!', 'error')
        end
    end)
end)

-- =============================================================================
-- NETWORKED NPC OWNERSHIP & PRESENCE TRACKING
-- =============================================================================
local function isNetEntityAlive(netId)
    if not netId or netId == 0 then return false end
    local ent = NetworkGetEntityFromNetworkId(netId)
    return ent ~= 0 and DoesEntityExist(ent)
end

RegisterNetEvent('gem_robbery:requestSync', function()
    local src = source
    local now = os.time()
    for _, st in pairs(storesState) do
        if st and st.closed and st.reopenAt then
            st.reopenRemaining = math.max(0, st.reopenAt - now)
        end
    end
    TriggerClientEvent('gem_robbery:syncAll', src, storesState, storeNpcs)
    sendStickyStatus(src)
end)

RegisterNetEvent('gem_robbery:requestStickyStatus', function()
    sendGearStatus(source)
end)

RegisterNetEvent('gem_robbery:requestGearStatus', function()
    sendGearStatus(source)
end)

RegisterNetEvent('gem_robbery:playerStorePresence', function(storeId, isInside)
    local src = source
    local cfg = Config.Stores[storeId]
    if not cfg then return end
    if not storeOccupants[storeId] then storeOccupants[storeId] = {} end
    local st = ensureStore(storeId)

    if isInside then
        storeOccupants[storeId][src] = true
        if st and st.closeAt and not st.closed then
            st.closeAt        = nil
            st.closeRemaining = 0
        end
    else
        storeOccupants[storeId][src] = nil
    end

    if st then
        local count = 0
        for sid in pairs(storeOccupants[storeId]) do
            if GetPlayerPing(sid) > 0 then
                count = count + 1
            else
                storeOccupants[storeId][sid] = nil
            end
        end
        st.occupantsCount = count
        if st.active and not st.closed then
            if count == 0 then
                if not st.closeAt then
                    st.closeAt = os.time() + (Config.ClosureDelaySec or 60)
                end
                st.closeRemaining = math.max(0, st.closeAt - os.time())
            else
                st.closeAt        = nil
                st.closeRemaining = 0
            end
        end
        syncStore(storeId)
    end
end)

RegisterNetEvent('gem_robbery:requestNpcSpawn', function(storeId)
    local src = source
    local st, npcs = ensureStore(storeId)
    if not st or not npcs or st.closed then return end

    if isNetEntityAlive(npcs.clerkNet) then
        TriggerClientEvent('gem_robbery:syncNpcs', src, storeId, npcs)
        return
    end
    if npcs.ownerSrc and npcs.ownerSrc ~= src and GetPlayerPing(npcs.ownerSrc) > 0 then
        return
    end

    npcs.ownerSrc = src
    TriggerClientEvent('gem_robbery:doSpawnNpcs', src, storeId)
end)

RegisterNetEvent('gem_robbery:registerNpcs', function(storeId, clerkNet, shopperNets, guardNet)
    local src = source
    local _, npcs = ensureStore(storeId)
    if not npcs or npcs.ownerSrc ~= src then return end
    npcs.clerkNet = clerkNet
    npcs.guardNet = (guardNet and guardNet ~= 0) and guardNet or nil
    npcs.shoppers = type(shopperNets) == 'table' and shopperNets or {}
    syncNpcs(storeId)
end)

AddEventHandler('playerDropped', function()
    local src = source
    for _, npcs in pairs(storeNpcs) do
        if npcs.ownerSrc == src then
            npcs.ownerSrc = nil
        end
    end
    for _, occ in pairs(storeOccupants) do
        occ[src] = nil
    end
    for storeId, st in pairs(storesState) do
        if st and st.locks then
            local cleared = false
            for k, entry in pairs(st.locks) do
                if entry.src == src then
                    st.locks[k] = nil
                    cleared = true
                end
            end
            if cleared then syncStore(storeId) end
        end
    end
end)

-- =============================================================================
-- 60-SECOND POST-ROBBERY STORE CLOSURE & AUTO-REOPEN LOOP
-- =============================================================================
CreateThread(function()
    while true do
        Wait(1000)
        local now = os.time()
        local onlinePeds = {}
        for _, rawId in ipairs(GetPlayers()) do
            local sid = tonumber(rawId)
            if sid and sid > 0 then
                local ped = GetPlayerPed(rawId)
                if ped and ped ~= 0 and DoesEntityExist(ped) then
                    onlinePeds[sid] = GetEntityCoords(ped)
                end
            end
        end

        for storeId, cfg in pairs(Config.Stores) do
            local st = ensureStore(storeId)
            local occ = storeOccupants[storeId] or {}
            local count = 0

            -- Reconcile reported interior occupants (clear only offline or far-away stale entries;
            -- NEVER treat sidewalk/parking lot outside front doors as "inside"!)
            for sid in pairs(occ) do
                local pPos = onlinePeds[sid]
                if pPos and #(pPos - cfg.center) <= 20.0 then
                    count = count + 1
                else
                    occ[sid] = nil
                end
            end

            local changed = (st.occupantsCount ~= count)
            st.occupantsCount = count

            -- Expire stale or disconnected co-op action locks cleanly
            if st.locks then
                for k, entry in pairs(st.locks) do
                    if not entry or (entry.expiresAt and now >= entry.expiresAt) or (entry.src and GetPlayerPing(entry.src) <= 0) then
                        st.locks[k] = nil
                        changed = true
                    end
                end
            end

            -- Clerk random timer after a front-door player enters the rear staff area while clerk is idle
            if st.clerkAlertAt and not st.closed then
                if st.clerkState ~= 'idle' then
                    st.clerkAlertAt        = nil
                    st.clerkAlertRemaining = 0
                    st.clerkAlertSrc       = nil
                    changed = true
                else
                    local aRem = math.max(0, st.clerkAlertAt - now)
                    if st.clerkAlertRemaining ~= aRem then
                        st.clerkAlertRemaining = aRem
                        changed = true
                    end
                    if now >= st.clerkAlertAt then
                        local alertSrc = st.clerkAlertSrc or 0
                        st.clerkAlertAt        = nil
                        st.clerkAlertRemaining = 0
                        st.clerkAlertSrc       = nil
                        st.clerkState          = 'alerted'
                        changed = false
                        syncStore(storeId)

                        if alertSrc > 0 and GetPlayerPing(alertSrc) > 0 then
                            notifyPlayer(alertSrc, 'The clerk noticed you in the staff area — police alerted and alarm tripped!', 'error')
                            if not st.alarmDisabled then
                                triggerStoreAlarm(alertSrc, storeId, 'CLERK_REAR_INTRUDER')
                            elseif GetResourceState('gem_police') == 'started' then
                                exports.gem_police:ReportCrime(alertSrc, {
                                    type     = 'CLERK_REAR_INTRUDER',
                                    stars    = 2,
                                    coords   = { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z },
                                    location = cfg.label,
                                    evidence = {
                                        cctv_local = (cfg.cctvType == 'local' and not st.dvrWiped),
                                        cctv_cloud = (cfg.cctvType == 'cloud'),
                                    },
                                })
                            end
                        else
                            if not st.alarmDisabled then
                                st.alarmTriggered = true
                                syncStore(storeId)
                                broadcastFx(storeId, 'alarm_triggered', { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z })
                            end
                        end
                    end
                end
            end

            if st.active and not st.closed then
                if count == 0 then
                    if not st.closeAt then
                        st.closeAt = now + (Config.ClosureDelaySec or 60)
                        changed = true
                    end
                    local rem = math.max(0, st.closeAt - now)
                    if st.closeRemaining ~= rem then
                        st.closeRemaining = rem
                        changed = true
                    end
                    if now >= st.closeAt then
                        local minLock = math.max(60, tonumber(Config.StoreLockMinSec) or 7200)
                        local maxLock = math.max(minLock, tonumber(Config.StoreLockMaxSec) or 14400)
                        local lockDur = math.random(minLock, maxLock)

                        st.active              = false
                        st.handsUp             = false
                        st.closed              = true
                        st.closeAt             = nil
                        st.closeRemaining      = 0
                        st.clerkAlertAt        = nil
                        st.clerkAlertRemaining = 0
                        st.clerkAlertSrc       = nil
                        st.alarmTriggered      = false
                        st.lockedAt            = now
                        st.lockDurationSec     = lockDur
                        st.reopenAt            = now + lockDur
                        st.reopenRemaining     = lockDur
                        st.npcBars             = {}
                        storeIntimidation[storeId] = {}
                        lastReopenSyncAt[storeId] = now
                        changed = false

                        persistStoreLock(storeId, st.reopenAt, now, lockDur, 'robbery_completed')
                        despawnStoreNpcs(storeId)
                        syncStore(storeId)
                        TriggerClientEvent('gem_robbery:syncBars', -1, storeId, {})
                        TriggerClientEvent('gem_robbery:storeClosed', -1, storeId)
                        TriggerEvent('gem_robbery:storeClosed', storeId, st.reopenAt, lockDur)
                        if cfg.staffDoorId and GetResourceState('gem_accesscontrol') == 'started' then
                            pcall(function() exports.gem_accesscontrol:SetDoorLocked(cfg.staffDoorId, true) end)
                        end
                        print(('^3[gem_robbery]^7 Store closed due to incident: %s (SQL locked for %s)'):format(
                            storeId, formatDurationHms(lockDur)
                        ))
                    end
                else
                    if st.closeAt ~= nil or st.closeRemaining ~= 0 then
                        st.closeAt = nil
                        st.closeRemaining = 0
                        changed = true
                    end
                end
            elseif st.closed and st.reopenAt then
                local rem = math.max(0, st.reopenAt - now)
                st.reopenRemaining = rem
                if now >= st.reopenAt then
                    changed = false
                    resetStore(storeId)
                    print(('^2[gem_robbery]^7 Store reopened after IRL cooldown: %s'):format(storeId))
                elseif (now - (lastReopenSyncAt[storeId] or 0)) >= 30 then
                    lastReopenSyncAt[storeId] = now
                    changed = true
                end
            end

            if changed then
                syncStore(storeId)
            end
        end
    end
end)

-- =============================================================================
-- SERVER-AUTHORITATIVE NPC INTIMIDATION BARS, PANIC, 911 CALLS & KILLS
-- =============================================================================
local function getNpcPersonalityCfg(storeId, npcKey)
    local st = storesState[storeId]
    local trait = st and st.npcPersonalities and st.npcPersonalities[npcKey] or 'nervous'
    local pool = Config.NpcPersonalities or {}
    return pool[trait] or { drainMult = 1.0, meleeMult = 1.0, phoneMult = 1.0 }, trait
end

local function rollDrainSec(storeId, npcKey, isClerk)
    local lo = isClerk and (Config.ClerkDrainMinSec or 6) or (Config.ShopperDrainMinSec or 7)
    local hi = isClerk and (Config.ClerkDrainMaxSec or 14) or (Config.ShopperDrainMaxSec or 15)
    if hi < lo then hi = lo end
    local pCfg = getNpcPersonalityCfg(storeId, npcKey)
    local mult = pCfg.drainMult or 1.0
    return (lo + math.random() * (hi - lo)) * mult
end

local function isBarEligibleState(state)
    return state == 'hands_up' or state == 'scared' or state == 'calling_911'
end

local function ensureIntimEntry(storeId, npcKey, isClerk, initialValue)
    local intim = storeIntimidation[storeId]
    if not intim then
        intim = {}
        storeIntimidation[storeId] = intim
    end
    local entry = intim[npcKey]
    if not entry then
        entry = {
            value      = initialValue or 1.0,
            drainSec   = rollDrainSec(storeId, npcKey, isClerk),
            aimedBy    = {},
            callEndsAt = nil,
            wasAimed   = false,
        }
        intim[npcKey] = entry
    end
    return entry
end

local function pickStoreRobberSrc(storeId)
    local cfg = Config.Stores[storeId]
    local occ = storeOccupants[storeId] or {}
    for sid in pairs(occ) do
        if GetPlayerPing(sid) > 0 then return sid end
    end
    if cfg then
        for _, rawId in ipairs(GetPlayers()) do
            local sid = tonumber(rawId)
            if sid and sid > 0 then
                local ped = GetPlayerPed(rawId)
                if ped and ped ~= 0 and DoesEntityExist(ped) and #(GetEntityCoords(ped) - cfg.center) <= (cfg.radius + 10.0) then
                    return sid
                end
            end
        end
    end
    local st = storesState[storeId]
    if st and st.lastRobberSrc and GetPlayerPing(st.lastRobberSrc) > 0 then
        return st.lastRobberSrc
    end
    return 0
end

local function broadcastStoreBars(storeId, bars)
    local cfg = Config.Stores[storeId]
    if not cfg then return end
    local occ = storeOccupants[storeId] or {}
    local sent = {}
    for sid in pairs(occ) do
        if GetPlayerPing(sid) > 0 then
            sent[sid] = true
            TriggerClientEvent('gem_robbery:syncBars', sid, storeId, bars)
        end
    end
    for _, rawId in ipairs(GetPlayers()) do
        local sid = tonumber(rawId)
        if sid and not sent[sid] then
            local ped = GetPlayerPed(rawId)
            if ped and ped ~= 0 and DoesEntityExist(ped) and #(GetEntityCoords(ped) - cfg.center) <= (cfg.radius + 10.0) then
                TriggerClientEvent('gem_robbery:syncBars', sid, storeId, bars)
            end
        end
    end
end

local function dispatchPhonePolice(storeId, reasonType, coordsOverride)
    local cfg = Config.Stores[storeId]
    local st = storesState[storeId]
    if not cfg or not st then return end
    local robberSrc = pickStoreRobberSrc(storeId)
    if robberSrc <= 0 or GetResourceState('gem_police') ~= 'started' then return end
    local c = coordsOverride or { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z }
    exports.gem_police:ReportCrime(robberSrc, {
        type     = reasonType or 'EYEWITNESS_911',
        stars    = 2,
        coords   = c,
        location = cfg.label,
        evidence = {
            clothing   = true,
            cctv_local = (cfg.cctvType == 'local' and not st.dvrWiped),
            cctv_cloud = (cfg.cctvType == 'cloud'),
        },
    })
end

RegisterNetEvent('gem_robbery:updateAim', function(storeId, aimedMap, warningShot)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed or not st.active then return end
    st.lastRobberSrc = src

    local nowMs = GetGameTimer()
    local intim = storeIntimidation[storeId]
    local map = type(aimedMap) == 'table' and aimedMap or {}

    -- Track clerk aim
    if isBarEligibleState(st.clerkState) then
        local e = ensureIntimEntry(storeId, 'clerk', true, 1.0)
        if map['clerk'] == true then
            e.aimedBy[src] = nowMs + 850
        else
            e.aimedBy[src] = nil
        end
    end

    -- Track shopper aim
    for idx in ipairs(cfg.shoppers or {}) do
        local key = 'shopper_' .. idx
        local ss = st.shopperStates[idx]
        if isBarEligibleState(ss) then
            local e = ensureIntimEntry(storeId, key, false, 1.0)
            if map[key] == true then
                e.aimedBy[src] = nowMs + 850
            else
                e.aimedBy[src] = nil
            end
        end
    end

    -- Warning shot inside the store spikes intimidation & interrupts active 911 calls
    if warningShot == true then
        local boost = Config.BarWarningShotBoost or 0.35
        local interrupted = false
        for key, e in pairs(intim) do
            e.value = math.min(1.0, (e.value or 0.0) + boost)
            if e.callEndsAt then
                e.callEndsAt = nil
                if key == 'clerk' and st.clerkState == 'calling_911' then
                    st.clerkState = 'hands_up'
                    interrupted = true
                else
                    local sIdx = tonumber(key:match('^shopper_(%d+)$'))
                    if sIdx and st.shopperStates[sIdx] == 'calling_911' then
                        st.shopperStates[sIdx] = 'hands_up'
                        interrupted = true
                    end
                end
            end
        end
        if interrupted then
            syncStore(storeId)
            notifyStoreCrew(storeId, 'Warning shot interrupted a 911 call!', 'success')
        end
    end
end)

RegisterNetEvent('gem_robbery:npcKilled', function(storeId, npcKey, isSilenced, isFirearm, npcCoords)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed or not npcKey then return end
    st.lastRobberSrc = src

    local newlyDead = false
    if npcKey == 'clerk' then
        if st.clerkState ~= 'dead' then
            st.clerkState          = 'dead'
            st.clerkAlertAt        = nil
            st.clerkAlertRemaining = 0
            st.clerkAlertSrc       = nil
            newlyDead = true
        end
    else
        local idx = tonumber(tostring(npcKey):match('^shopper_(%d+)$'))
        if idx and st.shopperStates[idx] ~= 'dead' then
            st.shopperStates[idx] = 'dead'
            newlyDead = true
        end
    end
    if not newlyDead then return end

    st.active = true
    st.closeAt = nil
    st.closeRemaining = 0
    if storeIntimidation[storeId] then
        storeIntimidation[storeId][npcKey] = nil
    end
    if st.npcBars then
        st.npcBars[npcKey] = nil
    end

    syncStore(storeId)
    broadcastStoreBars(storeId, st.npcBars or {})

    -- Killing with an unsilenced firearm has a chance to alert police (does NOT trip store alarm!)
    if isFirearm == true and isSilenced ~= true then
        if math.random() <= (Config.UnsilencedKillAlertChance or 0.55) then
            local c = (type(npcCoords) == 'table' and npcCoords.x) and npcCoords
                or { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z }
            if GetResourceState('gem_police') == 'started' then
                exports.gem_police:ReportCrime(src, {
                    type     = 'SHOTS_FIRED_STORE',
                    stars    = 2,
                    coords   = c,
                    location = cfg.label,
                    evidence = {
                        weapon     = true,
                        cctv_local = (cfg.cctvType == 'local' and not st.dvrWiped),
                        cctv_cloud = (cfg.cctvType == 'cloud'),
                    },
                })
            end
            notifyStoreCrew(storeId, 'Loud gunshots were heard outside — police have been notified!', 'error')
        end
    end
end)

-- 250ms server intimidation tick (0 work when no robbery is active!)
CreateThread(function()
    local lastTickMs = GetGameTimer()
    while true do
        local anyActive = false
        for _, st in pairs(storesState) do
            if st and st.active and not st.closed then
                anyActive = true
                break
            end
        end

        if not anyActive then
            Wait(500)
            lastTickMs = GetGameTimer()
        else
            Wait(250)
            local nowMs = GetGameTimer()
            local dt = math.max(0.05, math.min(1.0, (nowMs - lastTickMs) / 1000.0))
            lastTickMs = nowMs
            local refillRate = Config.BarRefillRate or 0.45

            for storeId, cfg in pairs(Config.Stores) do
                local st = storesState[storeId]
                if st and st.active and not st.closed then
                    local intim = storeIntimidation[storeId]
                    if not intim then
                        intim = {}
                        storeIntimidation[storeId] = intim
                    end
                    local nextBars = {}
                    local stateChanged = false

                    local function tickNpc(key, state, isClerk, shopperIdx)
                        if not isBarEligibleState(state) then
                            intim[key] = nil
                            return
                        end

                        local e = ensureIntimEntry(storeId, key, isClerk, 1.0)
                        local isAimed = false
                        for sid, exp in pairs(e.aimedBy) do
                            if exp > nowMs and GetPlayerPing(sid) > 0 then
                                isAimed = true
                            else
                                e.aimedBy[sid] = nil
                            end
                        end

                        if isAimed then
                            if not e.wasAimed then
                                e.drainSec = rollDrainSec(storeId, key, isClerk)
                            end
                            e.wasAimed = true
                            e.value = math.min(1.0, e.value + refillRate * dt)

                            if state == 'calling_911' then
                                e.callEndsAt = nil
                                e.value = math.max(e.value, 0.55)
                                if isClerk then
                                    st.clerkState = 'hands_up'
                                else
                                    st.shopperStates[shopperIdx] = 'hands_up'
                                end
                                stateChanged = true
                                notifyStoreCrew(storeId, 'Interrupted 911 call!', 'success')
                            end
                        else
                            e.wasAimed = false
                            if state == 'calling_911' then
                                e.value = 0.0
                                if e.callEndsAt and nowMs >= e.callEndsAt then
                                    e.callEndsAt = nil
                                    intim[key] = nil
                                    if isClerk then
                                        st.clerkState = 'reported'
                                        notifyStoreCrew(storeId, 'The clerk called 911 — police are on the way!', 'error')
                                        dispatchPhonePolice(storeId, 'CLERK_911_CALL')
                                    else
                                        st.shopperStates[shopperIdx] = 'reported'
                                        notifyStoreCrew(storeId, 'A witness called 911 — police are on the way!', 'error')
                                        dispatchPhonePolice(storeId, 'EYEWITNESS_911')
                                    end
                                    stateChanged = true
                                    return
                                end
                            else
                                e.value = math.max(0.0, e.value - (dt / math.max(2.0, e.drainSec)))
                                if e.value <= 0.0 then
                                    if isClerk then
                                        -- Shopkeeper drained: panic button ONLY if alarm is still active!
                                        local pCfg = getNpcPersonalityCfg(storeId, key)
                                        local alarmActiveNow = (not st.alarmDisabled and not st.alarmTriggered)
                                        if alarmActiveNow and math.random() <= (Config.ClerkPanicChance or 0.65) then
                                            local rSrc = pickStoreRobberSrc(storeId)
                                            e.value    = 0.50
                                            e.drainSec = rollDrainSec(storeId, key, true)
                                            st.clerkState = 'scared'
                                            stateChanged = true
                                            triggerStoreAlarm(rSrc, storeId, 'CLERK_PANIC_BUTTON')
                                            notifyStoreCrew(storeId, 'The clerk hit the silent panic button!', 'error')
                                        else
                                            -- Alarm disabled (or panic missed): personality-weighted melee / phone / cower
                                            local roll = math.random()
                                            local meleeCh = math.min(0.28, (Config.ClerkMeleeChance or 0.10) * (pCfg.meleeMult or 1.0))
                                            local phoneCh = math.min(0.65, (Config.ClerkPhoneChance or 0.35) * (pCfg.phoneMult or 1.0))
                                            if roll <= meleeCh then
                                                st.clerkState = 'armed'
                                                intim[key] = nil
                                                stateChanged = true
                                                notifyStoreCrew(storeId, 'The clerk grabbed a bat from behind the counter!', 'error')
                                                return
                                            elseif not st.alarmTriggered and roll <= (meleeCh + phoneCh) then
                                                st.clerkState = 'calling_911'
                                                e.callEndsAt  = nowMs + (Config.WitnessCallDurationMs or 6000)
                                                e.value       = 0.0
                                                stateChanged  = true
                                                notifyStoreCrew(storeId, 'The clerk is pulling a phone to call 911 — aim at them!', 'error')
                                            else
                                                -- Cowering in fear: re-roll a random drain window
                                                st.clerkState = 'scared'
                                                e.value       = 0.45
                                                e.drainSec    = rollDrainSec(storeId, key, true)
                                                stateChanged  = true
                                            end
                                        end
                                    else
                                        -- Shopper drained: personality-weighted phone call vs panicked cower
                                        local pCfg = getNpcPersonalityCfg(storeId, key)
                                        if math.random() <= math.min(0.95, 0.72 * (pCfg.phoneMult or 1.0)) then
                                            st.shopperStates[shopperIdx] = 'calling_911'
                                            e.callEndsAt = nowMs + (Config.WitnessCallDurationMs or 6000)
                                            e.value      = 0.0
                                            stateChanged = true
                                            notifyStoreCrew(storeId, 'A shopper pulled out a phone to call 911 — aim at them!', 'error')
                                        else
                                            e.value    = 0.40
                                            e.drainSec = rollDrainSec(storeId, key, false)
                                        end
                                    end
                                end
                            end
                        end

                        local curState = isClerk and st.clerkState or st.shopperStates[shopperIdx]
                        if isBarEligibleState(curState) then
                            local roundedV = math.floor((e.value or 0.0) * 1000 + 0.5) / 1000
                            nextBars[key] = {
                                v       = roundedV,
                                aimed   = isAimed,
                                calling = (curState == 'calling_911'),
                                low     = (not isAimed and roundedV > 0.0 and roundedV <= (Config.NerveTelegraphThreshold or 0.35)),
                            }
                        end
                    end

                    tickNpc('clerk', st.clerkState, true, nil)
                    for idx in ipairs(cfg.shoppers or {}) do
                        tickNpc('shopper_' .. idx, st.shopperStates[idx], false, idx)
                    end

                    st.npcBars = nextBars
                    if stateChanged then
                        syncStore(storeId)
                    end
                    broadcastStoreBars(storeId, nextBars)
                end
            end
        end
    end
end)

-- =============================================================================
-- SYNCED ROBBERY ACTIONS
-- =============================================================================
RegisterNetEvent('gem_robbery:startRobbery', function(storeId, reason, enteredFromFront)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed then return end
    st.lastRobberSrc = src
    local allowedReasons = {
        weapon       = true,
        register     = true,
        rear_entry   = true,
        staff_door   = true,
        clerk_caught = true,
    }
    local cleanReason = allowedReasons[reason] and reason or 'weapon'
    local changed = false
    if not st.active then
        st.active         = true
        st.startReason    = cleanReason
        st.closeAt        = nil
        st.closeRemaining = 0
        if cleanReason == 'weapon' or cleanReason == 'register' then
            if st.clerkState == 'idle' then
                st.clerkState = 'scared'
                ensureIntimEntry(storeId, 'clerk', true, 0.85)
            end
            for idx in ipairs(cfg.shoppers or {}) do
                if not st.shopperStates[idx] or st.shopperStates[idx] == 'idle' then
                    st.shopperStates[idx] = 'hands_up'
                    ensureIntimEntry(storeId, 'shopper_' .. idx, false, 0.85)
                end
            end
        end
        changed = true
        TriggerEvent('gem_robbery:robberyStarted', storeId, cleanReason, src)
    elseif cleanReason == 'weapon' or cleanReason == 'register' then
        -- Gun drawn or till cracked inside after stealth rear_entry -> alert clerk & shoppers into holdup!
        if st.clerkState == 'idle' then
            st.clerkState = 'scared'
            ensureIntimEntry(storeId, 'clerk', true, 0.85)
            changed = true
        end
        for idx in ipairs(cfg.shoppers or {}) do
            if not st.shopperStates[idx] or st.shopperStates[idx] == 'idle' then
                st.shopperStates[idx] = 'hands_up'
                ensureIntimEntry(storeId, 'shopper_' .. idx, false, 0.85)
                changed = true
            end
        end
    end
    -- Front-door player slipped into staff area while clerk is still idle -> random detection timer!
    if cleanReason == 'rear_entry' and enteredFromFront == true and st.clerkState == 'idle' and not st.clerkAlertAt then
        local minS = Config.ClerkRearNoticeMinSec or 2
        local maxS = Config.ClerkRearNoticeMaxSec or 5
        local delay = math.random(minS, maxS)
        st.clerkAlertAt        = os.time() + delay
        st.clerkAlertRemaining = delay
        st.clerkAlertSrc       = src
        changed = true
    end
    if changed then
        syncStore(storeId)
    end
end)

RegisterNetEvent('gem_robbery:holdupStore', function(storeId)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed then return end
    st.lastRobberSrc = src
    local changed = false
    if not st.handsUp then
        st.handsUp        = true
        st.active         = true
        st.startReason    = st.startReason or 'weapon'
        st.closeAt        = nil
        st.closeRemaining = 0
        changed = true
    end
    if st.clerkState == 'idle' or st.clerkState == 'scared' or st.clerkState == 'confronting' or st.clerkState == 'alerted' then
        st.clerkState          = 'hands_up'
        st.clerkAlertAt        = nil
        st.clerkAlertRemaining = 0
        st.clerkAlertSrc       = nil
        ensureIntimEntry(storeId, 'clerk', true, 1.0)
        changed = true
    end
    for idx in ipairs(cfg.shoppers or {}) do
        if not st.shopperStates[idx] or st.shopperStates[idx] == 'idle' or st.shopperStates[idx] == 'scared' then
            st.shopperStates[idx] = 'hands_up'
            ensureIntimEntry(storeId, 'shopper_' .. idx, false, 1.0)
            changed = true
        end
    end
    if changed then
        syncStore(storeId)
    end
end)

RegisterNetEvent('gem_robbery:zipTieNpc', function(storeId, npcKey)
    local src = source
    local st = ensureStore(storeId)
    if not st or st.closed or not npcKey then return end
    if not consumeZipTie(src) then
        sendGearStatus(src)
        notifyPlayer(src, 'You need zip ties to restrain them.', 'error')
        return
    end

    if npcKey == 'clerk' then
        st.clerkState = 'tied'
        releaseStoreLock(storeId, 'clerk_tie')
    else
        local idx = tonumber(tostring(npcKey):match('^shopper_(%d+)$'))
        if idx then
            st.shopperStates[idx] = 'tied'
            releaseStoreLock(storeId, 'shopper_tie:' .. idx)
        end
    end
    if storeIntimidation[storeId] then
        storeIntimidation[storeId][npcKey] = nil
    end
    if st.npcBars then
        st.npcBars[npcKey] = nil
    end
    st.active = true
    st.closeAt = nil
    syncStore(storeId)
    broadcastStoreBars(storeId, st.npcBars or {})
    sendGearStatus(src)
    local cfg = Config.Stores[storeId]
    if cfg then
        broadcastFx(storeId, 'npc_tied', { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z })
    end
    notifyPlayer(src, 'Restrained with zip ties.', 'success')
end)

RegisterNetEvent('gem_robbery:clerkEmptyTill', function(storeId, preferredRegKey)
    local src = source
    local st = ensureStore(storeId)
    releaseStoreLock(storeId, 'clerk_till')
    if not st or st.closed or st.clerkEmptiedTill or (st.clerkState ~= 'hands_up' and st.clerkState ~= 'scared') then return end
    if preferredRegKey and st.registersLooted[preferredRegKey] then
        notifyPlayer(src, 'That register is already empty.', 'info')
        return
    end
    st.clerkEmptiedTill = true
    st.active = true
    st.closeAt = nil

    if preferredRegKey and not st.registersLooted[preferredRegKey] then
        st.registersLooted[preferredRegKey] = true
        releaseStoreLock(storeId, 'register:' .. preferredRegKey)
    end

    local pay = math.random(Config.Payouts.register.min, Config.Payouts.register.max)
    st.counterBagReady = true
    st.counterBagValue = pay
    syncStore(storeId)

    local cfg = Config.Stores[storeId]
    if cfg then
        broadcastFx(storeId, 'clerk_cash_bag', { x = cfg.clerkPos.x, y = cfg.clerkPos.y, z = cfg.clerkPos.z })
    end
    notifyPlayer(src, 'The clerk dropped the cash bag on the counter — grab it!', 'success')
    notifyStoreCrew(storeId, 'Clerk dropped a cash bag on the counter!', 'success', src)
end)

RegisterNetEvent('gem_robbery:grabCounterBag', function(storeId)
    local src = source
    local st = ensureStore(storeId)
    releaseStoreLock(storeId, 'counter_bag')
    if not st or st.closed or not st.counterBagReady then return end

    local pay = tonumber(st.counterBagValue) or math.random(Config.Payouts.register.min, Config.Payouts.register.max)
    st.counterBagReady = false
    st.counterBagValue = 0
    st.active = true
    st.closeAt = nil
    syncStore(storeId)
    grantCash(src, pay, 'Counter Cash Bag')
end)

RegisterNetEvent('gem_robbery:clerkReact', function(storeId, action)
    local src = source
    local st = ensureStore(storeId)
    if not st or st.closed or st.clerkState ~= 'hands_up' then return end
    if action == 'pull_gun' then
        st.clerkState = 'armed'
        syncStore(storeId)
        notifyPlayer(src, 'The clerk pulled a hidden weapon!', 'error')
    elseif action == 'panic' then
        triggerStoreAlarm(src, storeId, 'CLERK_PANIC_BUTTON')
    end
end)

RegisterNetEvent('gem_robbery:setShopperState', function(storeId, idx, nextState)
    local st = ensureStore(storeId)
    if not st or st.closed or not idx then return end
    local allowed = {
        hands_up    = true,
        fleeing     = true,
        calling_911 = true,
        hero        = true,
        dead        = true,
    }
    if not allowed[nextState] then return end
    local cur = st.shopperStates[idx]
    if cur == 'tied' or cur == 'reported' or cur == 'dead' then return end
    st.shopperStates[idx] = nextState
    syncStore(storeId)
end)

RegisterNetEvent('gem_robbery:witnessReport911', function(storeId, idx, witnessCoords, evData)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed or not idx then return end
    local cur = st.shopperStates[idx]
    if cur == 'tied' or cur == 'reported' or cur == 'dead' then return end
    st.shopperStates[idx] = 'reported'
    syncStore(storeId)

    local c = (type(witnessCoords) == 'table' and witnessCoords.x) and witnessCoords
        or { x = cfg.center.x, y = cfg.center.y, z = cfg.center.z }

    if GetResourceState('gem_police') == 'started' then
        exports.gem_police:ReportCrime(src, {
            type     = 'EYEWITNESS_911',
            stars    = 2,
            coords   = c,
            location = cfg.label,
            evidence = type(evData) == 'table' and evData or { clothing = true },
        })
    end
    notifyPlayer(src, 'A witness called 911 — police are responding!', 'error')
end)

RegisterNetEvent('gem_robbery:triggerAlarm', function(storeId, reason)
    triggerStoreAlarm(source, storeId, reason)
end)

RegisterNetEvent('gem_robbery:disableAlarm', function(storeId)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    releaseStoreLock(storeId, 'alarm')
    if not st or not cfg or st.closed or st.alarmDisabled then return end
    st.alarmDisabled = true
    syncStore(storeId)
    broadcastFx(storeId, 'alarm_disabled', { x = cfg.alarmPos.x, y = cfg.alarmPos.y, z = cfg.alarmPos.z })
    notifyPlayer(src, 'Alarm panel disabled — store is silent.', 'success')
    notifyStoreCrew(storeId, 'Partner disabled the store alarm.', 'success', src)
end)

RegisterNetEvent('gem_robbery:disableCamera', function(storeId, camIdx)
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed or not camIdx or st.disabledCams[camIdx] then return end
    st.disabledCams[camIdx] = true
    syncStore(storeId)
    local camCfg = cfg.cameras and cfg.cameras[camIdx]
    local c = camCfg and camCfg.pos or cfg.center
    broadcastFx(storeId, 'cam_broken', { x = c.x, y = c.y, z = c.z })
end)

RegisterNetEvent('gem_robbery:markCctvRecorded', function(storeId)
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    if not st or not cfg or st.closed or st.dvrWiped or st.cctvRecorded then return end
    st.cctvRecorded = true
    syncStore(storeId)
end)

RegisterNetEvent('gem_robbery:wipeDvr', function(storeId)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    releaseStoreLock(storeId, 'dvr')
    if not st or not cfg or st.closed then return end
    if cfg.cctvType == 'cloud' then
        notifyPlayer(src, 'CCTV is cloud-backed — footage cannot be wiped locally.', 'warning')
        return
    end
    if st.dvrWiped then return end
    st.dvrWiped = true
    syncStore(storeId)
    broadcastFx(storeId, 'dvr_wiped', { x = cfg.dvrFallbackPos.x, y = cfg.dvrFallbackPos.y, z = cfg.dvrFallbackPos.z })
    notifyPlayer(src, 'CCTV footage wiped from DVR.', 'success')
    notifyStoreCrew(storeId, 'Partner wiped the CCTV DVR footage.', 'success', src)
end)

RegisterNetEvent('gem_robbery:lootRegister', function(storeId, regKey)
    local src = source
    local st = ensureStore(storeId)
    if regKey then releaseStoreLock(storeId, 'register:' .. tostring(regKey)) end
    if not st or st.closed or not regKey or st.registersLooted[regKey] then return end
    st.registersLooted[regKey] = true
    st.active = true
    st.closeAt = nil
    syncStore(storeId)

    local pay = math.random(Config.Payouts.register.min, Config.Payouts.register.max)
    grantCash(src, pay, 'Cash Register')
    if not st.alarmDisabled then
        triggerStoreAlarm(src, storeId, 'CASH_REGISTER_ALARM')
    end
end)

RegisterNetEvent('gem_robbery:searchCodeSpot', function(storeId, spotIdx)
    local src = source
    local st, _, secret = ensureStore(storeId)
    if spotIdx then releaseStoreLock(storeId, 'note:' .. tostring(spotIdx)) end
    if not st or st.closed or not spotIdx or st.searchedSpots[spotIdx] then return end
    st.searchedSpots[spotIdx] = true
    st.active = true
    st.closeAt = nil

    if spotIdx == secret.noteSpotIdx and not st.codeDiscovered then
        st.codeDiscovered = true
        st.knownCode = secret.safeCode
        syncStore(storeId)
        notifyPlayer(src, ('Found a sticky note — Safe Code: %s'):format(secret.safeCode), 'success')
        notifyStoreCrew(storeId, ('Partner found the Safe Code: %s'):format(secret.safeCode), 'success', src)
    else
        syncStore(storeId)
        notifyPlayer(src, 'Nothing useful here.', 'info')
    end
end)

RegisterNetEvent('gem_robbery:demandSafeCode', function(storeId)
    local src = source
    local st, _, secret = ensureStore(storeId)
    releaseStoreLock(storeId, 'clerk_code')
    if not st or st.closed then return end
    if not st.handsUp and st.clerkState ~= 'scared' and st.clerkState ~= 'tied' then
        notifyPlayer(src, 'Aim a weapon at the clerk first.', 'warning')
        return
    end
    if st.codeDiscovered and st.knownCode then
        notifyPlayer(src, ('Clerk: "I already told you — it\'s %s!"'):format(st.knownCode), 'info')
        return
    end

    local guaranteed = (secret.noteSpotIdx == nil) or (st.clerkThreatened == true)
    if guaranteed or math.random() <= (Config.ClerkCodeChance or 0.75) then
        st.codeDiscovered = true
        st.knownCode = secret.safeCode
        st.clerkThreatened = true
        syncStore(storeId)
        notifyPlayer(src, ('Clerk: "Okay, okay! The code is %s, just don\'t shoot!"'):format(secret.safeCode), 'success')
        notifyStoreCrew(storeId, ('Partner got the Safe Code from the clerk: %s'):format(secret.safeCode), 'success', src)
    else
        st.clerkThreatened = true
        syncStore(storeId)
        notifyPlayer(src, 'Clerk: "I don\'t remember! Please!" (Threaten again)', 'warning')
    end
end)

RegisterNetEvent('gem_robbery:trySafeCode', function(storeId, enteredCode)
    local src = source
    local st, _, secret = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    releaseStoreLock(storeId, 'safe')
    if not st or not cfg or st.closed or st.safeCracked or st.bombPlanted then return end

    local clean = tostring(enteredCode or ''):gsub('%s+', '')
    if clean ~= secret.safeCode then
        notifyPlayer(src, 'Wrong safe code!', 'error')
        TriggerClientEvent('gem_robbery:safeCodeResult', src, storeId, false)
        broadcastFx(storeId, 'safe_code_wrong', { x = cfg.safePos.x, y = cfg.safePos.y, z = cfg.safePos.z })
        if not st.alarmDisabled then
            triggerStoreAlarm(src, storeId, 'SAFE_BREACH_ALARM')
        end
        return
    end

    st.safeState   = 'open'
    st.safeCracked = true
    st.safeLooted  = false
    st.active      = true
    st.closeAt     = nil
    st.closeRemaining = 0
    syncStore(storeId)
    TriggerClientEvent('gem_robbery:safeCodeResult', src, storeId, true)
    broadcastFx(storeId, 'safe_opened', { x = cfg.safePos.x, y = cfg.safePos.y, z = cfg.safePos.z })
    notifyPlayer(src, 'Safe unlocked — grab the cash inside!', 'success')
    notifyStoreCrew(storeId, 'Partner unlocked the safe!', 'success', src)

    if not st.alarmDisabled then
        triggerStoreAlarm(src, storeId, 'SAFE_BREACH_ALARM')
    end
end)

RegisterNetEvent('gem_robbery:plantStickyBomb', function(storeId)
    local src = source
    local st = ensureStore(storeId)
    local cfg = Config.Stores[storeId]
    releaseStoreLock(storeId, 'safe')
    if not st or not cfg or st.closed or st.safeCracked or st.bombPlanted then return end

    if not consumeStickyBomb(src) then
        sendStickyStatus(src)
        notifyPlayer(src, 'You need a sticky bomb to blow this safe.', 'error')
        return
    end

    st.bombPlanted = true
    st.active = true
    st.closeAt = nil
    st.closeRemaining = 0
    syncStore(storeId)
    sendStickyStatus(src)
    broadcastFx(storeId, 'bomb_planted', { x = cfg.safePos.x, y = cfg.safePos.y, z = cfg.safePos.z })
    notifyPlayer(src, 'Sticky bomb planted — clear the room! (5s)', 'warning')
    notifyStoreCrew(storeId, 'Partner planted a sticky bomb on the safe — clear out! (5s)', 'warning', src)

    SetTimeout(5000, function()
        local curSt = storesState[storeId]
        if not curSt or not curSt.bombPlanted then return end

        broadcastFx(storeId, 'bomb_detonated', { x = cfg.safePos.x, y = cfg.safePos.y, z = cfg.safePos.z })
        curSt.bombPlanted   = false
        curSt.safeState     = 'open'
        curSt.safeCracked   = true
        curSt.safeLooted    = false
        curSt.alarmDisabled = false
        syncStore(storeId)

        triggerStoreAlarm(src, storeId, 'SAFE_EXPLOSION', 3)
        if GetPlayerPing(src) > 0 then
            notifyPlayer(src, 'Safe blown open — grab the cash inside!', 'success')
        end
    end)
end)

RegisterNetEvent('gem_robbery:grabSafeCash', function(storeId)
    local src = source
    local st = ensureStore(storeId)
    releaseStoreLock(storeId, 'safe_cash')
    if not st or st.closed or st.safeState ~= 'open' or st.safeLooted then return end

    st.safeState  = 'looted'
    st.safeLooted = true
    st.active     = true
    st.closeAt    = nil
    st.closeRemaining = 0
    syncStore(storeId)

    local pay = math.random(Config.Payouts.safe.min, Config.Payouts.safe.max)
    grantCash(src, pay, 'Back-Office Safe')
end)

RegisterNetEvent('gem_robbery:takeWallet', function(storeId, npcKey)
    local src = source
    local st = ensureStore(storeId)
    if npcKey then releaseStoreLock(storeId, 'wallet:' .. tostring(npcKey)) end
    if not st or st.closed or not npcKey or st.walletsLooted[npcKey] then return end
    st.walletsLooted[npcKey] = true
    st.active = true
    st.closeAt = nil
    syncStore(storeId)

    local pay = math.random(Config.Payouts.wallet.min, Config.Payouts.wallet.max)
    grantCash(src, pay, 'Wallet')
end)

-- =============================================================================
-- EWE-CORE COMMAND REGISTRATION (/robreset, /resetrobbery, /givestickybomb)
-- =============================================================================
local function registerEweCommand(name, help, handler)
    local registered = false
    if GetResourceState('ewe-core') == 'started' then
        local ok, res = pcall(function()
            return exports['ewe-core']:RegisterCommand(name, {
                permission = nil,
                help       = help,
                params     = {},
            }, handler)
        end)
        registered = (ok and res == true)
    end
    if not registered then
        RegisterCommand(name, handler, false)
    end
end

local function handleResetCommand(src, args)
    local target = args and args[1]
    if target and Config.Stores[target] then
        resetStore(target)
    else
        for id in pairs(Config.Stores) do resetStore(id) end
    end

    if src and src > 0 then
        notifyPlayer(src, 'Store robbery, safe code & doors reset.', 'info')
    else
        print('^2[gem_robbery]^7 Store robbery, safe code & doors reset.')
    end
end

CreateThread(function()
    Wait(300)
    registerEweCommand('robreset', 'Reset all store robberies and doors', handleResetCommand)
    registerEweCommand('resetrobbery', 'Reset all store robberies and doors (alias)', handleResetCommand)
    registerEweCommand('givestickybomb', 'Give yourself a sticky bomb for safe testing', function(src)
        if not src or src == 0 then return end
        registerRobberyItems()
        local item = Config.StickyBombItem or 'sticky_bomb'
        local ok, res = pcall(function()
            return exports['ewe-inventory']:AddItem(src, item, 1)
        end)
        if ok and res == true then
            sendGearStatus(src)
            notifyPlayer(src, 'Added 1x Sticky Bomb to inventory.', 'success')
        else
            notifyPlayer(src, 'Could not add Sticky Bomb (is ewe-inventory ready?).', 'error')
        end
    end)
    registerEweCommand('givezipties', 'Give yourself 5x zip ties for restraining NPCs', function(src)
        if not src or src == 0 then return end
        registerRobberyItems()
        local item = Config.ZipTieItem or 'zip_tie'
        local ok, res = pcall(function()
            return exports['ewe-inventory']:AddItem(src, item, 5)
        end)
        if ok and res == true then
            sendGearStatus(src)
            notifyPlayer(src, 'Added 5x Zip Ties to inventory.', 'success')
        else
            notifyPlayer(src, 'Could not add Zip Ties (is ewe-inventory ready?).', 'error')
        end
    end)
end)

-- =============================================================================
-- PUBLIC SERVER EXPORTS (FOR SHOP / FRAMEWORK INTEGRATION, e.g. ewe-shops)
-- =============================================================================
exports('IsStoreClosed', function(storeId)
    local st = storesState[storeId]
    if not st then return false, nil end
    return st.closed == true, st.reopenAt
end)

exports('IsStoreRobberyActive', function(storeId)
    local st = storesState[storeId]
    return (st and st.active == true and st.closed ~= true) or false
end)

exports('GetStoreState', function(storeId)
    local st = storesState[storeId]
    if not st then return nil end
    return {
        active          = st.active == true,
        closed          = st.closed == true,
        startReason     = st.startReason,
        alarmDisabled   = st.alarmDisabled == true,
        alarmTriggered  = st.alarmTriggered == true,
        safeState       = st.safeState,
        clerkState      = st.clerkState,
        reopenAt        = st.reopenAt,
        reopenRemaining = st.reopenRemaining or 0,
        occupantsCount  = st.occupantsCount or 0,
    }
end)

exports('GetStoreClerkNetId', function(storeId)
    local npcs = storeNpcs[storeId]
    if not npcs or not isNetEntityAlive(npcs.clerkNet) then return nil end
    return npcs.clerkNet
end)

exports('GetAllStores', function()
    local out = {}
    for id, cfg in pairs(Config.Stores) do
        local st = storesState[id]
        out[id] = {
            id          = id,
            label       = cfg.label,
            center      = cfg.center,
            clerkPos    = cfg.clerkPos,
            staffDoorId = cfg.staffDoorId,
            active      = (st and st.active == true and st.closed ~= true) or false,
            closed      = (st and st.closed == true) or false,
            reopenAt    = st and st.reopenAt or nil,
        }
    end
    return out
end)

exports('ResetStore', function(storeId)
    if not Config.Stores[storeId] then return false end
    resetStore(storeId)
    return true
end)
