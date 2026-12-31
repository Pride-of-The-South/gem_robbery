-- =============================================================================
-- gem_robbery :: Client GTA 6 Robbery Engine (10x Polish Edition)
-- =============================================================================
-- • Auto-discovers real MLO prop faces (alarm box, stacked CCTV rack, safe)
-- • Upgrades static 24/7 safe via CreateModelHide + animated `p_v_43_safe_s`
-- • Seats flat clue paper props flush via downward raycast (zero floating!)
-- • Living, browsing store shoppers, greeting clerk, & mask nervousness
-- • Staggered holdup reactions, telegraphed clerk nerve, & front-door fleeing
-- • Zero-file Web Audio SFX (door chime, paper, zip tie, keypad, cash bag)
-- • Proper weapon-aimed intimidation, tabletop note pickup, & red CCTV LEDs
-- =============================================================================

local storesState   = {}
local storeNpcsNet  = {} -- [storeId] = { clerkNet, guardNet, shoppers = {} }
local storeBars     = {} -- [storeId] = { [npcKey] = { v, aimed, calling } }
local activeStores  = {} -- [storeId] = runtime table
local storeBlips    = {} -- [storeId] = { handle = blip, closed = bool }
local activeBombProps = {}
local isBusy        = false
local debugMode     = false
local alarmActive   = false
local alarmVolume   = 0.0
local hasStickyBomb = false
local hasZipTie     = false
local lockReqSeq    = 0
local pendingLocks  = {}

RegisterNetEvent('gem_robbery:lockResult', function(reqId, granted, reason)
    local p = pendingLocks[reqId]
    if p then
        p.done    = true
        p.granted = (granted == true)
        p.reason  = reason
    end
end)

local function isLockedByOther(st, lockKey)
    if not st or not st.locks or not lockKey then return false end
    local entry = st.locks[lockKey]
    if not entry then return false end
    return entry.src ~= GetPlayerServerId(PlayerId())
end

local function claimLock(storeId, lockKey, durationMs)
    if not storeId or not lockKey then return true, nil end
    lockReqSeq = lockReqSeq + 1
    local reqId = lockReqSeq
    local p = { done = false, granted = false, reason = 'timeout' }
    pendingLocks[reqId] = p
    TriggerServerEvent('gem_robbery:tryClaimLock', reqId, storeId, lockKey, durationMs or 4000)

    local deadline = GetGameTimer() + 1500
    while not p.done and GetGameTimer() < deadline do
        Wait(10)
    end
    pendingLocks[reqId] = nil
    return p.granted, p.reason
end

local function rotToDirection(rot)
    local rx = math.rad(rot.x)
    local rz = math.rad(rot.z)
    local cosX = math.abs(math.cos(rx))
    return vector3(-math.sin(rz) * cosX, math.cos(rz) * cosX, math.sin(rx))
end

local function hasHeadWallLos(playerPed, targetHeadPos)
    local eye = GetGameplayCamCoord()
    local probe = StartExpensiveSynchronousShapeTestLosProbe(
        eye.x, eye.y, eye.z,
        targetHeadPos.x, targetHeadPos.y, targetHeadPos.z,
        1, playerPed, 7
    )
    local _, hit = GetShapeTestResult(probe)
    return hit == 0
end

local function isLocalPlayerAimingAtPed(playerPed, targetPed)
    if not targetPed or targetPed == 0 or not DoesEntityExist(targetPed) or IsEntityDead(targetPed) then
        return false
    end
    local pid = PlayerId()
    local wep = GetSelectedPedWeapon(playerPed)
    if wep == `WEAPON_UNARMED` then return false end
    if not IsPlayerFreeAiming(pid) and not IsControlPressed(0, 25) then return false end

    if IsPlayerFreeAimingAtEntity(pid, targetPed) then
        return true
    end

    local isFirearm = IsPedArmed(playerPed, 4)
    local maxDist = isFirearm and 12.5 or 2.8
    local pPos = GetEntityCoords(playerPed)
    local tHead = GetPedBoneCoords(targetPed, 31086, 0.0, 0.0, 0.0)
    if #(pPos - tHead) > maxDist then return false end

    local camPos = GetGameplayCamCoord()
    local camDir = rotToDirection(GetGameplayCamRot(2))
    local toTarget = tHead - camPos
    local len = #toTarget
    if len <= 0.05 then return true end
    local dot = (camDir.x * toTarget.x + camDir.y * toTarget.y + camDir.z * toTarget.z) / len
    if dot < 0.87 then return false end

    return hasHeadWallLos(playerPed, tHead)
end

local function isWeaponFirearm(playerPed, weaponHash)
    local grp = GetWeapontypeGroup(weaponHash)
    -- Exclude unarmed (-1609580060), melee (-728555052), thrown (1548507267), petrol/misc (-1569042529)
    if grp == -1609580060 or grp == -728555052 or grp == 1548507267 or grp == -1569042529 or grp == 0 then
        return false
    end
    return IsPedArmed(playerPed, 4) or grp == 416676503 or grp == -957766203 or grp == 860033945 or grp == 970310034 or grp == 1159398588 or grp == -1212426201
end

local function anyCrewAimingAt(targetPos, maxDist)
    local players = GetActivePlayers()
    for i = 1, #players do
        local pid = players[i]
        if IsPlayerFreeAiming(pid) then
            local p = GetPlayerPed(pid)
            if p ~= 0 and DoesEntityExist(p) and not IsEntityDead(p) then
                if #(GetEntityCoords(p) - targetPos) <= maxDist then
                    return true
                end
            end
        end
    end
    return false
end

local function anyCrewShootingNear(center, radius)
    local players = GetActivePlayers()
    for i = 1, #players do
        local p = GetPlayerPed(players[i])
        if p ~= 0 and DoesEntityExist(p) and IsPedShooting(p) then
            if #(GetEntityCoords(p) - center) <= radius then
                return true
            end
        end
    end
    return false
end

-- Model hash tables for auto-discovering real MLO props inside v_shop_247
local ALARM_BOX_MODELS = {
    [`v_res_tre_alarmbox`]     = true,
    [`v_ind_cm_electricbox`]   = true,
    [`v_serv_electricbox_01`]  = true,
    [`v_ret_247_elecbx`]       = true,
    [`prop_ld_keypad_01`]      = true,
    [`prop_ld_keypad_01b`]     = true,
    [`prop_elecbox_01a`]       = true,
    [`prop_elecbox_01b`]       = true,
    [`prop_elecbox_02a`]       = true,
    [`prop_elecbox_02b`]       = true,
    [`prop_elecbox_03a`]       = true,
    [`prop_elecbox_04a`]       = true,
    [`prop_elecbox_05a`]       = true,
    [`prop_elecbox_06a`]       = true,
    [`prop_elecbox_07a`]       = true,
    [`prop_elecbox_08`]        = true,
    [`prop_elecbox_09`]        = true,
    [`prop_elecbox_10`]        = true,
    [`prop_elecbox_11`]        = true,
    [`prop_elecbox_12`]        = true,
    [`prop_elecbox_13`]        = true,
    [`prop_elecbox_14`]        = true,
    [`prop_elecbox_15`]        = true,
    [`prop_elecbox_16`]        = true,
    [`prop_elecbox_17`]        = true,
    [`prop_elecbox_18`]        = true,
    [`prop_elecbox_19`]        = true,
    [`prop_elecbox_20`]        = true,
    [`prop_elecbox_21`]        = true,
    [`prop_elecbox_22`]        = true,
    [`prop_elecbox_23`]        = true,
    [`prop_elecbox_24`]        = true,
    [`prop_elecbox_25`]        = true,
}

local CCTV_RACK_MODELS = {
    [`prop_cctv_cont_01`]    = true,
    [`prop_cctv_cont_02`]    = true,
    [`prop_cctv_cont_03`]    = true,
    [`prop_cctv_cont_04`]    = true,
    [`prop_cctv_cont_05`]    = true,
    [`prop_cctv_cont_06`]    = true,
    [`v_serv_ct_monitor01`]  = true,
    [`v_serv_ct_monitor02`]  = true,
    [`v_serv_ct_monitor03`]  = true,
    [`v_serv_ct_monitor04`]  = true,
    [`v_serv_ct_monitor05`]  = true,
    [`v_serv_ct_monitor06`]  = true,
    [`v_serv_ct_monitor07`]  = true,
    [`prop_tv_01`]           = true,
    [`prop_monitor_04a`]     = true,
    [`v_ret_247_cctv`]       = true,
}

local OFFICE_PC_MODELS = {
    [`prop_monitor_01a`]     = true,
    [`prop_monitor_01b`]     = true,
    [`prop_monitor_w_large`] = true,
    [`prop_pc_01a`]          = true,
    [`prop_cs_monitor_01`]   = true,
}

local SAFE_STATIC_MODELS = {
    [`prop_ld_int_safe_01`] = true,
    [`v_ret_247_safe`]      = true,
}

local SAFE_ALL_MODELS = {
    [`p_v_43_safe_s`]       = true,
    [`prop_ld_int_safe_01`] = true,
    [`v_ret_247_safe`]      = true,
}

local CLERK_IDLE_SCENARIOS = {
    'WORLD_HUMAN_STAND_IMPATIENT',
    'WORLD_HUMAN_CLIPBOARD',
}

local SHOPPER_IDLE_SCENARIOS = {
    'WORLD_HUMAN_WINDOW_SHOP_BROWSE',
    'WORLD_HUMAN_STAND_MOBILE',
    'WORLD_HUMAN_STAND_IMPATIENT',
}

local function loadModel(mdl)
    if not mdl or not IsModelInCdimage(mdl) then return false end
    RequestModel(mdl)
    local cap = GetGameTimer() + 5000
    while not HasModelLoaded(mdl) and GetGameTimer() < cap do
        Wait(10)
    end
    return HasModelLoaded(mdl)
end

local function pickAvailableNoteModel()
    local list = Config.NoteModels or { `prop_amanda_note_01`, `prop_cs_documents_01` }
    for i = 1, #list do
        local mdl = list[i]
        if IsModelInCdimage(mdl) then
            return mdl
        end
    end
    return `prop_cs_documents_01`
end

local function loadAnimDict(dict)
    RequestAnimDict(dict)
    local cap = GetGameTimer() + 2500
    while not HasAnimDictLoaded(dict) and GetGameTimer() < cap do
        Wait(10)
    end
    return HasAnimDictLoaded(dict)
end

local function setPedMood(ped, mood)
    if ped and ped ~= 0 and DoesEntityExist(ped) and not IsEntityDead(ped) then
        pcall(SetFacialIdleAnimOverride, ped, mood or 'mood_normal_1', 0)
    end
end

-- Attach a lightweight client-side visual prop to a ped bone (cash bundle, phone, note, bomb)
local function attachActionProp(ped, modelHash, boneId, offX, offY, offZ, rotX, rotY, rotZ)
    if not ped or ped == 0 or not DoesEntityExist(ped) or not modelHash then return 0 end
    if not loadModel(modelHash) then return 0 end
    local p = GetEntityCoords(ped)
    local obj = CreateObjectNoOffset(modelHash, p.x, p.y, p.z + 0.2, false, false, false)
    if obj and obj ~= 0 and DoesEntityExist(obj) then
        SetEntityCollision(obj, false, false)
        AttachEntityToEntity(
            obj, ped, GetPedBoneIndex(ped, boneId or 57005),
            offX or 0.0, offY or 0.0, offZ or 0.0,
            rotX or 0.0, rotY or 0.0, rotZ or 0.0,
            true, true, false, true, 1, true
        )
    else
        obj = 0
    end
    SetModelAsNoLongerNeeded(modelHash)
    return obj
end

local function detachActionProp(obj)
    if obj and obj ~= 0 and DoesEntityExist(obj) then
        DetachEntity(obj, true, true)
        DeleteEntity(obj)
    end
end

-- Smoothly turn a ped toward target coords without jarring instant heading snaps
local function smoothFaceCoord(ped, targetCoords, maxMs)
    if not ped or ped == 0 or not targetCoords then return end
    local pPos = GetEntityCoords(ped)
    local desired = GetHeadingFromVector_2d(targetCoords.x - pPos.x, targetCoords.y - pPos.y)
    local diff = math.abs(((desired - GetEntityHeading(ped) + 180.0) % 360.0) - 180.0)
    if diff <= 14.0 then return end
    TaskTurnPedToFaceCoord(ped, targetCoords.x, targetCoords.y, targetCoords.z, maxMs or 420)
    local deadline = GetGameTimer() + math.min(maxMs or 420, 420)
    while GetGameTimer() < deadline do
        local curDiff = math.abs(((desired - GetEntityHeading(ped) + 180.0) % 360.0) - 180.0)
        if curDiff <= 12.0 then break end
        Wait(25)
    end
end

local function getStoreState(storeId)
    if not storesState[storeId] then
        storesState[storeId] = {
            active           = false,
            alarmDisabled    = false,
            alarmTriggered   = false,
            cctvRecorded     = false,
            dvrWiped         = false,
            safeCracked      = false,
            handsUp          = false,
            clerkState       = 'idle',
            clerkEmptiedTill = false,
            counterBagReady  = false,
            npcPersonalities = {},
            shopperStates    = {},
            codeDiscovered   = false,
            knownCode        = nil,
            searchedSpots    = {},
            clerkThreatened  = false,
            bombPlanted      = false,
            closed           = false,
            registersLooted  = {},
            disabledCams     = {},
            walletsLooted    = {},
        }
    end
    if not storesState[storeId].shopperStates then
        storesState[storeId].shopperStates = {}
    end
    if not storesState[storeId].npcPersonalities then
        storesState[storeId].npcPersonalities = {}
    end
    return storesState[storeId]
end

local function findNearestObjectOfModel(origin, radius, modelHashes)
    local objs = GetGamePool('CObject')
    local best, bestD = 0, radius
    for i = 1, #objs do
        local o = objs[i]
        if DoesEntityExist(o) and modelHashes[GetEntityModel(o)] then
            local d = #(GetEntityCoords(o) - origin)
            if d < bestD then
                best, bestD = o, d
            end
        end
    end
    return best
end

-- Compute local offset centered on the visible front face of a prop entity
local function getEntityFaceOffset(ent, towardPos)
    if not ent or ent == 0 or not DoesEntityExist(ent) then
        return vector3(0.0, 0.0, 0.0)
    end
    local mn, mx = GetModelDimensions(GetEntityModel(ent))
    local cx = (mn.x + mx.x) * 0.5
    local cy = (mn.y + mx.y) * 0.5
    local cz = (mn.z + mx.z) * 0.5

    if not towardPos then
        return vector3(cx, cy, cz)
    end

    local localToward = GetOffsetFromEntityGivenWorldCoords(ent, towardPos.x, towardPos.y, towardPos.z)
    local dx = localToward.x - cx
    local dy = localToward.y - cy
    local hx = (mx.x - mn.x) * 0.5
    local hy = (mx.y - mn.y) * 0.5

    if math.abs(dx) > math.abs(dy) then
        local sx = dx >= 0.0 and 1.0 or -1.0
        return vector3(cx + sx * (hx + 0.03), cy, cz)
    else
        local sy = dy >= 0.0 and 1.0 or -1.0
        return vector3(cx, cy + sy * (hy + 0.03), cz)
    end
end

-- Spawn a flat prop seated flush onto physical counter/desk surface via downward raycast
local function placePropFlushOnSurface(modelHash, x, y, probeTopZ, probeBotZ, heading, storeInt, roomKey)
    if not modelHash or not loadModel(modelHash) then return 0, nil end

    local probe = StartExpensiveSynchronousShapeTestLosProbe(
        x, y, probeTopZ,
        x, y, probeBotZ,
        1, 0, 7
    )
    local _, hit, hitCoords = GetShapeTestResult(probe)
    local mn = GetModelDimensions(modelHash)
    local surfaceZ = (hit == 1 and hitCoords and hitCoords.z) and hitCoords.z or probeBotZ
    local spawnZ = surfaceZ - mn.z + 0.002 -- 2mm flush seating: zero floating, zero z-fighting

    local obj = CreateObjectNoOffset(modelHash, x, y, spawnZ, false, false, false)
    if obj and obj ~= 0 and DoesEntityExist(obj) then
        SetEntityRotation(obj, 0.0, 0.0, heading % 360.0, 2, true)
        SetEntityCollision(obj, false, false)
        FreezeEntityPosition(obj, true)
        if storeInt and storeInt ~= 0 and roomKey and roomKey ~= 0 then
            ForceRoomForEntity(obj, storeInt, roomKey)
        end
        SetModelAsNoLongerNeeded(modelHash)
        return obj, vector3(x, y, spawnZ)
    end

    SetModelAsNoLongerNeeded(modelHash)
    return 0, nil
end

-- Place a flat clue note flush on the exact surface shared with an anchor prop (`prop_till_01` / `prop_monitor_01a`).
-- Derives counter/desk Z directly from anchor's bottom face (`pos.z + minDim.z`), then verifies solid static mesh
-- (`flags = 1`) and clear overhead space (`flags = 16`) across candidate offsets so notes NEVER float in mid-air!
local function spawnFlushNoteAtAnchor(modelHash, anchorObj, spot, storeInt, roomKey)
    if not modelHash or not loadModel(modelHash) then return 0, nil end

    local noteMin = GetModelDimensions(modelHash)
    local chosenX, chosenY, chosenSurfaceZ, chosenHdg = nil, nil, nil, 0.0

    if anchorObj and anchorObj ~= 0 and DoesEntityExist(anchorObj) then
        local aPos = GetEntityCoords(anchorObj)
        local aMin = GetModelDimensions(GetEntityModel(anchorObj))
        local baseZ = aPos.z + aMin.z -- Exact physical desk/counter surface under the anchored prop!
        chosenHdg = GetEntityHeading(anchorObj)

        local candidates = spot.candidateOffsets or { vector2(0.40, 0.0) }
        local backupX, backupY, backupZ = nil, nil, nil

        for i = 1, #candidates do
            local off = candidates[i]
            local wp = GetOffsetFromEntityInWorldCoords(anchorObj, off.x, off.y, 0.0)
            local probeStatic = StartExpensiveSynchronousShapeTestLosProbe(
                wp.x, wp.y, baseZ + 0.14,
                wp.x, wp.y, baseZ - 0.14,
                1, anchorObj, 7
            )
            local _, hitS, hitPosS = GetShapeTestResult(probeStatic)
            if hitS == 1 and hitPosS and math.abs(hitPosS.z - baseZ) <= 0.06 then
                if not backupX then
                    backupX, backupY, backupZ = wp.x, wp.y, hitPosS.z
                end
                -- Verify no clutter prop (monitor/keyboard/paper tray) sits on top of this spot
                local probeClutter = StartExpensiveSynchronousShapeTestLosProbe(
                    wp.x, wp.y, hitPosS.z + 0.25,
                    wp.x, wp.y, hitPosS.z + 0.03,
                    16, anchorObj, 7
                )
                local _, hitC = GetShapeTestResult(probeClutter)
                if hitC == 0 then
                    chosenX, chosenY, chosenSurfaceZ = wp.x, wp.y, hitPosS.z
                    break
                end
            end
        end

        if not chosenX then
            if backupX then
                chosenX, chosenY, chosenSurfaceZ = backupX, backupY, backupZ
            else
                local firstOff = candidates[1]
                local wp = GetOffsetFromEntityInWorldCoords(anchorObj, firstOff.x, firstOff.y, 0.0)
                chosenX, chosenY, chosenSurfaceZ = wp.x, wp.y, baseZ
            end
        end
    else
        local fb = spot.fallbackPos
        if not fb then
            SetModelAsNoLongerNeeded(modelHash)
            return 0, nil
        end
        local probeStatic = StartExpensiveSynchronousShapeTestLosProbe(
            fb.x, fb.y, fb.z + 0.35,
            fb.x, fb.y, fb.z - 0.75,
            1, 0, 7
        )
        local _, hitS, hitPosS = GetShapeTestResult(probeStatic)
        chosenX, chosenY = fb.x, fb.y
        chosenSurfaceZ = (hitS == 1 and hitPosS) and hitPosS.z or fb.z
    end

    local spawnZ = chosenSurfaceZ - noteMin.z + 0.002
    local obj = CreateObjectNoOffset(modelHash, chosenX, chosenY, spawnZ, false, false, false)
    if obj and obj ~= 0 and DoesEntityExist(obj) then
        SetEntityRotation(obj, 0.0, 0.0, (chosenHdg + 14.0) % 360.0, 2, true)
        SetEntityCollision(obj, false, false)
        FreezeEntityPosition(obj, true)
        if storeInt and storeInt ~= 0 and roomKey and roomKey ~= 0 then
            ForceRoomForEntity(obj, storeInt, roomKey)
        end
        SetModelAsNoLongerNeeded(modelHash)
        return obj, vector3(chosenX, chosenY, spawnZ)
    end

    SetModelAsNoLongerNeeded(modelHash)
    return 0, nil
end

local function notify(msg, kind)
    if GetResourceState('ewe-ui') == 'started' then
        local clean = tostring(msg):gsub('~[a-zA-Z]~', '')
        local ok = pcall(function()
            exports['ewe-ui']:Notify({
                title    = 'Store Robbery',
                message  = clean,
                type     = kind or 'info',
                duration = 3800,
            })
        end)
        if ok then return end
    end
    BeginTextCommandThefeedPost('STRING')
    AddTextComponentSubstringPlayerName(msg)
    EndTextCommandThefeedPostTicker(false, true)
end

RegisterNetEvent('gem_robbery:notify', function(msg, kind)
    notify(msg, kind)
end)

RegisterNetEvent('gem_robbery:stickyStatus', function(has)
    hasStickyBomb = (has == true)
end)

RegisterNetEvent('gem_robbery:gearStatus', function(hasBomb, hasZip)
    hasStickyBomb = (hasBomb == true)
    hasZipTie     = (hasZip == true)
end)

local function playSfx(name, vol)
    SendNUIMessage({
        action = 'sfx',
        name   = name,
        volume = vol or 0.7,
    })
end

local function playSparkFx(coords)
    RequestNamedPtfxAsset('core')
    local cap = GetGameTimer() + 1000
    while not HasNamedPtfxAssetLoaded('core') and GetGameTimer() < cap do
        Wait(10)
    end
    if HasNamedPtfxAssetLoaded('core') then
        UseParticleFxAssetNextCall('core')
        StartParticleFxNonLoopedAtCoord('ent_dst_elec_fire_sp', coords.x, coords.y, coords.z, 0.0, 0.0, 0.0, 1.15, false, false, false)
    end
end

local function playSmokeFx(coords)
    RequestNamedPtfxAsset('core')
    local cap = GetGameTimer() + 1000
    while not HasNamedPtfxAssetLoaded('core') and GetGameTimer() < cap do
        Wait(10)
    end
    if HasNamedPtfxAssetLoaded('core') then
        UseParticleFxAssetNextCall('core')
        StartParticleFxNonLoopedAtCoord('exp_grd_bzgas_smoke', coords.x, coords.y, coords.z, 0.0, 0.0, 0.0, 0.9, false, false, false)
    end
end

local function setAlarmNui(active, vol)
    vol = math.max(0.0, math.min(1.0, vol or 0.0))
    local nextActive = (active == true) and (vol > 0.01)
    if nextActive == alarmActive and math.abs(vol - alarmVolume) < 0.04 then
        return
    end
    alarmActive = nextActive
    alarmVolume = nextActive and vol or 0.0
    SendNUIMessage({
        action = 'alarm',
        active = alarmActive,
        volume = alarmVolume,
    })
end

local function updateAlarmAudio(playerPos)
    local bestDist = 9999.0
    for storeId in pairs(activeStores) do
        local st  = getStoreState(storeId)
        local cfg = Config.Stores[storeId]
        if cfg and st.alarmTriggered and not st.alarmDisabled and not st.closed then
            local srcPos = cfg.alarmPos or cfg.center
            local d = #(playerPos - srcPos)
            if d < bestDist then
                bestDist = d
            end
        end
    end

    if bestDist >= 28.0 then
        setAlarmNui(false, 0.0)
    elseif bestDist <= 10.0 then
        setAlarmNui(true, 1.0)
    else
        local vol = 1.0 - ((bestDist - 10.0) / 18.0)
        setAlarmNui(true, vol * vol)
    end
end

local function syncRegisterSwaps(storeId, rt)
    if not rt or not rt.registerMap then return end
    local st = getStoreState(storeId)
    for regKey, pos in pairs(rt.registerMap) do
        local looted = (st.registersLooted[regKey] == true)
        local swapped = (rt.swappedTills[regKey] ~= nil)
        if looted and not swapped then
            CreateModelSwap(pos.x, pos.y, pos.z, 0.45, `prop_till_01`, `prop_till_01_dam`, false)
            rt.swappedTills[regKey] = pos
        elseif not looted and swapped then
            RemoveModelSwap(pos.x, pos.y, pos.z, 0.45, `prop_till_01`, `prop_till_01_dam`, false)
            rt.swappedTills[regKey] = nil
        end
    end
end

local function clearRegisterSwaps(rt)
    if not rt or not rt.swappedTills then return end
    for regKey, pos in pairs(rt.swappedTills) do
        RemoveModelSwap(pos.x, pos.y, pos.z, 0.45, `prop_till_01`, `prop_till_01_dam`, false)
        rt.swappedTills[regKey] = nil
    end
end

-- =============================================================================
-- MAP BLIPS FOR ALL 24/7 STORES (+ MUTED GREY STATE WHEN ROBBED & CLOSED)
-- =============================================================================
local function refreshStoreBlip(storeId)
    local bCfg = Config.Blips
    if not bCfg or bCfg.enabled == false then return end
    local cfg = Config.Stores[storeId]
    if not cfg or not cfg.center then return end

    local st = getStoreState(storeId)
    local isClosed = (st.closed == true)
    local entry = storeBlips[storeId]

    if not entry or not entry.handle or not DoesBlipExist(entry.handle) then
        local blip = AddBlipForCoord(cfg.center.x, cfg.center.y, cfg.center.z)
        SetBlipSprite(blip, bCfg.sprite or 52)
        SetBlipDisplay(blip, 4)
        SetBlipScale(blip, bCfg.scale or 0.72)
        SetBlipAsShortRange(blip, bCfg.shortRange ~= false)
        entry = { handle = blip, closed = nil }
        storeBlips[storeId] = entry
    end

    if entry.closed ~= isClosed then
        entry.closed = isClosed
        SetBlipColour(entry.handle, isClosed and (bCfg.closedColor or 40) or (bCfg.openColor or 2))
        SetBlipAlpha(entry.handle, isClosed and (bCfg.closedAlpha or 135) or (bCfg.openAlpha or 255))
        BeginTextCommandSetBlipName('STRING')
        AddTextComponentSubstringPlayerName(
            isClosed and (bCfg.closedLabel or '24/7 Supermarket (Closed)') or (bCfg.openLabel or '24/7 Supermarket')
        )
        EndTextCommandSetBlipName(entry.handle)
    end
end

local function refreshAllStoreBlips()
    for storeId in pairs(Config.Stores) do
        refreshStoreBlip(storeId)
    end
end

local function removeAllStoreBlips()
    for storeId, entry in pairs(storeBlips) do
        if entry and entry.handle and DoesBlipExist(entry.handle) then
            RemoveBlip(entry.handle)
        end
        storeBlips[storeId] = nil
    end
end

local function getStoreInteriorId(cfg, rt)
    if rt and rt.storeInt and rt.storeInt ~= 0 then
        return rt.storeInt
    end
    if not cfg then return 0 end
    local id = GetInteriorAtCoords(cfg.center.x, cfg.center.y, cfg.center.z)
    if rt and id ~= 0 then
        rt.storeInt = id
    end
    return id
end

-- Front-of-House vs Rear/Back-Office zone check (0.000 ms, exact at ANY rotated 24/7 store!)
local function getStoreArea(storeId, cfg, ped, rt)
    cfg = cfg or Config.Stores[storeId]
    if not cfg then return 'outside' end
    ped = ped or PlayerPedId()
    local storeInt = getStoreInteriorId(cfg, rt or activeStores[storeId])
    if storeInt == 0 or GetInteriorFromEntity(ped) ~= storeInt then
        return 'outside'
    end

    local p = GetEntityCoords(ped)
    local rb = cfg.rearBounds
    if rb and cfg.origin then
        local dx = p.x - cfg.origin.x
        local dy = p.y - cfg.origin.y
        local dz = p.z - cfg.origin.z
        local rad = math.rad(-(cfg.yawDeg or 0.0))
        local c, s = math.cos(rad), math.sin(rad)
        local lx = dx * c - dy * s
        local ly = dx * s + dy * c
        if lx >= rb.minX and lx <= rb.maxX
            and ly >= rb.minY and ly <= rb.maxY
            and dz >= rb.minZ and dz <= rb.maxZ then
            return 'rear'
        end
        return 'front'
    end

    local rz = cfg.rearZone
    if rz and rz.min and rz.max then
        if p.x >= rz.min.x and p.x <= rz.max.x
            and p.y >= rz.min.y and p.y <= rz.max.y
            and p.z >= rz.min.z and p.z <= rz.max.z then
            return 'rear'
        end
    end
    return 'front'
end

local function clearNoteProps(rt)
    if not rt or not rt.noteProps then return end
    for idx, obj in pairs(rt.noteProps) do
        if obj and DoesEntityExist(obj) then
            DeleteEntity(obj)
        end
        rt.noteProps[idx] = nil
    end
end

local function clearSafeProps(rt)
    if not rt then return end
    if rt.safeCashObj and DoesEntityExist(rt.safeCashObj) then
        DeleteEntity(rt.safeCashObj)
    end
    rt.safeCashObj = 0
    if rt.cashBagGemId and GetResourceState('gem_interaction') == 'started' then
        pcall(function() exports.gem_interaction:Remove(rt.cashBagGemId) end)
    end
    rt.cashBagGemId = nil
    if rt.cashBagObj and DoesEntityExist(rt.cashBagObj) then
        DeleteEntity(rt.cashBagObj)
    end
    rt.cashBagObj = 0
    if rt.safeObj and rt.safeSpawned and DoesEntityExist(rt.safeObj) then
        DeleteEntity(rt.safeObj)
    end
    rt.safeObj = 0
    rt.safeSpawned = false
    if rt.hiddenSafe then
        local hs = rt.hiddenSafe
        RemoveModelHide(hs.x, hs.y, hs.z, 1.2, hs.model, true)
        rt.hiddenSafe = nil
    end
end

local function syncNoteProps(storeId, rt)
    if not rt or not rt.noteProps then return end
    local st = getStoreState(storeId)
    for idx, obj in pairs(rt.noteProps) do
        if st.closed or st.safeCracked or st.codeDiscovered or st.searchedSpots[idx] then
            if obj and DoesEntityExist(obj) then
                DeleteEntity(obj)
            end
            rt.noteProps[idx] = nil
        end
    end
end

local function pinSafeObject(rt)
    if not rt or not rt.safeObj or rt.safeObj == 0 or not DoesEntityExist(rt.safeObj) then return end
    if rt.safeAnchorPos then
        SetEntityCoordsNoOffset(rt.safeObj, rt.safeAnchorPos.x, rt.safeAnchorPos.y, rt.safeAnchorPos.z, false, false, false)
    end
    if rt.safeAnchorHdg then
        SetEntityHeading(rt.safeObj, rt.safeAnchorHdg)
    end
    SetEntityDynamic(rt.safeObj, false)
    SetEntityInvincible(rt.safeObj, true)
    SetEntityProofs(rt.safeObj, true, true, true, true, true, true, true, true)
    FreezeEntityPosition(rt.safeObj, true)
end

local function syncSafeCashProp(storeId, rt)
    if not rt then return end
    local st = getStoreState(storeId)
    local isOpen = (st.safeState == 'open' or st.safeState == 'looted' or st.safeCracked == true)
    local wantCash = (not st.closed) and ((st.safeState == 'open') or (st.safeCracked and not st.safeLooted)) and not st.safeLooted

    -- Ensure partners who enter the back office AFTER safe opens still see the door swung open!
    if isOpen and not rt.safeDoorOpened and rt.safeObj and rt.safeObj ~= 0 and DoesEntityExist(rt.safeObj) then
        rt.safeDoorOpened = true
        pinSafeObject(rt)
        if loadAnimDict('mini@safe_cracking') then
            PlayEntityAnim(rt.safeObj, 'door_open_succeed_stand_safe', 'mini@safe_cracking', 1000.0, false, true, false, 0.99, 0)
        end
        SetTimeout(200, function() pinSafeObject(rt) end)
    elseif not isOpen then
        rt.safeDoorOpened = false
    end

    if wantCash then
        if rt.safeCashObj == 0 or not DoesEntityExist(rt.safeCashObj) then
            local cashMdl = `prop_cash_pile_02`
            if loadModel(cashMdl) then
                local cp, ch
                if rt.safeObj and rt.safeObj ~= 0 and DoesEntityExist(rt.safeObj) then
                    cp = GetOffsetFromEntityInWorldCoords(rt.safeObj, 0.0, -0.04, 0.12)
                    ch = GetEntityHeading(rt.safeObj)
                else
                    local cfg = Config.Stores[storeId]
                    local sp = (rt.safePos) or (cfg and cfg.safePos)
                    cp = sp and vector3(sp.x, sp.y, sp.z - 0.10) or nil
                    ch = 0.0
                end
                if cp then
                    local cashObj = CreateObjectNoOffset(cashMdl, cp.x, cp.y, cp.z, false, false, false)
                    if cashObj ~= 0 and DoesEntityExist(cashObj) then
                        SetEntityHeading(cashObj, ch)
                        SetEntityCollision(cashObj, false, false)
                        FreezeEntityPosition(cashObj, true)
                        local cfg = Config.Stores[storeId]
                        if cfg then
                            local storeInt = GetInteriorAtCoords(cfg.center.x, cfg.center.y, cfg.center.z)
                            if storeInt ~= 0 then
                                ForceRoomForEntity(cashObj, storeInt, GetRoomKeyFromEntity(PlayerPedId()))
                            end
                        end
                        rt.safeCashObj = cashObj
                    end
                end
                SetModelAsNoLongerNeeded(cashMdl)
            end
        end
    else
        if rt.safeCashObj and rt.safeCashObj ~= 0 and DoesEntityExist(rt.safeCashObj) then
            DeleteEntity(rt.safeCashObj)
        end
        rt.safeCashObj = 0
    end
end

local function playSafeOpenFx(storeId, safePos)
    PlaySoundFromCoord(-1, 'Tumbler_Pin_Fall_Final', safePos.x, safePos.y, safePos.z, 'SAFE_CRACK_SOUNDSET', false, 10.0, false)
    PlaySoundFromCoord(-1, 'Safe_Door_Open', safePos.x, safePos.y, safePos.z, 'SAFE_CRACK_SOUNDSET', false, 12.0, false)

    local rt = storeId and activeStores[storeId] or nil
    if rt then
        -- Hold the [E] Grab Cash GI prompt ~2s until the safe door finishes swinging open!
        rt.safeCashReadyAt = GetGameTimer() + 2000
    end

    local safeObj = (rt and rt.safeObj ~= 0 and DoesEntityExist(rt.safeObj))
        and rt.safeObj
        or findNearestObjectOfModel(safePos, 2.2, { [`p_v_43_safe_s`] = true })

    if safeObj ~= 0 and DoesEntityExist(safeObj) then
        if rt then rt.safeDoorOpened = true end
        pinSafeObject(rt)
        if loadAnimDict('mini@safe_cracking') then
            PlayEntityAnim(safeObj, 'door_open_succeed_stand_safe', 'mini@safe_cracking', 8.0, false, true, false, 0.0, 0)
        end
        SetTimeout(250, function() pinSafeObject(rt) end)
        SetTimeout(1200, function() pinSafeObject(rt) end)
    end
    if rt then
        SetTimeout(900, function()
            if activeStores[storeId] == rt then
                syncSafeCashProp(storeId, rt)
            end
        end)
    end
end

local runAnimatedAction

-- Physical clerk cash bag seated flush on the counter with co-op-friendly [E] Grab Cash Bag prompt!
-- Player 1 can keep their gun on the clerk while Player 2 snatches the bag (or Player 1 grabs it 1-handed).
local function syncCounterCashBag(storeId, cfg, rt)
    if not rt or not cfg then return end
    local st = getStoreState(storeId)
    local wantBag = (st.counterBagReady == true) and not st.closed

    if not wantBag then
        if rt.cashBagGemId and GetResourceState('gem_interaction') == 'started' then
            pcall(function() exports.gem_interaction:Remove(rt.cashBagGemId) end)
        end
        rt.cashBagGemId = nil
        if rt.cashBagObj and rt.cashBagObj ~= 0 and DoesEntityExist(rt.cashBagObj) then
            DeleteEntity(rt.cashBagObj)
        end
        rt.cashBagObj = 0
        return
    end

    if rt.cashBagObj == 0 or not DoesEntityExist(rt.cashBagObj) then
        local mdl = `prop_poly_bag_01`
        local origin
        if rt.firstTillObj ~= 0 and DoesEntityExist(rt.firstTillObj) then
            origin = GetOffsetFromEntityInWorldCoords(rt.firstTillObj, -0.34, -0.16, 0.35)
        else
            local rad = math.rad(cfg.yawDeg or 0.0)
            origin = vector3(
                cfg.clerkPos.x + 0.55 * math.cos(rad),
                cfg.clerkPos.y + 0.55 * math.sin(rad),
                cfg.clerkPos.z + 0.45
            )
        end

        local storeInt = getStoreInteriorId(cfg, rt)
        local roomKey  = GetRoomKeyFromEntity(PlayerPedId())
        local bag = placePropFlushOnSurface(mdl, origin.x, origin.y, origin.z + 0.25, origin.z - 0.85, (cfg.yawDeg or 0.0) + 18.0, storeInt, roomKey)
        if bag ~= 0 then
            rt.cashBagObj = bag
        end
    end

    if rt.cashBagObj ~= 0 and DoesEntityExist(rt.cashBagObj) and not rt.cashBagGemId and GetResourceState('gem_interaction') == 'started' then
        local bagObj = rt.cashBagObj
        rt.cashBagGemId = exports.gem_interaction:AddEntity(bagObj, {
            offset       = vector3(0.0, 0.0, 0.12),
            viewDist     = 4.2,
            interactDist = 2.2,
            priority     = 9,
            label        = 'Grab Cash Bag',
            canInteract  = function()
                local curSt = getStoreState(storeId)
                return not isBusy and not curSt.closed and curSt.counterBagReady == true
                    and not isLockedByOther(curSt, 'counter_bag')
            end,
            onSelect     = function()
                runAnimatedAction({
                    storeId    = storeId,
                    lockKey    = 'counter_bag',
                    label      = 'Grabbing Cash Bag...',
                    faceCoords = DoesEntityExist(bagObj) and GetEntityCoords(bagObj) or cfg.clerkPos,
                    duration   = 850,
                    dict       = 'mp_common',
                    loopAnim   = 'givetake1_a',
                    flag       = 49, -- Upper-body only: smooth 1-handed counter snatch!
                    unarm      = false,
                    allowAim   = false,
                    prop       = { model = `prop_poly_bag_01`, bone = 57005, ox = 0.14, oy = 0.02, oz = -0.04, rx = 0.0, ry = 90.0, rz = 0.0, delayMs = 280 },
                    onStart    = function()
                        playSfx('cash_bag', 0.78)
                        if DoesEntityExist(bagObj) then
                            SetEntityVisible(bagObj, false, false)
                        end
                    end,
                    onCancel   = function()
                        if DoesEntityExist(bagObj) then
                            SetEntityVisible(bagObj, true, false)
                        end
                    end,
                    onComplete = function()
                        TriggerServerEvent('gem_robbery:grabCounterBag', storeId)
                        PlaySoundFrontend(-1, 'PICK_UP', 'HUD_FRONTEND_DEFAULT_SOUNDSET', true)
                    end,
                })
            end,
        })
    end
end

local function spawnClerkCashBag(storeId, cfg)
    local rt = activeStores[storeId]
    if not rt or not cfg then return end
    playSfx('cash_bag', 0.72)
    syncCounterCashBag(storeId, cfg, rt)
end

-- Cleanly step into & face the cash register from the player's current open-floor side
-- (NEVER teleports ped coords into the counter mesh — zero ceiling clipping!)
local function alignPedToTill(tillObj)
    local ped = PlayerPedId()
    if not tillObj or tillObj == 0 or not DoesEntityExist(tillObj) then return end

    local pPos    = GetEntityCoords(ped)
    local tillPos = GetEntityCoords(tillObj)
    local dx      = pPos.x - tillPos.x
    local dy      = pPos.y - tillPos.y
    local dist2d  = math.sqrt(dx * dx + dy * dy)
    local faceHdg = GetHeadingFromVector_2d(tillPos.x - pPos.x, tillPos.y - pPos.y)

    if dist2d > 1.08 and dist2d < 2.6 then
        local inv = 1.0 / dist2d
        local standX = tillPos.x + dx * inv * 0.86
        local standY = tillPos.y + dy * inv * 0.86
        TaskGoStraightToCoord(ped, standX, standY, pPos.z, 1.25, 650, faceHdg, 0.08)
        local timeout = GetGameTimer() + 650
        while GetGameTimer() < timeout do
            local cur = GetEntityCoords(ped)
            local rem = math.sqrt((cur.x - standX) ^ 2 + (cur.y - standY) ^ 2)
            if rem <= 0.16 then break end
            Wait(25)
        end
    end

    smoothFaceCoord(ped, tillPos, 380)
end

runAnimatedAction = function(opts)
    if isBusy then return end
    isBusy = true
    CreateThread(function()
        if opts.storeId and opts.lockKey then
            local granted, reason = claimLock(opts.storeId, opts.lockKey, opts.duration or 3000)
            if not granted then
                if reason == 'busy' then
                    notify('Your partner is already on that.', 'warning')
                end
                isBusy = false
                return
            end
        end

        local ped = PlayerPedId()
        local prevWeapon = GetSelectedPedWeapon(ped)
        local shouldUnarm = (opts.unarm ~= false) and prevWeapon ~= `WEAPON_UNARMED`
        if shouldUnarm then
            SetCurrentPedWeapon(ped, `WEAPON_UNARMED`, true)
        end

        if opts.beforeAnim then
            opts.beforeAnim()
        end

        if opts.dict then
            ClearPedTasks(ped)
        end
        if not opts.preservePos and opts.faceCoords then
            smoothFaceCoord(ped, opts.faceCoords, 380)
        end

        setPedMood(ped, opts.mood or 'effort_1')

        local okDict = opts.dict and loadAnimDict(opts.dict) or false
        local flag = opts.flag or 1
        local running = true
        local cancelled = false
        local inLoopPhase = false
        local currentLoopAnim = opts.loopAnim
        local nextSwapAt = opts.altLoopAnim and (GetGameTimer() + 1600) or 0
        local handProp = 0

        local function spawnHandPropNow()
            if handProp == 0 and opts.prop and opts.prop.model then
                local pr = opts.prop
                handProp = attachActionProp(ped, pr.model, pr.bone, pr.ox, pr.oy, pr.oz, pr.rx, pr.ry, pr.rz)
            end
        end

        if opts.prop and not opts.prop.delayMs then
            spawnHandPropNow()
        elseif opts.prop and opts.prop.delayMs then
            SetTimeout(opts.prop.delayMs, function()
                if running and not cancelled then
                    spawnHandPropNow()
                end
            end)
        end

        if opts.onStart then
            opts.onStart()
        end

        CreateThread(function()
            while running do
                DisableControlAction(0, 30, true)
                DisableControlAction(0, 31, true)
                DisableControlAction(0, 21, true)
                DisableControlAction(0, 22, true)
                DisableControlAction(0, 44, true)
                if opts.allowAim ~= true then
                    DisableControlAction(0, 24, true)
                    DisableControlAction(0, 25, true)
                    DisableControlAction(0, 140, true)
                    DisableControlAction(0, 141, true)
                    DisableControlAction(0, 142, true)
                end

                if IsControlJustPressed(0, 73) then -- X to cancel
                    cancelled = true
                end

                if inLoopPhase and okDict and currentLoopAnim then
                    local now = GetGameTimer()
                    if opts.altLoopAnim and now >= nextSwapAt then
                        nextSwapAt = now + 1600
                        if currentLoopAnim == opts.loopAnim then
                            currentLoopAnim = opts.altLoopAnim
                        else
                            currentLoopAnim = opts.loopAnim
                        end
                        TaskPlayAnim(ped, opts.dict, currentLoopAnim, 4.0, -4.0, -1, flag, 0.0, false, false, false)
                    elseif not IsEntityPlayingAnim(ped, opts.dict, currentLoopAnim, 3) then
                        TaskPlayAnim(ped, opts.dict, currentLoopAnim, 4.0, -4.0, -1, flag, 0.0, false, false, false)
                    end
                end

                Wait(0)
            end
        end)

        if okDict and opts.enterAnim and not cancelled then
            TaskPlayAnim(ped, opts.dict, opts.enterAnim, 4.0, -4.0, opts.enterMs or 500, flag, 0.0, false, false, false)
            local enterEnd = GetGameTimer() + (opts.enterMs or 500)
            while GetGameTimer() < enterEnd and not cancelled and not IsEntityDead(ped) do
                Wait(25)
            end
        end

        if not cancelled and not IsEntityDead(ped) and opts.onEnterDone then
            opts.onEnterDone()
        end

        local completed = not cancelled and not IsEntityDead(ped)
        if completed then
            inLoopPhase = true
            if okDict and currentLoopAnim then
                TaskPlayAnim(ped, opts.dict, currentLoopAnim, 4.0, -4.0, -1, flag, 0.0, false, false, false)
            end

            local dur = opts.duration or 3000
            local endAt = GetGameTimer() + dur
            local nextTickAt = opts.loopSfx and (GetGameTimer() + (opts.loopSfx.intervalMs or 900)) or 0
            while GetGameTimer() < endAt do
                if cancelled or IsEntityDead(ped) then
                    completed = false
                    break
                end
                if opts.loopSfx and GetGameTimer() >= nextTickAt then
                    nextTickAt = GetGameTimer() + (opts.loopSfx.intervalMs or 900)
                    playSfx(opts.loopSfx.name, opts.loopSfx.vol or 0.55)
                end
                Wait(25)
            end
        end

        inLoopPhase = false
        if completed and okDict and opts.exitAnim then
            TaskPlayAnim(ped, opts.dict, opts.exitAnim, 4.0, -4.0, opts.exitMs or 1000, flag, 0.0, false, false, false)
            local exitEnd = GetGameTimer() + (opts.exitMs or 1000)
            while GetGameTimer() < exitEnd and not IsEntityDead(ped) do
                Wait(25)
            end
        end

        running = false
        detachActionProp(handProp)
        setPedMood(ped, 'mood_normal_1')
        if opts.dict then
            ClearPedTasks(ped)
        end
        if shouldUnarm and prevWeapon and prevWeapon ~= `WEAPON_UNARMED` and HasPedGotWeapon(ped, prevWeapon, false) then
            SetCurrentPedWeapon(ped, prevWeapon, true)
        end
        isBusy = false
        if completed and opts.onComplete then
            opts.onComplete()
        else
            if opts.onCancel then opts.onCancel() end
            if opts.storeId and opts.lockKey then
                TriggerServerEvent('gem_robbery:releaseLock', opts.storeId, opts.lockKey)
            end
        end
    end)
end

local function trackGemId(rt, id, isNpc)
    if not id then return end
    if isNpc then
        rt.npcGemIds[#rt.npcGemIds + 1] = id
    else
        rt.gemIds[#rt.gemIds + 1] = id
    end
end

local function clearGemList(list)
    if not list then return end
    if GetResourceState('gem_interaction') == 'started' then
        for i = 1, #list do
            pcall(function() exports.gem_interaction:Remove(list[i]) end)
        end
    end
end

local function resolveNetPed(netId)
    if not netId or netId == 0 then return 0 end
    if not NetworkDoesEntityExistWithNetworkId(netId) then return 0 end
    local p = NetToPed(netId)
    if p ~= 0 and DoesEntityExist(p) then return p end
    return 0
end

-- =============================================================================
-- FRONT DOOR LOCKDOWN & "STORE CLOSED DUE TO AN INCIDENT"
-- =============================================================================
local function discoverFrontDoors(storeId, cfg, rt)
    rt.frontDoors       = {}
    rt.frontDoorCenter  = cfg.frontDoorFallbackPos
    rt.outsideExitPos   = cfg.outsideFallbackPos

    local modelSet = {}
    for _, mdl in ipairs(cfg.frontDoorModels or { `v_ilev_247door`, `v_ilev_247door_r` }) do
        modelSet[mdl] = true
    end

    local objs = GetGamePool('CObject')
    local sumX, sumY, sumZ, count = 0.0, 0.0, 0.0, 0
    for i = 1, #objs do
        local o = objs[i]
        if DoesEntityExist(o) and modelSet[GetEntityModel(o)] then
            local op = GetEntityCoords(o)
            if #(op - cfg.center) <= cfg.radius then
                count = count + 1
                local hash = joaat(('gem_rob_front_%s_%d'):format(storeId, count))
                rt.frontDoors[#rt.frontDoors + 1] = {
                    obj   = o,
                    hash  = hash,
                    model = GetEntityModel(o),
                    pos   = op,
                }
                sumX = sumX + op.x
                sumY = sumY + op.y
                sumZ = sumZ + op.z
            end
        end
    end

    if count > 0 then
        local doorCenter = vector3(sumX / count, sumY / count, sumZ / count)
        rt.frontDoorCenter = doorCenter

        local outVec = vector3(doorCenter.x - cfg.center.x, doorCenter.y - cfg.center.y, 0.0)
        local outLen = #outVec
        if outLen > 0.1 then
            local outDir = outVec / outLen
            local ex = doorCenter.x + outDir.x * 2.2
            local ey = doorCenter.y + outDir.y * 2.2
            local okG, gz = GetGroundZFor_3dCoord(ex, ey, doorCenter.z + 1.0, false)
            local ez = okG and gz or (doorCenter.z - 0.9)
            local eHdg = GetHeadingFromVector_2d(outDir.x, outDir.y)
            rt.outsideExitPos = vector4(ex, ey, ez, eHdg)
        end
    end
end

local function deleteClosedGuard(rt)
    if not rt then return end
    if rt.closedGuardPed and rt.closedGuardPed ~= 0 and DoesEntityExist(rt.closedGuardPed) then
        DeleteEntity(rt.closedGuardPed)
    end
    rt.closedGuardPed = 0
end

local function clearAllPedsInsideStore(cfg, rt)
    if not cfg then return end
    local storeInt = GetInteriorAtCoords(cfg.center.x, cfg.center.y, cfg.center.z)
    if storeInt == 0 then return end

    local guardPed = rt and rt.closedGuardPed or 0
    local peds = GetGamePool('CPed')
    for i = 1, #peds do
        local p = peds[i]
        if p ~= guardPed and DoesEntityExist(p) and not IsPedAPlayer(p) and not IsPedInAnyVehicle(p, false) then
            -- Strictly check the ped is INSIDE this store's MLO interior (never touch sidewalk/parking lot or mission peds like Nelson!)
            local isExternalMissionPed = (GetResourceState('gem_missions') == 'started')
                and (select(2, pcall(function() return exports.gem_missions:IsMissionPed(p) end)) == true)
            if not isExternalMissionPed and GetInteriorFromEntity(p) == storeInt and #(GetEntityCoords(p) - cfg.center) <= 9.0 then
                if NetworkGetEntityIsNetworked(p) and not NetworkHasControlOfEntity(p) then
                    NetworkRequestControlOfEntity(p)
                end
                SetEntityAsMissionEntity(p, true, true)
                DeleteEntity(p)
            end
        end
    end
end

local function repairStoreDoors(cfg, rt)
    if not cfg or not rt then return end
    for _, d in ipairs(rt.frontDoors or {}) do
        if not IsDoorRegisteredWithSystem(d.hash) then
            AddDoorToSystem(d.hash, d.model, d.pos.x, d.pos.y, d.pos.z, false, false, false)
        end
        DoorSystemSetHoldOpen(d.hash, false)
        DoorSystemSetOpenRatio(d.hash, 0.0, false, true)
        DoorSystemSetDoorState(d.hash, 1, false, true)
        if DoesEntityExist(d.obj) then
            SetEntityHealth(d.obj, 1000)
            ClearEntityLastDamageEntity(d.obj)
            FreezeEntityPosition(d.obj, true)
        end
    end

    -- Repair & tidy staff door prop if streamed nearby
    local staffObj = findNearestObjectOfModel(cfg.center, cfg.radius, { [`v_ilev_247_offdorr`] = true })
    if staffObj ~= 0 and DoesEntityExist(staffObj) then
        SetEntityHealth(staffObj, 1000)
        ClearEntityLastDamageEntity(staffObj)
    end

    clearRegisterSwaps(rt)
end

local function syncClosedStoreGuard(storeId, cfg, rt)
    if not cfg or not rt then return end
    local st = getStoreState(storeId)
    local gCfg = Config.ClosedGuard
    local wantGuard = (st.closed == true) and (not gCfg or gCfg.enabled ~= false)

    if not wantGuard then
        deleteClosedGuard(rt)
        return
    end

    if rt.closedGuardPed and rt.closedGuardPed ~= 0 and DoesEntityExist(rt.closedGuardPed) then
        return
    end

    local mdl = (gCfg and gCfg.model) or `s_m_m_security_01`
    if not loadModel(mdl) then return end

    local gp = cfg.closedGuardPos or rt.outsideExitPos or cfg.outsideFallbackPos
    local okG, gz = GetGroundZFor_3dCoord(gp.x, gp.y, gp.z + 2.0, false)
    local spawnZ = okG and gz or gp.z

    local guard = CreatePed(4, mdl, gp.x, gp.y, spawnZ, gp.w or 180.0, false, false)
    if guard and guard ~= 0 and DoesEntityExist(guard) then
        SetEntityAsMissionEntity(guard, true, true)
        SetEntityInvincible(guard, true)
        SetEntityProofs(guard, true, true, true, true, true, true, true, true)
        SetEntityCanBeDamaged(guard, false)
        SetPedCanRagdoll(guard, false)
        SetPedCanRagdollFromPlayerImpact(guard, false)
        SetPedCanBeTargetted(guard, false)
        SetBlockingOfNonTemporaryEvents(guard, true)
        SetPedFleeAttributes(guard, 0, false)
        SetPedCombatAttributes(guard, 17, true)
        FreezeEntityPosition(guard, true)
        TaskStartScenarioInPlace(guard, (gCfg and gCfg.scenario) or 'WORLD_HUMAN_GUARD_STAND', 0, true)
        rt.closedGuardPed = guard
    end
    SetModelAsNoLongerNeeded(mdl)
end

local function applyFrontDoorsClosure(storeId, cfg, rt, force)
    if not rt then return end
    local st = getStoreState(storeId)
    local closed = (st.closed == true)
    local doorCount = #(rt.frontDoors or {})

    -- Avoid redundant CObject scans & door state writes when nothing changed (0.00ms near closed stores!)
    if not force and rt.appliedClosedState == closed and rt.appliedDoorCount == doorCount then
        if closed then
            syncClosedStoreGuard(storeId, cfg, rt)
        end
        return
    end
    rt.appliedClosedState = closed
    rt.appliedDoorCount   = doorCount

    if closed then
        repairStoreDoors(cfg, rt)
        syncClosedStoreGuard(storeId, cfg, rt)
    else
        deleteClosedGuard(rt)
        for _, d in ipairs(rt.frontDoors or {}) do
            if not IsDoorRegisteredWithSystem(d.hash) then
                AddDoorToSystem(d.hash, d.model, d.pos.x, d.pos.y, d.pos.z, false, false, false)
            end
            DoorSystemSetHoldOpen(d.hash, false)
            DoorSystemSetDoorState(d.hash, 0, false, true)
            if DoesEntityExist(d.obj) then FreezeEntityPosition(d.obj, false) end
        end
    end

    if closed then
        if not rt.closedGemId and rt.frontDoorCenter and GetResourceState('gem_interaction') == 'started' then
            rt.closedGemId = exports.gem_interaction:AddPoint({
                coords       = vector3(rt.frontDoorCenter.x, rt.frontDoorCenter.y, rt.frontDoorCenter.z + 0.15),
                viewDist     = 5.2,
                interactDist = 2.6,
                priority     = 8,
                label        = 'Store closed due to an incident',
                hintOnly     = true,
            })
        end
    elseif rt.closedGemId then
        if GetResourceState('gem_interaction') == 'started' then
            pcall(function() exports.gem_interaction:Remove(rt.closedGemId) end)
        end
        rt.closedGemId = nil
    end
end

-- =============================================================================
-- AUTO-DISCOVERY OF REAL MLO PROPS & ANIMATED `p_v_43_safe_s` UPGRADE
-- =============================================================================
local function discoverStoreProps(storeId, cfg, rt)
    clearSafeProps(rt)

    local officeFrontRef = vector3(cfg.center.x, cfg.center.y, cfg.safePos.z)

    -- 1. Wall Alarm Panel beside staff door (static MLO prop falls back cleanly to cfg.alarmPos AddPoint)
    rt.alarmObj = findNearestObjectOfModel(cfg.alarmPos, 1.1, ALARM_BOX_MODELS)
    if rt.alarmObj ~= 0 and DoesEntityExist(rt.alarmObj) then
        rt.alarmFaceOffset = getEntityFaceOffset(rt.alarmObj, officeFrontRef)
        rt.alarmPos = GetOffsetFromEntityInWorldCoords(rt.alarmObj, rt.alarmFaceOffset.x, rt.alarmFaceOffset.y, rt.alarmFaceOffset.z)
    else
        rt.alarmObj = 0
        rt.alarmFaceOffset = vector3(0.0, 0.0, 0.0)
        rt.alarmPos = cfg.alarmPos
    end

    -- 2. Stacked Green CCTV Monitor Rack (prioritizes security monitors over beige PC CRT!)
    local rackOrigin = cfg.cctvRackPos or cfg.dvrFallbackPos
    rt.cctvObj = findNearestObjectOfModel(rackOrigin, 3.2, CCTV_RACK_MODELS)
    if rt.cctvObj ~= 0 and DoesEntityExist(rt.cctvObj) then
        rt.cctvFaceOffset = getEntityFaceOffset(rt.cctvObj, officeFrontRef)
        rt.dvrPos = GetOffsetFromEntityInWorldCoords(rt.cctvObj, rt.cctvFaceOffset.x, rt.cctvFaceOffset.y, rt.cctvFaceOffset.z)
    else
        rt.cctvObj = 0
        rt.cctvFaceOffset = vector3(0.0, 0.0, 0.0)
        rt.dvrPos = rackOrigin
    end

    -- 3. Office PC CRT (used only as an anchor reference for the desk note)
    rt.dvrObj = findNearestObjectOfModel(cfg.dvrFallbackPos, 3.8, OFFICE_PC_MODELS)

    -- 4. Safe discovery + static-to-animated `p_v_43_safe_s` upgrade (zero MLO edits!)
    local foundSafe = findNearestObjectOfModel(cfg.safePos, 2.5, SAFE_ALL_MODELS)
    rt.safeFaceOffset = vector3(0.0, 0.0, 0.0)
    rt.safePos = cfg.safePos

    if foundSafe ~= 0 and DoesEntityExist(foundSafe) then
        local mdl = GetEntityModel(foundSafe)
        local sp = GetEntityCoords(foundSafe)
        local sh = GetEntityHeading(foundSafe)

        if SAFE_STATIC_MODELS[mdl] then
            local dynMdl = `p_v_43_safe_s`
            if loadModel(dynMdl) then
                local staticMin = GetModelDimensions(mdl)
                local dynMin    = GetModelDimensions(dynMdl)
                local alignedZ  = sp.z + staticMin.z - dynMin.z
                CreateModelHide(sp.x, sp.y, sp.z, 1.2, mdl, true)
                rt.hiddenSafe = { x = sp.x, y = sp.y, z = sp.z, model = mdl }
                local newSafe = CreateObjectNoOffset(dynMdl, sp.x, sp.y, alignedZ, false, false, false)
                if newSafe ~= 0 and DoesEntityExist(newSafe) then
                    rt.safeAnchorPos = vector3(sp.x, sp.y, alignedZ)
                    rt.safeAnchorHdg = sh
                    rt.safeObj       = newSafe
                    rt.safeSpawned   = true
                    pinSafeObject(rt)
                    local storeInt = GetInteriorAtCoords(cfg.center.x, cfg.center.y, cfg.center.z)
                    if storeInt ~= 0 then
                        ForceRoomForEntity(newSafe, storeInt, GetRoomKeyFromEntity(PlayerPedId()))
                    end
                else
                    RemoveModelHide(sp.x, sp.y, sp.z, 1.2, mdl, true)
                    rt.hiddenSafe = nil
                end
                SetModelAsNoLongerNeeded(dynMdl)
            end
        else
            rt.safeAnchorPos = sp
            rt.safeAnchorHdg = sh
            rt.safeObj       = foundSafe
            rt.safeSpawned   = false
            pinSafeObject(rt)
        end

        if rt.safeObj ~= 0 and DoesEntityExist(rt.safeObj) then
            rt.safeFaceOffset = getEntityFaceOffset(rt.safeObj, officeFrontRef)
            rt.safePos = GetOffsetFromEntityInWorldCoords(rt.safeObj, rt.safeFaceOffset.x, rt.safeFaceOffset.y, rt.safeFaceOffset.z)
        end
    end
end

-- =============================================================================
-- LIVE CROWD-CONTROL, IDLE BROWSING & STAGGERED HOLDUP CHOREOGRAPHY
-- =============================================================================
local function playSpeechSafe(ped, speechName)
    if ped and ped ~= 0 and DoesEntityExist(ped) and not IsEntityDead(ped) then
        pcall(PlayPedAmbientSpeechNative, ped, speechName, 'SPEECH_PARAMS_FORCE_SHOUTED')
    end
end

local function getPersonalityDelays(st, npcKey)
    local trait = st and st.npcPersonalities and st.npcPersonalities[npcKey] or 'nervous'
    local pCfg = Config.NpcPersonalities and Config.NpcPersonalities[trait]
    local lo = (pCfg and pCfg.reactionMin) or 220
    local hi = (pCfg and pCfg.reactionMax) or 520
    return math.random(lo, hi), trait
end

local function applySingleNpcVisual(storeId, ped, state, lastState, isClerk, staggerIdx, rt)
    if ped == 0 or not DoesEntityExist(ped) or IsEntityDead(ped) then return state end
    local isOwner = NetworkHasControlOfEntity(ped)
    local npcKey  = isClerk and 'clerk' or ('shopper_' .. tostring(staggerIdx or 1))
    local st      = getStoreState(storeId)
    local bar     = storeBars[storeId] and storeBars[storeId][npcKey] or nil

    -- Diegetic low-nerve telegraphing: when bar < 35% and nobody is aiming, NPC visibly glances/fidgets before acting!
    if state == lastState then
        if state == 'hands_up' or state == 'scared' then
            local isLow = bar and bar.low == true
            local wasLow = rt and rt.npcLowTelegraph and rt.npcLowTelegraph[npcKey] == true
            if isLow and not wasLow then
                if rt then
                    rt.npcLowTelegraph = rt.npcLowTelegraph or {}
                    rt.npcLowTelegraph[npcKey] = true
                end
                setPedMood(ped, 'shocked_1')
                if isOwner and isClerk and loadAnimDict('mp_am_hold_up') then
                    TaskPlayAnim(ped, 'mp_am_hold_up', 'cower_loop', 3.0, -3.0, -1, 49, 0.0, false, false, false)
                end
                playSpeechSafe(ped, 'GENERIC_SHOCKED_MED')
            elseif not isLow and wasLow then
                if rt and rt.npcLowTelegraph then rt.npcLowTelegraph[npcKey] = false end
                setPedMood(ped, 'mood_stressed_1')
                if isOwner and isClerk and state == 'hands_up' and loadAnimDict('mp_am_hold_up') then
                    TaskPlayAnim(ped, 'mp_am_hold_up', 'handsup_base', 3.0, -3.0, -1, 49, 0.0, false, false, false)
                end
            end
            -- Subtle head-tracking when aimed at so NPCs stay locked on the robber's gun
            if bar and bar.aimed == true then
                TaskLookAtEntity(ped, PlayerPedId(), 1200, 2048, 3)
            end
        elseif isOwner and state == 'tied' then
            if not IsEntityPlayingAnim(ped, 'random@arrests', 'kneeling_arrest_idle', 3) then
                if loadAnimDict('random@arrests') then
                    TaskPlayAnim(ped, 'random@arrests', 'kneeling_arrest_idle', 4.0, -4.0, -1, 1, 0.0, false, false, false)
                end
            end
        end
        return state
    end

    if rt and rt.npcLowTelegraph then
        rt.npcLowTelegraph[npcKey] = false
    end

    -- Apply facial mood rigging across ALL clients (purely visual, zero network conflict!)
    if state == 'hands_up' or state == 'scared' or state == 'calling_911' or state == 'reported' or state == 'tied' or state == 'fleeing' then
        setPedMood(ped, state == 'scared' and 'shocked_1' or 'mood_stressed_1')
    elseif state == 'confronting' or state == 'armed' or state == 'hero' then
        setPedMood(ped, 'mood_angry_1')
    elseif state == 'idle' then
        setPedMood(ped, 'mood_normal_1')
    end

    -- Non-owners only trigger local voice cues; ONLY the OneSync entity owner drives movement/anim tasks
    -- so two partners never fight over the same networked NPC!
    if not isOwner then
        if (state == 'hands_up' or state == 'scared') and (lastState == 'idle' or lastState == nil) then
            playSpeechSafe(ped, 'GENERIC_FRIGHTENED_HIGH')
        elseif state == 'confronting' and isClerk then
            playSpeechSafe(ped, 'GENERIC_INSULT_HIGH')
        elseif state == 'alerted' and isClerk then
            playSpeechSafe(ped, 'GENERIC_FRIGHTENED_HIGH')
        elseif (state == 'armed' and isClerk) or (state == 'hero' and not isClerk) then
            playSpeechSafe(ped, 'GENERIC_INSULT_HIGH')
        elseif state == 'fleeing' and not isClerk then
            playSpeechSafe(ped, 'GENERIC_FRIGHTENED_HIGH')
        end
        return state
    end

    if state == 'hands_up' then
        local baseDelay, trait = getPersonalityDelays(st, npcKey)
        local delayMs = (lastState == 'idle' or lastState == nil) and (baseDelay + (staggerIdx or 0) * 140) or 0
        CreateThread(function()
            if delayMs > 0 then Wait(delayMs) end
            if not DoesEntityExist(ped) or IsEntityDead(ped) or not NetworkHasControlOfEntity(ped) then return end
            FreezeEntityPosition(ped, false)
            ClearPedTasks(ped)
            TaskTurnPedToFaceEntity(ped, PlayerPedId(), 550)
            TaskLookAtEntity(ped, PlayerPedId(), 5000, 2048, 3)
            if isClerk then
                if loadAnimDict('mp_am_hold_up') then
                    TaskPlayAnim(ped, 'mp_am_hold_up', 'handsup_enter', 4.0, -4.0, 750, 48, 0.0, false, false, false)
                    Wait(580)
                    if DoesEntityExist(ped) and not IsEntityDead(ped) and NetworkHasControlOfEntity(ped) then
                        TaskPlayAnim(ped, 'mp_am_hold_up', 'handsup_base', 4.0, -4.0, -1, 49, 0.0, false, false, false)
                    end
                else
                    TaskHandsUp(ped, -1, PlayerPedId(), -1, false)
                end
            else
                local cower = (trait == 'timid') or (((staggerIdx or 0) % 2 == 1) and trait ~= 'stubborn')
                if cower and loadAnimDict('amb@code_human_cower@male@react_cowering') then
                    TaskPlayAnim(ped, 'amb@code_human_cower@male@react_cowering', 'base_back_left', 4.0, -4.0, -1, 49, 0.0, false, false, false)
                elseif loadAnimDict('random@mugging3') then
                    TaskPlayAnim(ped, 'random@mugging3', 'handsup_standing_base', 4.0, -4.0, -1, 49, 0.0, false, false, false)
                else
                    TaskHandsUp(ped, -1, PlayerPedId(), -1, false)
                end
            end
            if lastState == 'idle' or lastState == nil then
                playSpeechSafe(ped, 'GENERIC_FRIGHTENED_HIGH')
            end
        end)
    elseif state == 'scared' and isClerk then
        local delayMs = (lastState == 'idle' or lastState == nil) and getPersonalityDelays(st, npcKey) or 0
        CreateThread(function()
            if delayMs > 0 then Wait(delayMs) end
            if not DoesEntityExist(ped) or IsEntityDead(ped) or not NetworkHasControlOfEntity(ped) then return end
            FreezeEntityPosition(ped, false)
            ClearPedTasks(ped)
            TaskTurnPedToFaceEntity(ped, PlayerPedId(), 550)
            TaskLookAtEntity(ped, PlayerPedId(), 4000, 2048, 3)
            if loadAnimDict('mp_am_hold_up') then
                TaskPlayAnim(ped, 'mp_am_hold_up', 'cower_loop', 4.0, -4.0, -1, 49, 0.0, false, false, false)
            elseif loadAnimDict('amb@code_human_cower@male@react_cowering') then
                TaskPlayAnim(ped, 'amb@code_human_cower@male@react_cowering', 'base_back_left', 4.0, -4.0, -1, 49, 0.0, false, false, false)
            end
            playSpeechSafe(ped, 'GENERIC_FRIGHTENED_MED')
        end)
    elseif state == 'confronting' and isClerk then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
        TaskTurnPedToFaceEntity(ped, PlayerPedId(), 650)
        TaskLookAtEntity(ped, PlayerPedId(), 4000, 2048, 3)
        playSpeechSafe(ped, 'GENERIC_INSULT_HIGH')
        if loadAnimDict('gestures@m@standing@casual') then
            TaskPlayAnim(ped, 'gestures@m@standing@casual', 'gesture_damn', 4.0, -4.0, 2200, 48, 0.0, false, false, false)
        end
    elseif state == 'alerted' and isClerk then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
        playSpeechSafe(ped, 'GENERIC_FRIGHTENED_HIGH')
        TaskUseMobilePhoneTimed(ped, 4500)
    elseif state == 'tied' then
        -- Smooth knee-drop transition instead of abrupt ClearPedTasksImmediately snap!
        CreateThread(function()
            if not DoesEntityExist(ped) or IsEntityDead(ped) or not NetworkHasControlOfEntity(ped) then return end
            FreezeEntityPosition(ped, false)
            ClearPedTasks(ped)
            if loadAnimDict('random@arrests') then
                TaskPlayAnim(ped, 'random@arrests', 'idle_2_hands_up', 4.0, -4.0, 950, 2, 0.0, false, false, false)
                Wait(750)
                if DoesEntityExist(ped) and not IsEntityDead(ped) and NetworkHasControlOfEntity(ped) then
                    TaskPlayAnim(ped, 'random@arrests', 'kneeling_arrest_idle', 4.0, -4.0, -1, 1, 0.0, false, false, false)
                end
            end
            if DoesEntityExist(ped) and not IsEntityDead(ped) then
                TaskLookAtEntity(ped, PlayerPedId(), 5000, 2048, 3)
                FreezeEntityPosition(ped, true)
            end
        end)
    elseif state == 'armed' and isClerk then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
        local meleeWep = Config.ClerkMeleeWeapon or `WEAPON_BAT`
        GiveWeaponToPed(ped, meleeWep, 1, false, true)
        SetPedCombatAttributes(ped, 46, true)
        SetPedCombatAttributes(ped, 5, true)
        playSpeechSafe(ped, 'GENERIC_INSULT_HIGH')
        TaskCombatPed(ped, PlayerPedId(), 0, 16)
    elseif state == 'hero' and not isClerk then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
        SetPedCombatAttributes(ped, 46, true)
        playSpeechSafe(ped, 'GENERIC_INSULT_HIGH')
        TaskCombatPed(ped, PlayerPedId(), 0, 16)
    elseif state == 'fleeing' and not isClerk then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
        playSpeechSafe(ped, 'GENERIC_FRIGHTENED_HIGH')
        local exitPos = rt and rt.outsideExitPos or nil
        if exitPos then
            TaskFollowNavMeshToCoord(ped, exitPos.x, exitPos.y, exitPos.z, 2.6, 12000, 0.5, false, exitPos.w or 180.0)
        else
            TaskSmartFleePed(ped, PlayerPedId(), 45.0, -1, false, false)
        end
    elseif state == 'calling_911' then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
        TaskLookAtEntity(ped, PlayerPedId(), 2500, 2048, 3)
        playSpeechSafe(ped, 'GENERIC_FRIGHTENED_HIGH')
        TaskUseMobilePhoneTimed(ped, Config.WitnessCallDurationMs or 6000)
    elseif state == 'reported' then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
        if loadAnimDict('amb@code_human_cower@male@react_cowering') then
            TaskPlayAnim(ped, 'amb@code_human_cower@male@react_cowering', 'base_back_left', 4.0, -4.0, -1, 49, 0.0, false, false, false)
        end
    elseif state == 'idle' then
        FreezeEntityPosition(ped, false)
        ClearPedTasks(ped)
    end
    return state
end

local function applyNpcCrowdState(storeId, cfg, rt)
    local netInfo = storeNpcsNet[storeId]
    if not netInfo then return end
    local st = getStoreState(storeId)

    local clerk = resolveNetPed(netInfo.clerkNet)
    if clerk ~= 0 then
        local cState = st.clerkState or (st.handsUp and 'hands_up' or 'idle')
        rt.appliedClerkState = applySingleNpcVisual(storeId, clerk, cState, rt.appliedClerkState, true, 0, rt)
    end

    for idx, sNet in pairs(netInfo.shoppers or {}) do
        local sp = resolveNetPed(sNet)
        if sp ~= 0 then
            local sState = st.shopperStates[idx] or (st.handsUp and 'hands_up' or 'idle')
            rt.appliedShopperStates[idx] = applySingleNpcVisual(storeId, sp, sState, rt.appliedShopperStates[idx], false, idx, rt)
        end
    end
end

-- Owner-driven pre-robbery life: clerk scenarios & shoppers browsing real aisles!
local function updateAmbientNpcLife(storeId, cfg, rt, playerPed, now)
    local netInfo = storeNpcsNet[storeId]
    if not netInfo then return end
    local st = getStoreState(storeId)
    if st.closed then return end

    -- Clerk behind-counter idle life
    local clerk = resolveNetPed(netInfo.clerkNet)
    if clerk ~= 0 and not IsEntityDead(clerk) and (st.clerkState == 'idle' or not st.clerkState) then
        if NetworkHasControlOfEntity(clerk) then
            if now >= (rt.clerkNextScenarioAt or 0) then
                local sc = CLERK_IDLE_SCENARIOS[math.random(1, #CLERK_IDLE_SCENARIOS)]
                TaskStartScenarioInPlace(clerk, sc, 0, true)
                rt.clerkNextScenarioAt = now + math.random(25000, 40000)
            end
        end
    end

    -- Shopper aisle browsing AI
    local spots = cfg.browseSpots
    if not spots or #spots == 0 then return end

    for idx, sNet in pairs(netInfo.shoppers or {}) do
        local sp = resolveNetPed(sNet)
        local ss = st.shopperStates[idx] or (st.handsUp and 'hands_up' or 'idle')
        if sp ~= 0 and not IsEntityDead(sp) and ss == 'idle' and NetworkHasControlOfEntity(sp) then
            local ai = rt.shopperAi[idx]
            if not ai then
                ai = { state = 'pause', spotIdx = ((idx - 1) % #spots) + 1, untilMs = now + math.random(1800, 4200) }
                rt.shopperAi[idx] = ai
            end

            if ai.state == 'walking' then
                local target = spots[ai.spotIdx]
                local dist = #(GetEntityCoords(sp) - vector3(target.x, target.y, target.z))
                if dist <= 0.75 or now >= ai.untilMs then
                    ai.state = 'pause'
                    ai.untilMs = now + math.random(7000, 14000)
                    SetEntityHeading(sp, target.w or GetEntityHeading(sp))
                    local sc = SHOPPER_IDLE_SCENARIOS[math.random(1, #SHOPPER_IDLE_SCENARIOS)]
                    TaskStartScenarioInPlace(sp, sc, 0, true)
                end
            elseif now >= ai.untilMs then
                -- Pick a waypoint not occupied by another shopper
                local used = {}
                for oIdx, oAi in pairs(rt.shopperAi) do
                    if oIdx ~= idx and oAi.spotIdx then used[oAi.spotIdx] = true end
                end
                local candidates = {}
                for si = 1, #spots do
                    if not used[si] and si ~= ai.spotIdx then
                        candidates[#candidates + 1] = si
                    end
                end
                local nextIdx = #candidates > 0 and candidates[math.random(1, #candidates)] or ((ai.spotIdx % #spots) + 1)
                local target = spots[nextIdx]
                ai.spotIdx = nextIdx
                ai.state = 'walking'
                ai.untilMs = now + 12000
                ClearPedTasks(sp)
                TaskFollowNavMeshToCoord(sp, target.x, target.y, target.z, 1.05, 11000, 0.35, false, target.w or 0.0)
            end
        end
    end
end

local function registerNpcWalletInteractions(storeId, rt)
    clearGemList(rt.npcGemIds)
    rt.npcGemIds = {}
    if GetResourceState('gem_interaction') ~= 'started' then return end

    local netInfo = storeNpcsNet[storeId]
    if not netInfo then return end

    -- Clerk interaction: Aim weapon -> Demand Empty Register (only if unlooted!) / Demand Safe Code;
    -- Close range -> Zip Tie Clerk / Take Clerk Wallet
    local clerk = resolveNetPed(netInfo.clerkNet)
    if clerk ~= 0 then
        local function isAimingArmed()
            local p = PlayerPedId()
            return IsPlayerFreeAiming(PlayerId()) and GetSelectedPedWeapon(p) ~= `WEAPON_UNARMED`
        end
        local function isCloseToClerk()
            return DoesEntityExist(clerk) and #(GetEntityCoords(PlayerPedId()) - GetEntityCoords(clerk)) <= 2.35
        end
        local function getFirstUnlootedRegisterKey(st)
            for _, rk in ipairs(rt.registerKeys or {}) do
                if not st.registersLooted[rk] and not isLockedByOther(st, 'register:' .. rk) then
                    return rk
                end
            end
            return nil
        end
        local function clerkCanTie()
            local st = getStoreState(storeId)
            return hasZipTie and not isBusy and not st.closed and not isLockedByOther(st, 'clerk_tie')
                and (st.clerkState == 'hands_up' or st.clerkState == 'scared' or st.clerkState == 'calling_911' or st.clerkState == 'reported')
                and isCloseToClerk() and not IsEntityDead(clerk)
        end
        local function clerkCanTill()
            local st = getStoreState(storeId)
            return not isBusy and not st.closed and not isLockedByOther(st, 'clerk_till')
                and (st.clerkState == 'hands_up' or st.clerkState == 'scared')
                and not st.clerkEmptiedTill
                and isAimingArmed()
                and getFirstUnlootedRegisterKey(st) ~= nil
                and DoesEntityExist(clerk) and not IsEntityDead(clerk)
        end
        local function clerkCanWallet()
            local st = getStoreState(storeId)
            return not isBusy and not st.closed and not isLockedByOther(st, 'wallet:clerk')
                and (st.clerkState == 'hands_up' or st.clerkState == 'scared' or st.clerkState == 'tied' or st.clerkState == 'reported')
                and not st.walletsLooted['clerk']
                and isCloseToClerk() and not IsEntityDead(clerk)
        end
        local function clerkCanCode()
            local st = getStoreState(storeId)
            return not isBusy and not st.closed and not isLockedByOther(st, 'clerk_code')
                and (st.clerkState == 'hands_up' or st.clerkState == 'scared' or st.clerkState == 'tied' or st.clerkState == 'reported')
                and not st.safeCracked and not st.codeDiscovered
                and isAimingArmed()
                and DoesEntityExist(clerk) and not IsEntityDead(clerk)
        end

        local function doZipTieClerk()
            runAnimatedAction({
                storeId    = storeId,
                lockKey    = 'clerk_tie',
                label      = 'Zip Tying Clerk...',
                faceCoords = GetEntityCoords(clerk),
                duration   = Config.HoldTimes.zipTie or 2000,
                dict       = 'mp_arresting',
                loopAnim   = 'a_uncuff',
                flag       = 49,
                unarm      = true,
                onComplete = function()
                    playSfx('zip_tie', 0.72)
                    TriggerServerEvent('gem_robbery:zipTieNpc', storeId, 'clerk')
                end,
            })
        end

        local function doWalletClerk()
            runAnimatedAction({
                storeId    = storeId,
                lockKey    = 'wallet:clerk',
                label      = 'Taking Clerk Wallet...',
                faceCoords = GetEntityCoords(clerk),
                duration   = Config.HoldTimes.wallet,
                dict       = 'mp_common',
                loopAnim   = 'givetake1_a',
                flag       = 49,
                unarm      = false,
                prop       = { model = `prop_anim_cash_note`, bone = 57005, ox = 0.10, oy = 0.02, oz = 0.0, rx = 0.0, ry = 0.0, rz = 0.0, delayMs = 420 },
                onStart    = function()
                    if DoesEntityExist(clerk) and not IsEntityDead(clerk) and NetworkHasControlOfEntity(clerk) then
                        local stCur = getStoreState(storeId)
                        if stCur.clerkState ~= 'tied' and loadAnimDict('mp_common') then
                            TaskPlayAnim(clerk, 'mp_common', 'givetake1_b', 4.0, -4.0, 1200, 48, 0.0, false, false, false)
                        end
                    end
                end,
                onComplete = function()
                    playSfx('cash_bag', 0.50)
                    TriggerServerEvent('gem_robbery:takeWallet', storeId, 'clerk')
                end,
            })
        end

        local function doDemandCode()
            runAnimatedAction({
                storeId    = storeId,
                lockKey    = 'clerk_code',
                label      = 'Demanding Safe Code...',
                faceCoords = GetEntityCoords(clerk),
                duration   = Config.HoldTimes.demandCode or 1800,
                dict       = nil,
                unarm      = false,
                allowAim   = true,
                onStart    = function()
                    if DoesEntityExist(clerk) and not IsEntityDead(clerk) then
                        setPedMood(clerk, 'shocked_1')
                        TaskLookAtEntity(clerk, PlayerPedId(), 2500, 2048, 3)
                        playSpeechSafe(clerk, 'GENERIC_FRIGHTENED_HIGH')
                    end
                end,
                onComplete = function()
                    TriggerServerEvent('gem_robbery:demandSafeCode', storeId)
                end,
            })
        end

        local id = exports.gem_interaction:AddBone(clerk, 'SKEL_Spine3', {
            viewDist     = 5.5,
            interactDist = 4.2,
            priority     = 6,
            label        = function()
                if clerkCanTill() then return 'Demand Empty Register' end
                if clerkCanCode() then return 'Demand Safe Code' end
                if clerkCanTie() then return 'Zip Tie Clerk' end
                return 'Take Clerk Wallet'
            end,
            canInteract  = function()
                return clerkCanTill() or clerkCanCode() or clerkCanTie() or clerkCanWallet()
            end,
            onSelect     = function()
                if clerkCanTill() then
                    local preferredKey = getFirstUnlootedRegisterKey(getStoreState(storeId))
                    if not preferredKey then return end
                    local clerkBagProp = 0
                    local tillDur = Config.HoldTimes.clerkTill or 3600
                    runAnimatedAction({
                        storeId    = storeId,
                        lockKey    = 'clerk_till',
                        label      = 'Pressuring Clerk...',
                        faceCoords = GetEntityCoords(clerk),
                        duration   = tillDur,
                        dict       = nil,
                        unarm      = false,
                        allowAim   = true,
                        beforeAnim = function()
                            if DoesEntityExist(clerk) and not IsEntityDead(clerk) then
                                setPedMood(clerk, 'shocked_1')
                                playSpeechSafe(clerk, 'SHOP_GIVE_CASH')
                                if NetworkHasControlOfEntity(clerk) and loadAnimDict('mp_am_hold_up') then
                                    TaskPlayAnim(clerk, 'mp_am_hold_up', 'holdup_victim_20s', 4.0, -4.0, tillDur + 300, 1, 0.0, false, false, false)
                                end
                                -- Mid-animation: clerk pulls out & fills a physical cash bag before placing it on counter!
                                SetTimeout(math.floor(tillDur * 0.45), function()
                                    if isBusy and DoesEntityExist(clerk) and not IsEntityDead(clerk) then
                                        playSfx('cash_bag', 0.48)
                                        clerkBagProp = attachActionProp(clerk, `prop_poly_bag_01`, 57005, 0.14, 0.02, -0.04, 0.0, 90.0, 0.0)
                                    end
                                end)
                            end
                        end,
                        onCancel   = function()
                            detachActionProp(clerkBagProp)
                            clerkBagProp = 0
                        end,
                        onComplete = function()
                            detachActionProp(clerkBagProp)
                            clerkBagProp = 0
                            if DoesEntityExist(clerk) and not IsEntityDead(clerk) and NetworkHasControlOfEntity(clerk) and loadAnimDict('mp_am_hold_up') then
                                TaskPlayAnim(clerk, 'mp_am_hold_up', 'handsup_base', 4.0, -4.0, -1, 49, 0.0, false, false, false)
                            end
                            TriggerServerEvent('gem_robbery:clerkEmptyTill', storeId, preferredKey)
                        end,
                    })
                elseif clerkCanCode() then
                    doDemandCode()
                elseif clerkCanTie() then
                    doZipTieClerk()
                elseif clerkCanWallet() then
                    doWalletClerk()
                end
            end,
            secondary    = {
                key         = 'G',
                label       = function()
                    if clerkCanTill() and clerkCanCode() then return 'Demand Safe Code' end
                    if clerkCanTie() and (clerkCanTill() or clerkCanCode()) then return 'Zip Tie Clerk' end
                    return 'Take Clerk Wallet'
                end,
                canInteract = function()
                    if clerkCanTill() and clerkCanCode() then return true end
                    if clerkCanTie() and (clerkCanTill() or clerkCanCode()) then return true end
                    return (clerkCanTill() or clerkCanCode() or clerkCanTie()) and clerkCanWallet()
                end,
                onSelect    = function()
                    if clerkCanTill() and clerkCanCode() then
                        doDemandCode()
                    elseif clerkCanTie() and (clerkCanTill() or clerkCanCode()) then
                        doZipTieClerk()
                    elseif clerkCanWallet() then
                        doWalletClerk()
                    end
                end,
            },
        })
        trackGemId(rt, id, true)
    end

    -- Shopper / Witness interactions: Zip Tie Witness & Take Wallet
    for idx, sNet in pairs(netInfo.shoppers or {}) do
        local npc = resolveNetPed(sNet)
        if npc ~= 0 then
            local shopperIdx = idx
            local key = 'shopper_' .. idx
            local tieLockKey = 'shopper_tie:' .. idx
            local walLockKey = 'wallet:' .. key
            local function canTieWitness()
                local st = getStoreState(storeId)
                local ss = st.shopperStates[shopperIdx] or (st.handsUp and 'hands_up' or 'idle')
                return hasZipTie and not isBusy and not st.closed and not isLockedByOther(st, tieLockKey)
                    and DoesEntityExist(npc) and not IsEntityDead(npc)
                    and (ss == 'hands_up' or ss == 'fleeing' or ss == 'calling_911')
            end
            local function canTakeWallet()
                local st = getStoreState(storeId)
                local ss = st.shopperStates[shopperIdx] or (st.handsUp and 'hands_up' or 'idle')
                return not isBusy and not st.closed and not isLockedByOther(st, walLockKey)
                    and DoesEntityExist(npc) and not IsEntityDead(npc)
                    and (ss == 'hands_up' or ss == 'tied') and not st.walletsLooted[key]
            end

            local function doTakeWitnessWallet()
                runAnimatedAction({
                    storeId    = storeId,
                    lockKey    = walLockKey,
                    label      = 'Taking Wallet...',
                    faceCoords = GetEntityCoords(npc),
                    duration   = Config.HoldTimes.wallet,
                    dict       = 'mp_common',
                    loopAnim   = 'givetake1_a',
                    flag       = 49,
                    unarm      = false,
                    prop       = { model = `prop_anim_cash_note`, bone = 57005, ox = 0.10, oy = 0.02, oz = 0.0, rx = 0.0, ry = 0.0, rz = 0.0, delayMs = 420 },
                    onStart    = function()
                        if DoesEntityExist(npc) and not IsEntityDead(npc) and NetworkHasControlOfEntity(npc) then
                            local ssNow = getStoreState(storeId).shopperStates[shopperIdx]
                            if ssNow ~= 'tied' and loadAnimDict('mp_common') then
                                TaskPlayAnim(npc, 'mp_common', 'givetake1_b', 4.0, -4.0, 1200, 48, 0.0, false, false, false)
                            end
                        end
                    end,
                    onComplete = function()
                        playSfx('cash_bag', 0.50)
                        TriggerServerEvent('gem_robbery:takeWallet', storeId, key)
                    end,
                })
            end

            local id = exports.gem_interaction:AddBone(npc, 'SKEL_Spine3', {
                viewDist     = 4.6,
                interactDist = 2.2,
                priority     = 6,
                label        = function()
                    if canTieWitness() then return 'Zip Tie Witness' end
                    return 'Take Wallet'
                end,
                canInteract  = function()
                    return canTieWitness() or canTakeWallet()
                end,
                onSelect     = function()
                    if canTieWitness() then
                        runAnimatedAction({
                            storeId    = storeId,
                            lockKey    = tieLockKey,
                            label      = 'Zip Tying Witness...',
                            faceCoords = GetEntityCoords(npc),
                            duration   = Config.HoldTimes.zipTie or 2000,
                            dict       = 'mp_arresting',
                            loopAnim   = 'a_uncuff',
                            flag       = 49,
                            unarm      = true,
                            onComplete = function()
                                playSfx('zip_tie', 0.72)
                                TriggerServerEvent('gem_robbery:zipTieNpc', storeId, key)
                            end,
                        })
                    elseif canTakeWallet() then
                        doTakeWitnessWallet()
                    end
                end,
                secondary    = {
                    key         = 'G',
                    label       = 'Take Wallet',
                    canInteract = function()
                        return canTieWitness() and canTakeWallet()
                    end,
                    onSelect    = doTakeWitnessWallet,
                },
            })
            trackGemId(rt, id, true)
        end
    end
end

-- =============================================================================
-- REGISTER FACE-LOCKED MLO INTERACTIONS (DECLUTTERED BACK OFFICE!)
-- =============================================================================
local function registerStoreInteractions(storeId, cfg, rt)
    clearGemList(rt.gemIds)
    rt.gemIds = {}
    if GetResourceState('gem_interaction') ~= 'started' then return end

    -- 1. Cash Registers (`prop_till_01` -> deterministic spatial keys so ALL partners map the exact same register!)
    rt.registerMap  = {}
    rt.registerKeys = {}
    rt.firstTillObj = 0
    local objs = GetGamePool('CObject')
    local tillHash = `prop_till_01`
    local foundTills = {}
    for i = 1, #objs do
        local o = objs[i]
        if DoesEntityExist(o) and GetEntityModel(o) == tillHash then
            local op = GetEntityCoords(o)
            if #(op - cfg.center) <= cfg.radius then
                foundTills[#foundTills + 1] = {
                    obj = o,
                    pos = op,
                    kx  = math.floor(op.x * 10.0 + 0.5),
                    ky  = math.floor(op.y * 10.0 + 0.5),
                }
            end
        end
    end
    table.sort(foundTills, function(a, b)
        if a.kx ~= b.kx then return a.kx < b.kx end
        return a.ky < b.ky
    end)

    for i = 1, #foundTills do
        local t = foundTills[i]
        local regObj = t.obj
        local regPos = t.pos
        local regKey = ('reg_%d_%d'):format(t.kx, t.ky)
        local lockKey = 'register:' .. regKey
        if rt.firstTillObj == 0 then rt.firstTillObj = regObj end
        rt.registerMap[regKey] = regPos
        rt.registerKeys[#rt.registerKeys + 1] = regKey

        trackGemId(rt, exports.gem_interaction:AddEntity(regObj, {
            offset       = vector3(0.0, 0.0, 0.16),
            viewDist     = 3.4,
            interactDist = 1.85,
            priority     = 4,
            requireLos   = true,
            label        = 'Empty Cash Register',
            warning      = function()
                return not getStoreState(storeId).alarmDisabled
            end,
            canInteract  = function()
                local st = getStoreState(storeId)
                return not isBusy and not st.closed
                    and not st.registersLooted[regKey]
                    and not isLockedByOther(st, lockKey)
                    and getStoreArea(storeId, cfg, PlayerPedId()) == 'front'
            end,
            onSelect     = function()
                local curSt = getStoreState(storeId)
                if not curSt.active or curSt.clerkState == 'idle' then
                    TriggerServerEvent('gem_robbery:startRobbery', storeId, 'register', false)
                end
                runAnimatedAction({
                    storeId     = storeId,
                    lockKey     = lockKey,
                    label       = 'Emptying Register...',
                    faceCoords  = regPos,
                    preservePos = true,
                    beforeAnim  = function() alignPedToTill(regObj) end,
                    enterAnim   = 'enter',
                    enterMs     = 550,
                    onEnterDone = function()
                        -- Pop the register drawer right as the player hits the latch!
                        PlaySoundFromCoord(-1, 'Cash_Register_Open', regPos.x, regPos.y, regPos.z, 'HUD_FRONTEND_DEFAULT_SOUNDSET', false, 8.0, false)
                        if not rt.swappedTills[regKey] then
                            CreateModelSwap(regPos.x, regPos.y, regPos.z, 0.45, `prop_till_01`, `prop_till_01_dam`, false)
                            rt.swappedTills[regKey] = regPos
                        end
                    end,
                    duration    = math.max(1800, (Config.HoldTimes.register or 3800) - 900),
                    dict        = 'oddjobs@shop_robbery@rob_till',
                    loopAnim    = 'loop',
                    exitAnim    = 'exit',
                    exitMs      = 550,
                    flag        = 49,
                    unarm       = true,
                    prop        = { model = `prop_anim_cash_pile_01`, bone = 57005, ox = 0.11, oy = 0.03, oz = -0.02, rx = 20.0, ry = 85.0, rz = 0.0, delayMs = 620 },
                    loopSfx     = { name = 'cash_bag', vol = 0.42, intervalMs = 1050 },
                    onCancel    = function()
                        local stNow = getStoreState(storeId)
                        if not stNow.registersLooted[regKey] and rt.swappedTills[regKey] then
                            RemoveModelSwap(regPos.x, regPos.y, regPos.z, 0.45, `prop_till_01`, `prop_till_01_dam`, false)
                            rt.swappedTills[regKey] = nil
                        end
                    end,
                    onComplete  = function()
                        playSfx('cash_bag', 0.72)
                        TriggerServerEvent('gem_robbery:lootRegister', storeId, regKey)
                        PlaySoundFrontend(-1, 'PICK_UP', 'HUD_FRONTEND_DEFAULT_SOUNDSET', true)
                    end,
                })
            end,
        }))
    end

    -- 2. Wall Alarm / Breaker Box (face-locked entity anchor, decluttered rear radius + co-op lock!)
    local alarmOpts = {
        viewDist     = 2.15,
        interactDist = 1.65,
        priority     = 6,
        requireLos   = true,
        label        = function()
            local st = getStoreState(storeId)
            if st.alarmTriggered and not st.alarmDisabled then
                return 'Silence Alarm Panel'
            end
            return 'Disable Alarm Panel'
        end,
        canInteract  = function()
            local st = getStoreState(storeId)
            return not isBusy and not st.closed and not st.alarmDisabled
                and not isLockedByOther(st, 'alarm')
                and getStoreArea(storeId, cfg, PlayerPedId()) == 'rear'
        end,
        onSelect     = function()
            if isBusy then return end
            isBusy = true
            CreateThread(function()
                local granted, reason = claimLock(storeId, 'alarm', 6000)
                if not granted then
                    if reason == 'busy' then notify('Your partner is already on the alarm.', 'warning') end
                    isBusy = false
                    return
                end

                local ped = PlayerPedId()
                local prevWeapon = GetSelectedPedWeapon(ped)
                local shouldUnarm = (prevWeapon ~= `WEAPON_UNARMED`)
                if shouldUnarm then
                    SetCurrentPedWeapon(ped, `WEAPON_UNARMED`, true)
                end

                ClearPedTasks(ped)
                local targetPos = rt.alarmPos or cfg.alarmPos
                smoothFaceCoord(ped, targetPos, 360)
                setPedMood(ped, 'effort_1')
                local hackProp = attachActionProp(ped, `prop_npc_phone_02`, 18905, 0.14, 0.03, 0.02, -90.0, 0.0, 20.0)

                if loadAnimDict('anim@heists@ornate_bank@hack') then
                    TaskPlayAnim(ped, 'anim@heists@ornate_bank@hack', 'hack_loop', 4.0, -4.0, -1, 1, 0.0, false, false, false)
                end

                local passed = true
                if GetResourceState('ewe-ui') == 'started' then
                    local ok, res = pcall(function()
                        return exports['ewe-ui']:SkillCheck({
                            label      = 'Bypass Alarm',
                            key        = 'E',
                            duration   = 4500,
                            difficulty = 'medium',
                        })
                    end)
                    if ok then passed = (res == true) end
                else
                    Wait(Config.HoldTimes.alarm)
                end

                detachActionProp(hackProp)
                setPedMood(ped, 'mood_normal_1')
                ClearPedTasks(ped)
                if shouldUnarm and prevWeapon and prevWeapon ~= `WEAPON_UNARMED` and HasPedGotWeapon(ped, prevWeapon, false) then
                    SetCurrentPedWeapon(ped, prevWeapon, true)
                end
                isBusy = false
                if passed then
                    TriggerServerEvent('gem_robbery:disableAlarm', storeId)
                else
                    TriggerServerEvent('gem_robbery:releaseLock', storeId, 'alarm')
                    notify('Alarm bypass failed — alarm tripped!', 'error')
                    TriggerServerEvent('gem_robbery:triggerAlarm', storeId, 'ALARM_TAMPER')
                end
            end)
        end,
    }
    if rt.alarmObj and rt.alarmObj ~= 0 and DoesEntityExist(rt.alarmObj) then
        alarmOpts.offset = rt.alarmFaceOffset or vector3(0.0, 0.0, 0.0)
        trackGemId(rt, exports.gem_interaction:AddEntity(rt.alarmObj, alarmOpts))
    else
        alarmOpts.coords = rt.alarmPos or cfg.alarmPos
        trackGemId(rt, exports.gem_interaction:AddPoint(alarmOpts))
    end

    -- 3. Stacked Green CCTV Monitor Rack (only appears once cameras recorded / robbery active!)
    if rt.dvrPos then
        local dvrOpts = {
            viewDist     = 2.15,
            interactDist = 1.65,
            priority     = 5,
            requireLos   = true,
            label        = (cfg.cctvType == 'cloud') and 'CCTV Cloud Synced (Locked)' or 'Wipe CCTV Footage',
            hintOnly     = (cfg.cctvType == 'cloud'),
            canInteract  = function()
                local st = getStoreState(storeId)
                return not isBusy and not st.closed and not st.dvrWiped
                    and not isLockedByOther(st, 'dvr')
                    and (st.cctvRecorded or st.active or st.alarmTriggered)
                    and getStoreArea(storeId, cfg, PlayerPedId()) == 'rear'
            end,
            onSelect     = function()
                if cfg.cctvType == 'cloud' then return end
                runAnimatedAction({
                    storeId    = storeId,
                    lockKey    = 'dvr',
                    label      = 'Wiping CCTV Footage...',
                    faceCoords = rt.dvrPos,
                    duration   = Config.HoldTimes.dvr,
                    dict       = 'anim@heists@ornate_bank@hack',
                    loopAnim   = 'hack_loop',
                    flag       = 1,
                    unarm      = true,
                    prop       = { model = `prop_npc_phone_02`, bone = 18905, ox = 0.14, oy = 0.03, oz = 0.02, rx = -90.0, ry = 0.0, rz = 20.0 },
                    loopSfx    = { name = 'keypad_beep', vol = 0.36, intervalMs = 680 },
                    onComplete = function()
                        TriggerServerEvent('gem_robbery:wipeDvr', storeId)
                        if GetResourceState('gem_police') == 'started' then
                            exports.gem_police:ClearEvidence('cctv_local')
                        end
                    end,
                })
            end,
        }
        if rt.cctvObj and rt.cctvObj ~= 0 and DoesEntityExist(rt.cctvObj) then
            dvrOpts.offset = rt.cctvFaceOffset or vector3(0.0, 0.0, 0.0)
            trackGemId(rt, exports.gem_interaction:AddEntity(rt.cctvObj, dvrOpts))
        else
            dvrOpts.coords = rt.dvrPos
            trackGemId(rt, exports.gem_interaction:AddPoint(dvrOpts))
        end
    end

    -- 4. Flat Clue Note Props seated flush on verified counter/desk surfaces (only once interior is loaded!)
    clearNoteProps(rt)
    rt.noteCoords = {}
    local storeInt = GetInteriorAtCoords(cfg.center.x, cfg.center.y, cfg.center.z)
    if rt.interiorSynced and storeInt ~= 0 and IsInteriorReady(storeInt) then
        local roomKey  = GetRoomKeyFromEntity(PlayerPedId())
        local noteModel = pickAvailableNoteModel()

        for idx, spot in ipairs(cfg.codeSpots or {}) do
            local spotIdx = idx
            local anchorObj = 0
            if spot.anchor == 'till' and rt.firstTillObj and rt.firstTillObj ~= 0 and DoesEntityExist(rt.firstTillObj) then
                anchorObj = rt.firstTillObj
            elseif spot.anchor == 'dvr' and rt.dvrObj and rt.dvrObj ~= 0 and DoesEntityExist(rt.dvrObj) then
                anchorObj = rt.dvrObj
            end

            local stCur = getStoreState(storeId)
            local shouldSpawn = (not stCur.closed and not stCur.safeCracked and not stCur.codeDiscovered and not stCur.searchedSpots[spotIdx])
            if shouldSpawn then
                local noteObj, placedPos = spawnFlushNoteAtAnchor(noteModel, anchorObj, spot, storeInt, roomKey)
                if noteObj ~= 0 and placedPos then
                    rt.noteCoords[spotIdx] = placedPos
                    rt.noteProps[spotIdx] = noteObj
                    trackGemId(rt, exports.gem_interaction:AddEntity(noteObj, {
                        offset       = vector3(0.0, 0.0, 0.04),
                        viewDist     = 2.1,
                        interactDist = 1.6,
                        priority     = 4,
                        requireLos   = true,
                        label        = spot.label or 'Inspect Note',
                        canInteract  = function()
                            local st = getStoreState(storeId)
                            local area = getStoreArea(storeId, cfg, PlayerPedId())
                            local targetArea = spot.area or 'front'
                            if targetArea == 'front' and not st.active then return false end
                            return not isBusy and not st.closed and not st.safeCracked
                                and not st.codeDiscovered and not st.searchedSpots[spotIdx]
                                and not isLockedByOther(st, 'note:' .. spotIdx)
                                and area == targetArea
                        end,
                        onSelect     = function()
                            playSfx('paper', 0.65)
                            -- Natural waist/counter-height paper pickup & read (replaces floor-crouching pickup_low!)
                            runAnimatedAction({
                                storeId    = storeId,
                                lockKey    = 'note:' .. spotIdx,
                                label      = 'Inspecting Note...',
                                faceCoords = placedPos,
                                duration   = Config.HoldTimes.searchClue or 1500,
                                dict       = 'mp_common',
                                loopAnim   = 'givetake1_a',
                                flag       = 49,
                                unarm      = true,
                                prop       = { model = noteModel, bone = 57005, ox = 0.12, oy = 0.03, oz = -0.02, rx = -35.0, ry = 15.0, rz = 10.0, delayMs = 260 },
                                onStart    = function()
                                    if DoesEntityExist(noteObj) then
                                        SetEntityVisible(noteObj, false, false)
                                    end
                                end,
                                onCancel   = function()
                                    if DoesEntityExist(noteObj) then
                                        SetEntityVisible(noteObj, true, false)
                                    end
                                end,
                                onComplete = function()
                                    TriggerServerEvent('gem_robbery:searchCodeSpot', storeId, spotIdx)
                                end,
                            })
                        end,
                    }))
                end
            end
        end
    end

    -- 5. Back-Office Safe: Stage 1 (Code / Sticky Bomb -> Door Opens) -> Stage 2 ([E] Grab Cash!)
    local safeOpts = {
        viewDist     = 2.25,
        interactDist = 1.75,
        priority     = 6,
        requireLos   = true,
        label        = function()
            local st = getStoreState(storeId)
            if (st.safeState == 'open' or (st.safeCracked and not st.safeLooted)) and not st.safeLooted then
                return 'Grab Cash'
            end
            if st.codeDiscovered and st.knownCode then
                return 'Open Safe (Code: ' .. st.knownCode .. ')'
            end
            return 'Enter Safe Code'
        end,
        warning      = function()
            local st = getStoreState(storeId)
            if st.safeState == 'open' or st.safeCracked then return false end
            return not st.alarmDisabled
        end,
        canInteract  = function()
            local st = getStoreState(storeId)
            if isBusy or st.closed or st.bombPlanted or st.safeLooted or st.safeState == 'looted' then
                return false
            end
            local isOpenStage = (st.safeState == 'open' or (st.safeCracked and not st.safeLooted))
            if isOpenStage and GetGameTimer() < (rt.safeCashReadyAt or 0) then
                return false
            end
            local lk = isOpenStage and 'safe_cash' or 'safe'
            if isLockedByOther(st, lk) then return false end
            return getStoreArea(storeId, cfg, PlayerPedId()) == 'rear'
        end,
        onSelect     = function()
            local st = getStoreState(storeId)
            local targetPos = rt.safePos or cfg.safePos

            -- Stage 2: Safe is already open -> Grab Cash inside with physical cash bundle in hand!
            if (st.safeState == 'open' or (st.safeCracked and not st.safeLooted)) and not st.safeLooted then
                local grabDict = loadAnimDict('anim@heists@ornate_bank@grab_cash') and 'anim@heists@ornate_bank@grab_cash' or 'mp_common'
                local grabClip = (grabDict == 'anim@heists@ornate_bank@grab_cash') and 'grab' or 'givetake1_a'
                runAnimatedAction({
                    storeId    = storeId,
                    lockKey    = 'safe_cash',
                    label      = 'Grabbing Cash...',
                    faceCoords = targetPos,
                    duration   = 1850,
                    dict       = grabDict,
                    loopAnim   = grabClip,
                    flag       = 1,
                    unarm      = true,
                    prop       = { model = `prop_anim_cash_pile_02`, bone = 57005, ox = 0.12, oy = 0.03, oz = -0.02, rx = 15.0, ry = 85.0, rz = 0.0, delayMs = 520 },
                    loopSfx    = { name = 'cash_bag', vol = 0.55, intervalMs = 780 },
                    onStart    = function()
                        SetTimeout(550, function()
                            if isBusy and rt.safeCashObj and rt.safeCashObj ~= 0 and DoesEntityExist(rt.safeCashObj) then
                                SetEntityVisible(rt.safeCashObj, false, false)
                            end
                        end)
                    end,
                    onCancel   = function()
                        if rt.safeCashObj and rt.safeCashObj ~= 0 and DoesEntityExist(rt.safeCashObj) then
                            SetEntityVisible(rt.safeCashObj, true, false)
                        end
                    end,
                    onComplete = function()
                        playSfx('cash_bag', 0.80)
                        TriggerServerEvent('gem_robbery:grabSafeCash', storeId)
                        PlaySoundFrontend(-1, 'PICK_UP', 'HUD_FRONTEND_DEFAULT_SOUNDSET', true)
                    end,
                })
                return
            end

            -- Stage 1: Safe is locked -> Enter 4-Digit Code
            CreateThread(function()
                local enteredCode = nil
                if GetResourceState('ewe-ui') == 'started' then
                    local ok, input = pcall(function()
                        return exports['ewe-ui']:InputDialog({
                            title  = 'Safe Keypad',
                            fields = {
                                {
                                    label       = st.knownCode and ('4-Digit Code (Found: ' .. st.knownCode .. ')') or '4-Digit Safe Code',
                                    type        = 'text',
                                    required    = true,
                                    placeholder = st.knownCode or '0000',
                                },
                            },
                        })
                    end)
                    if not ok or not input or not input[1] then return end
                    enteredCode = tostring(input[1]):gsub('%s+', '')
                else
                    enteredCode = st.knownCode
                    if not enteredCode then
                        notify('Find the safe code in the shop, threaten the clerk, or use a sticky bomb.', 'warning')
                        return
                    end
                end

                if enteredCode == '' then return end

                CreateThread(function()
                    Wait(300)
                    local count = 0
                    while isBusy and count < 4 do
                        playSfx('keypad_beep', 0.52)
                        count = count + 1
                        Wait(380)
                    end
                    local tCount = 0
                    while isBusy and tCount < 5 do
                        PlaySoundFromCoord(-1, 'Tumbler_Turn', targetPos.x, targetPos.y, targetPos.z, 'SAFE_CRACK_SOUNDSET', false, 8.0, false)
                        tCount = tCount + 1
                        Wait(820)
                    end
                end)

                -- Play dial turn first; door-open reaction plays ONLY after server confirms right vs wrong code!
                runAnimatedAction({
                    storeId     = storeId,
                    lockKey     = 'safe',
                    label       = 'Entering Safe Code...',
                    faceCoords  = targetPos,
                    duration    = math.max(2400, (Config.HoldTimes.safe or 5200) - 1100),
                    dict        = 'mini@safe_cracking',
                    enterAnim   = 'idle_base',
                    enterMs     = 450,
                    loopAnim    = 'dial_turn_clock_normal',
                    altLoopAnim = 'dial_turn_anti_normal',
                    flag        = 1,
                    unarm       = true,
                    onComplete  = function()
                        TriggerServerEvent('gem_robbery:trySafeCode', storeId, enteredCode)
                    end,
                })
            end)
        end,
        secondary    = {
            key         = 'G',
            label       = 'Plant Sticky Bomb',
            warning     = true,
            canInteract = function()
                local st = getStoreState(storeId)
                return hasStickyBomb and not isBusy and not st.closed
                    and not st.safeCracked and st.safeState ~= 'open' and st.safeState ~= 'looted'
                    and not st.bombPlanted and not isLockedByOther(st, 'safe')
                    and getStoreArea(storeId, cfg, PlayerPedId()) == 'rear'
            end,
            onSelect    = function()
                runAnimatedAction({
                    storeId    = storeId,
                    lockKey    = 'safe',
                    label      = 'Planting Sticky Bomb...',
                    faceCoords = rt.safePos or cfg.safePos,
                    duration   = Config.HoldTimes.plantBomb or 2600,
                    dict       = 'anim@heists@ornate_bank@thermal_charge',
                    loopAnim   = 'thermal_charge',
                    flag       = 1,
                    unarm      = true,
                    prop       = { model = `prop_bomb_01_s`, bone = 57005, ox = 0.14, oy = 0.04, oz = -0.02, rx = 0.0, ry = 90.0, rz = 0.0 },
                    onComplete = function()
                        TriggerServerEvent('gem_robbery:plantStickyBomb', storeId)
                    end,
                })
            end,
        },
    }
    if rt.safeObj and rt.safeObj ~= 0 and DoesEntityExist(rt.safeObj) then
        safeOpts.offset = rt.safeFaceOffset or vector3(0.0, 0.0, 0.0)
        trackGemId(rt, exports.gem_interaction:AddEntity(rt.safeObj, safeOpts))
    else
        safeOpts.coords = rt.safePos or cfg.safePos
        trackGemId(rt, exports.gem_interaction:AddPoint(safeOpts))
    end

    syncRegisterSwaps(storeId, rt)
    syncNoteProps(storeId, rt)
    syncSafeCashProp(storeId, rt)
    syncCounterCashBag(storeId, cfg, rt)
    applyFrontDoorsClosure(storeId, cfg, rt, true)
    registerNpcWalletInteractions(storeId, rt)
end

-- =============================================================================
-- STORE ACTIVATION / TEARDOWN
-- =============================================================================
local function teardownStore(storeId)
    local rt = activeStores[storeId]
    if not rt then return end
    if rt.wasInside then
        TriggerServerEvent('gem_robbery:playerStorePresence', storeId, false)
    end
    if rt.closedGemId and GetResourceState('gem_interaction') == 'started' then
        pcall(function() exports.gem_interaction:Remove(rt.closedGemId) end)
    end
    deleteClosedGuard(rt)
    clearSafeProps(rt)
    clearNoteProps(rt)
    clearRegisterSwaps(rt)
    clearGemList(rt.gemIds)
    clearGemList(rt.npcGemIds)
    activeStores[storeId] = nil
    updateAlarmAudio(GetEntityCoords(PlayerPedId()))
end

local function setupStore(storeId, cfg)
    local rt = {
        gemIds               = {},
        npcGemIds            = {},
        registerMap          = {},
        swappedTills         = {},
        firstTillObj         = 0,
        noteProps            = {},
        noteCoords           = {},
        frontDoors           = {},
        frontDoorCenter      = nil,
        outsideExitPos       = cfg.outsideFallbackPos,
        closedGemId          = nil,
        closedGuardPed       = 0,
        lastClosedSweepAt    = 0,
        alarmObj             = 0,
        alarmFaceOffset      = vector3(0.0, 0.0, 0.0),
        alarmPos             = cfg.alarmPos,
        cctvObj              = 0,
        cctvFaceOffset       = vector3(0.0, 0.0, 0.0),
        dvrObj               = 0,
        dvrPos               = cfg.cctvRackPos or cfg.dvrFallbackPos,
        safeObj              = 0,
        safeSpawned          = false,
        hiddenSafe           = nil,
        safeFaceOffset       = vector3(0.0, 0.0, 0.0),
        safePos              = cfg.safePos,
        safeCashObj          = 0,
        cashBagObj           = 0,
        cashBagGemId         = nil,
        storeInt             = 0,
        appliedClosedState   = nil,
        appliedDoorCount     = -1,
        npcLowTelegraph      = {},
        lastNpcLifeAt        = 0,
        lastCamScanAt        = 0,
        lastGearPollAt       = 0,
        lastAimSyncAt        = 0,
        reportedDeaths       = {},
        clerkLastAimedAt     = 0,
        clerkTelegraphed     = false,
        clerkNextScenarioAt  = 0,
        shopperLastAimedAt   = {},
        shopperCallEnd       = {},
        shopperAi            = {},
        appliedClerkState    = 'idle',
        appliedShopperStates = {},
        guardAggro           = false,
        wasInside            = false,
        interiorSynced       = false,
        lastDoorScanAt       = 0,
    }
    activeStores[storeId] = rt

    discoverFrontDoors(storeId, cfg, rt)
    applyFrontDoorsClosure(storeId, cfg, rt)
    TriggerServerEvent('gem_robbery:requestGearStatus')
    if getStoreState(storeId).closed then
        clearAllPedsInsideStore(cfg, rt)
    else
        TriggerServerEvent('gem_robbery:requestNpcSpawn', storeId)
    end
end

local CLERK_FATHERS = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 42, 43, 44 }
local CLERK_MOTHERS = { 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 45 }
local CLERK_MALE_HAIR   = { 1, 2, 3, 4, 6, 8, 9, 10, 11, 12, 14, 16, 18, 20, 21 }
local CLERK_FEMALE_HAIR = { 1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 14, 15, 17, 18, 20 }
local CLERK_HAIR_COLORS = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 14, 15, 16, 17 }

local function applyRandom247ClerkAppearance(ped, isFemale)
    SetPedDefaultComponentVariation(ped)

    local father   = CLERK_FATHERS[math.random(1, #CLERK_FATHERS)]
    local mother   = CLERK_MOTHERS[math.random(1, #CLERK_MOTHERS)]
    local shapeMix = isFemale and (0.15 + math.random() * 0.35) or (0.55 + math.random() * 0.35)
    local skinMix  = math.random()
    SetPedHeadBlendData(ped, mother, father, 0, mother, father, 0, shapeMix, skinMix, 0.0, false)

    local hairList = isFemale and CLERK_FEMALE_HAIR or CLERK_MALE_HAIR
    local hairCol  = CLERK_HAIR_COLORS[math.random(1, #CLERK_HAIR_COLORS)]
    SetPedComponentVariation(ped, 2, hairList[math.random(1, #hairList)], 0, 0)
    SetPedHairColor(ped, hairCol, hairCol)
    SetPedEyeColor(ped, math.random(0, 7))
    SetPedHeadOverlay(ped, 2, math.random(0, 12), 0.85)
    SetPedHeadOverlayColor(ped, 2, 1, hairCol, hairCol)
    if not isFemale and math.random() <= 0.42 then
        SetPedHeadOverlay(ped, 1, math.random(0, 10), 0.65)
        SetPedHeadOverlayColor(ped, 1, 1, hairCol, hairCol)
    end

    local uCfg = Config.ClerkUniform or {}
    local uni  = isFemale and uCfg.female or uCfg.male
    if type(uni) == 'table' then
        if uni.arms  then SetPedComponentVariation(ped, 3,  uni.arms[1],  uni.arms[2]  or 0, 0) end
        if uni.pants then SetPedComponentVariation(ped, 4,  uni.pants[1], uni.pants[2] or 0, 0) end
        if uni.shoes then SetPedComponentVariation(ped, 6,  uni.shoes[1], uni.shoes[2] or 0, 0) end
        if uni.shirt then SetPedComponentVariation(ped, 8,  uni.shirt[1], uni.shirt[2] or 0, 0) end
        if uni.vest  then SetPedComponentVariation(ped, 9,  uni.vest[1],  uni.vest[2]  or 0, 0) end
        if uni.top   then SetPedComponentVariation(ped, 11, uni.top[1],   uni.top[2]   or 0, 0) end
    end
    ClearPedProp(ped, 0)
    ClearPedProp(ped, 1)
end

-- Server authorizes ONLY ONE player to spawn networked clerk, shoppers & optional security guard
RegisterNetEvent('gem_robbery:doSpawnNpcs', function(storeId)
    local cfg = Config.Stores[storeId]
    if not cfg then return end

    local clerkNet = 0
    local useFreemode = (not cfg.clerkModel) and (not Config.ClerkUniform or Config.ClerkUniform.useFreemodeClerks ~= false)
    local isFemaleClerk = useFreemode and (math.random() < 0.5)
    local clerkModel = cfg.clerkModel or (isFemaleClerk and `mp_f_freemode_01` or `mp_m_freemode_01`)

    if loadModel(clerkModel) then
        local cp = cfg.clerkPos
        local clerk = CreatePed(4, clerkModel, cp.x, cp.y, cp.z, cp.w, true, true)
        if useFreemode then
            applyRandom247ClerkAppearance(clerk, isFemaleClerk)
        end
        SetEntityAsMissionEntity(clerk, true, true)
        SetBlockingOfNonTemporaryEvents(clerk, true)
        SetPedFleeAttributes(clerk, 0, false)
        TaskStartScenarioInPlace(clerk, CLERK_IDLE_SCENARIOS[1], 0, true)
        clerkNet = PedToNet(clerk)
        SetModelAsNoLongerNeeded(clerkModel)
    end

    local shopperNets = {}
    for idx, sh in ipairs(cfg.shoppers or {}) do
        if loadModel(sh.model) then
            local sp = sh.coords
            local ped = CreatePed(4, sh.model, sp.x, sp.y, sp.z, sp.w, true, true)
            SetEntityAsMissionEntity(ped, true, true)
            SetBlockingOfNonTemporaryEvents(ped, true)
            SetPedFleeAttributes(ped, 0, false)
            TaskStartScenarioInPlace(ped, SHOPPER_IDLE_SCENARIOS[((idx - 1) % #SHOPPER_IDLE_SCENARIOS) + 1], 0, true)
            shopperNets[idx] = PedToNet(ped)
            SetModelAsNoLongerNeeded(sh.model)
        end
    end

    local guardNet = 0
    if cfg.guardPos then
        local gModel = cfg.guardModel or `s_m_m_security_01`
        if loadModel(gModel) then
            local gp = cfg.guardPos
            local guard = CreatePed(4, gModel, gp.x, gp.y, gp.z, gp.w, true, true)
            SetEntityAsMissionEntity(guard, true, true)
            SetBlockingOfNonTemporaryEvents(guard, true)
            SetPedFleeAttributes(guard, 0, false)
            SetPedCombatAttributes(guard, 46, true)
            SetPedAccuracy(guard, 42)
            GiveWeaponToPed(guard, `WEAPON_PISTOL`, 90, false, true)
            guardNet = PedToNet(guard)
            SetModelAsNoLongerNeeded(gModel)
        end
    end

    TriggerServerEvent('gem_robbery:registerNpcs', storeId, clerkNet, shopperNets, guardNet)
end)

-- =============================================================================
-- PROXIMITY, ENTRY CHIME, LIVING NPCS, HOLDUP SYNC & SHOOTABLE CAMERAS
-- =============================================================================
-- Adaptive sleep cadence: 1500ms when >120m from all stores -> 0.00 ms idle resmon!
CreateThread(function()
    while true do
        local pPos = GetEntityCoords(PlayerPedId())
        local nearestDist = 99999.0
        for storeId, cfg in pairs(Config.Stores) do
            local d = #(pPos - cfg.center)
            if d < nearestDist then nearestDist = d end
            if d < 36.0 and not activeStores[storeId] then
                setupStore(storeId, cfg)
            elseif d > 52.0 and activeStores[storeId] then
                teardownStore(storeId)
            end
        end
        Wait(nearestDist > 120.0 and 1500 or 700)
    end
end)

CreateThread(function()
    while true do
        if not next(activeStores) then
            Wait(1000)
            goto continue_loop
        end

        local ped      = PlayerPedId()
        local pPos     = GetEntityCoords(ped)
        local now      = GetGameTimer()
        local armed    = (GetSelectedPedWeapon(ped) ~= `WEAPON_UNARMED`)
        local gunOut   = IsPedArmed(ped, 4)
        local aiming   = IsPlayerFreeAiming(PlayerId())
        local shooting = IsPedShooting(ped)
        local pedInt   = GetInteriorFromEntity(ped)
        local anyHot   = false

        local hitShot, hitCoords = false, nil
        if shooting then
            hitShot, hitCoords = GetPedLastWeaponImpactCoord(ped)
        end

        for storeId, rt in pairs(activeStores) do
            local cfg = Config.Stores[storeId]
            local st  = getStoreState(storeId)
            local distCenter = #(pPos - cfg.center)

            -- Lazily re-discover front glass doors once streamed in (<24m) so closure ALWAYS locks both leaves!
            if distCenter <= 24.0 and #(rt.frontDoors or {}) < 2 and (now - (rt.lastDoorScanAt or 0)) > 1500 then
                rt.lastDoorScanAt = now
                discoverFrontDoors(storeId, cfg, rt)
                applyFrontDoorsClosure(storeId, cfg, rt, true)
            end

            -- Cached interior ID lookup (avoids calling GetInteriorAtCoords every tick!)
            local storeInt = getStoreInteriorId(cfg, rt)
            local inside = (storeInt ~= 0 and pedInt == storeInt)
            if inside or st.active then anyHot = true end

            -- Defer interior MLO prop discovery & flush note seating until interior geometry/collision is 100% loaded!
            if inside and not rt.interiorSynced and IsInteriorReady(storeInt) then
                rt.interiorSynced = true
                discoverFrontDoors(storeId, cfg, rt)
                discoverStoreProps(storeId, cfg, rt)
                registerStoreInteractions(storeId, cfg, rt)
            end

            if inside ~= rt.wasInside then
                rt.wasInside = inside
                TriggerServerEvent('gem_robbery:playerStorePresence', storeId, inside)
                if inside and not st.closed then
                    playSfx('door_chime', 0.52)
                    local netInfo = storeNpcsNet[storeId]
                    local clerk = netInfo and resolveNetPed(netInfo.clerkNet) or 0
                    if clerk ~= 0 and not IsEntityDead(clerk) and (st.clerkState == 'idle' or not st.clerkState) then
                        TaskLookAtEntity(clerk, ped, 4500, 2048, 3)
                        local isMasked = false
                        if GetResourceState('gem_police') == 'started' then
                            local okM, m = pcall(function() return exports.gem_police:IsPlayerMasked() end)
                            isMasked = okM and (m == true)
                        end
                        if isMasked then
                            setPedMood(clerk, 'mood_stressed_1')
                            playSpeechSafe(clerk, 'GENERIC_SHOCKED_MED')
                        elseif not armed then
                            setPedMood(clerk, 'mood_normal_1')
                            playSpeechSafe(clerk, 'SHOP_GREET')
                        end
                    end
                end
            end

            -- Refresh sticky bomb & zip tie inventory status every ~3s while inside the store
            if inside and (now - (rt.lastGearPollAt or 0)) > 3000 then
                rt.lastGearPollAt = now
                TriggerServerEvent('gem_robbery:requestGearStatus')
            end

            -- Closed store enforcement (zero CObject scans unless state/doors changed!)
            if st.closed then
                applyFrontDoorsClosure(storeId, cfg, rt, false)
                if (now - (rt.lastClosedSweepAt or 0)) >= 5000 then
                    rt.lastClosedSweepAt = now
                    clearAllPedsInsideStore(cfg, rt)
                end
                if inside then
                    local exitPos = rt.outsideExitPos or cfg.outsideFallbackPos
                    SetEntityCoordsNoOffset(ped, exitPos.x, exitPos.y, exitPos.z + 0.05, false, false, false)
                    SetEntityHeading(ped, exitPos.w or 180.0)
                    notify('Store closed due to an incident.', 'warning')
                end
            end

            if not st.closed then
                local area = inside and getStoreArea(storeId, cfg, ped, rt) or 'outside'

                if area == 'front' then
                    rt.enteredViaFront = true
                elseif not inside then
                    rt.enteredViaFront = false
                end

                -- Strict Robbery Start Gating: ONLY starts when gun is pulled inside OR player enters rear area!
                if inside then
                    if (gunOut or aiming or shooting) then
                        if not st.active or st.clerkState == 'idle' then
                            TriggerServerEvent('gem_robbery:startRobbery', storeId, 'weapon', false)
                        end
                        if (aiming or shooting) and (not st.handsUp or st.clerkState == 'scared' or st.clerkState == 'confronting' or st.clerkState == 'alerted') then
                            TriggerServerEvent('gem_robbery:holdupStore', storeId)
                        end
                    elseif area == 'rear' then
                        if not st.active or (rt.enteredViaFront and st.clerkState == 'idle' and (st.clerkAlertRemaining or 0) <= 0) then
                            TriggerServerEvent('gem_robbery:startRobbery', storeId, 'rear_entry', rt.enteredViaFront == true)
                        end
                    end
                end

                -- Throttled ambient NPC life & crowd-control ticks (500ms idle / 220ms active -> 5x lower CPU!)
                local npcTickMs = st.active and 220 or 550
                if (now - (rt.lastNpcLifeAt or 0)) >= npcTickMs then
                    rt.lastNpcLifeAt = now
                    updateAmbientNpcLife(storeId, cfg, rt, ped, now)
                    applyNpcCrowdState(storeId, cfg, rt)
                end

                -- Server-synced intimidation aim tracking & NPC death reporting (unsilenced weapon check!)
                local netInfo = storeNpcsNet[storeId]
                if netInfo then
                    local clerk = resolveNetPed(netInfo.clerkNet)

                    local function checkNpcDeath(npcPed, npcKey, curState)
                        if npcPed == 0 or not DoesEntityExist(npcPed) then return end
                        if not IsEntityDead(npcPed) or curState == 'dead' or rt.reportedDeaths[npcKey] then return end
                        local killer = GetPedSourceOfDeath(npcPed)
                        if killer == ped or NetworkHasControlOfEntity(npcPed) then
                            rt.reportedDeaths[npcKey] = true
                            local isMyKill = (killer == ped)
                            local causeWep = GetPedCauseOfDeath(npcPed)
                            local curWep   = GetSelectedPedWeapon(ped)
                            local wepUsed  = (causeWep and causeWep ~= 0) and causeWep or curWep
                            local firearm  = isMyKill and isWeaponFirearm(ped, wepUsed) or false
                            local silenced = isMyKill and (IsPedCurrentWeaponSilenced(ped) == 1 or IsPedCurrentWeaponSilenced(ped) == true) or false
                            local np = GetEntityCoords(npcPed)
                            TriggerServerEvent('gem_robbery:npcKilled', storeId, npcKey, silenced, firearm, { x = np.x, y = np.y, z = np.z })
                        end
                    end

                    checkNpcDeath(clerk, 'clerk', st.clerkState)
                    for idx, sNet in pairs(netInfo.shoppers or {}) do
                        local sp = resolveNetPed(sNet)
                        checkNpcDeath(sp, 'shopper_' .. idx, st.shopperStates[idx])
                    end

                    -- Optional armed security guard responds immediately to holdups/gunfire
                    if (st.handsUp or st.active) and netInfo.guardNet then
                        local guard = resolveNetPed(netInfo.guardNet)
                        if guard ~= 0 and not IsEntityDead(guard) and not rt.guardAggro and NetworkHasControlOfEntity(guard) then
                            rt.guardAggro = true
                            playSpeechSafe(guard, 'GENERIC_INSULT_HIGH')
                            TaskCombatPed(guard, ped, 0, 16)
                        end
                    end

                    -- Stream local player's aimed-NPC map to server every 220ms (or instantly on warning shot)
                    if st.active and (inside or distCenter <= (cfg.radius + 2.0)) then
                        local warnShot = shooting and inside
                        if warnShot or (now - (rt.lastAimSyncAt or 0)) >= 220 then
                            rt.lastAimSyncAt = now
                            local aimedMap = {}
                            if clerk ~= 0 and not IsEntityDead(clerk) and isLocalPlayerAimingAtPed(ped, clerk) then
                                aimedMap['clerk'] = true
                            end
                            for idx, sNet in pairs(netInfo.shoppers or {}) do
                                local sp = resolveNetPed(sNet)
                                if sp ~= 0 and not IsEntityDead(sp) and isLocalPlayerAimingAtPed(ped, sp) then
                                    aimedMap['shopper_' .. idx] = true
                                end
                            end
                            TriggerServerEvent('gem_robbery:updateAim', storeId, aimedMap, warnShot)
                        end
                    end
                end

                -- Shootable vanilla CCTV cameras
                if hitShot and hitCoords then
                    for idx, c in ipairs(cfg.cameras or {}) do
                        if not st.disabledCams[idx] and #(hitCoords - c.pos) <= 0.85 then
                            TriggerServerEvent('gem_robbery:disableCamera', storeId, idx)
                            notify('CCTV camera shot out!', 'success')
                        end
                    end
                end

                -- CCTV camera LOS evidence scanning into gem_police (ONLY once robbery has started!)
                if (now - rt.lastCamScanAt) > 450 and #(pPos - cfg.center) <= cfg.radius and not st.dvrWiped then
                    rt.lastCamScanAt = now
                    if st.active or st.alarmTriggered then
                        local spotted = false
                        for idx, c in ipairs(cfg.cameras or {}) do
                            if not st.disabledCams[idx] then
                                local ray = StartShapeTestRay(c.pos.x, c.pos.y, c.pos.z, pPos.x, pPos.y, pPos.z + 0.5, 1, ped, 0)
                                local _, hit = GetShapeTestResult(ray)
                                if hit == 0 and #(pPos - c.pos) <= 15.0 then
                                    spotted = true
                                    break
                                end
                            end
                        end
                        if spotted then
                            if not st.cctvRecorded then
                                st.cctvRecorded = true
                                TriggerServerEvent('gem_robbery:markCctvRecorded', storeId)
                            end
                            if GetResourceState('gem_police') == 'started' then
                                local fromLocal = (cfg.cctvType == 'local')
                                exports.gem_police:AddEvidence(fromLocal and 'cctv_local' or 'cctv_cloud', { fromLocalCctv = fromLocal })
                                exports.gem_police:AddEvidence('clothing', { fromLocalCctv = fromLocal })
                                if armed then
                                    exports.gem_police:AddEvidence('weapon', { fromLocalCctv = fromLocal })
                                end
                                if not exports.gem_police:IsPlayerMasked() then
                                    exports.gem_police:AddEvidence('face', { fromLocalCctv = fromLocal })
                                end
                                for _, pid in ipairs(GetActivePlayers()) do
                                    if pid ~= PlayerId() then
                                        local otherPed = GetPlayerPed(pid)
                                        if DoesEntityExist(otherPed) and #(GetEntityCoords(otherPed) - cfg.center) <= cfg.radius then
                                            exports.gem_police:AddEvidence('crew', { fromLocalCctv = fromLocal })
                                            break
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end

            -- /robdebug 3D anchor overlay
            if debugMode then
                local function drawTag(pos, txt)
                    local ok, sx, sy = World3dToScreen2d(pos.x, pos.y, pos.z)
                    if not ok then return end
                    SetTextFont(4); SetTextScale(0.32, 0.32); SetTextCentre(true)
                    SetTextColour(255, 230, 80, 255); SetTextOutline()
                    BeginTextCommandDisplayText('STRING')
                    AddTextComponentSubstringPlayerName(txt)
                    EndTextCommandDisplayText(sx, sy)
                end
                drawTag(rt.safePos or cfg.safePos, rt.safeSpawned and 'SAFE (ANIM)' or 'SAFE KEYPAD')
                drawTag(rt.alarmPos or cfg.alarmPos, rt.alarmObj ~= 0 and 'ALARM (LOCKED)' or 'ALARM (PT)')
                if rt.dvrPos then drawTag(rt.dvrPos, rt.cctvObj ~= 0 and 'CCTV RACK (LOCKED)' or 'CCTV RACK (PT)') end
                for idx in ipairs(cfg.codeSpots or {}) do
                    if rt.noteCoords and rt.noteCoords[idx] then
                        drawTag(rt.noteCoords[idx], 'NOTE ' .. idx)
                    end
                end
                for idx, c in ipairs(cfg.cameras or {}) do
                    drawTag(c.pos, 'CAM ' .. idx .. (st.disabledCams[idx] and ' [OFF]' or ' [LIVE]'))
                end
                if rt.frontDoorCenter then drawTag(rt.frontDoorCenter, 'FRONT DOORS') end
            end
        end

        updateAlarmAudio(pPos)
        Wait(debugMode and 0 or (anyHot and 100 or 320))

        ::continue_loop::
    end
end)

-- =============================================================================
-- SERVER-SYNCED NATIVE 3D-WELDED OVERHEAD INTIMIDATION BARS (0.00 ms WHEN IDLE!)
-- =============================================================================
-- Drawn every frame via GTA V's native SetDrawOrigin + DrawRect in the 3D GPU
-- render pass (identical to gem_interaction) -> ZERO NUI IPC lag, 100% locked
-- to the NPC's head bone even during rapid camera pans!
RegisterNetEvent('gem_robbery:syncBars', function(storeId, bars)
    if not storeId then return end
    storeBars[storeId] = type(bars) == 'table' and bars or {}
end)

local function drawWorldIntimidationBar(wx, wy, wz, fillVal, aimed, calling, scale, aspect, now)
    local barW = 0.036 * scale
    local barH = 0.0058 * scale
    local padY = 0.0014 * scale
    local padX = padY / aspect
    local v    = math.max(0.0, math.min(1.0, fillVal))

    -- Border & fill colours (white -> amber -> red)
    local br, bg, bb, ba = 255, 255, 255, 76
    if calling or v < 0.25 then
        local pulse = 0.72 + 0.28 * math.sin(now * 0.012)
        br, bg, bb, ba = 248, 113, 113, math.floor(230 * pulse)
    elseif aimed then
        br, bg, bb, ba = 255, 255, 255, 220
    end

    local fr, fg, fb = 248, 250, 252
    if calling or v < 0.25 then
        fr, fg, fb = 239, 68, 68
    elseif v < 0.55 then
        fr, fg, fb = 245, 158, 11
    end

    SetDrawOrigin(wx, wy, wz, 0)

    -- Soft outer shadow
    DrawRect(0.0, 0.0, barW + (padX * 4.0), barH + (padY * 4.0), 0, 0, 0, 88)
    -- Crisp border
    DrawRect(0.0, 0.0, barW + (padX * 2.0), barH + (padY * 2.0), br, bg, bb, ba)
    -- Dark frosted track
    DrawRect(0.0, 0.0, barW, barH, 10, 12, 16, 218)
    -- Left-aligned smooth fill
    if v > 0.005 then
        local fillW = barW * v
        local fillX = -(barW * 0.5) + (fillW * 0.5)
        DrawRect(fillX, 0.0, fillW, barH, fr, fg, fb, 245)
    end

    -- Pulsing "CALLING 911" badge centered above the bar
    if calling then
        local pulse  = 0.78 + 0.22 * math.sin(now * 0.012)
        local badgeW = 0.044 * scale
        local badgeH = 0.0165 * scale
        local badgeY = -(barH * 0.5) - (0.0125 * scale)
        local bPadY  = 0.0012 * scale
        local bPadX  = bPadY / aspect

        DrawRect(0.0, badgeY, badgeW + (bPadX * 2.0), badgeH + (bPadY * 2.0), 254, 202, 202, math.floor(195 * pulse))
        DrawRect(0.0, badgeY, badgeW, badgeH, 185, 28, 28, math.floor(235 * pulse))

        SetTextFont(4)
        SetTextScale(0.0, 0.205 * scale)
        SetTextColour(255, 255, 255, math.floor(255 * pulse))
        SetTextCentre(true)
        SetTextDropShadow()
        BeginTextCommandDisplayText('STRING')
        AddTextComponentSubstringPlayerName('CALLING 911')
        EndTextCommandDisplayText(0.0, badgeY - (0.0080 * scale))
    end

    ClearDrawOrigin()
end

CreateThread(function()
    local losCache   = {}
    local smoothVals = {}
    local lastFrame  = GetGameTimer()

    while true do
        if not next(activeStores) then
            if next(smoothVals) ~= nil then smoothVals = {} end
            Wait(1000)
            lastFrame = GetGameTimer()
            goto continue_bars
        end

        local anyEligibleStore = false
        local ped = PlayerPedId()
        local pPos = GetEntityCoords(ped)

        for storeId, rt in pairs(activeStores) do
            local st  = getStoreState(storeId)
            local cfg = Config.Stores[storeId]
            local bars = storeBars[storeId]
            if cfg and st.active and not st.closed and bars and next(bars) ~= nil then
                if rt.wasInside or #(pPos - cfg.center) <= (cfg.radius + 3.0) then
                    anyEligibleStore = true
                    break
                end
            end
        end

        if not anyEligibleStore or IsPauseMenuActive() then
            if next(smoothVals) ~= nil then
                smoothVals = {}
            end
            Wait(450)
            lastFrame = GetGameTimer()
        else
            local now    = GetGameTimer()
            local dt     = math.min(0.1, math.max(0.001, (now - lastFrame) * 0.001))
            lastFrame    = now
            local aspect = GetAspectRatio(false)
            if aspect < 0.5 then aspect = 1.777 end
            local lerpK  = math.min(1.0, dt * 12.0)

            for storeId, rt in pairs(activeStores) do
                local st      = getStoreState(storeId)
                local cfg     = Config.Stores[storeId]
                local bars    = storeBars[storeId]
                local netInfo = storeNpcsNet[storeId]
                if cfg and st.active and not st.closed and bars and netInfo and (rt.wasInside or #(pPos - cfg.center) <= (cfg.radius + 3.0)) then
                    local function renderNpcBar(npcPed, npcKey)
                        local b = bars[npcKey]
                        if not b or npcPed == 0 or not DoesEntityExist(npcPed) or IsEntityDead(npcPed) then return end
                        local head = GetPedBoneCoords(npcPed, 31086, 0.0, 0.0, 0.0)
                        local dist = #(pPos - head)
                        if dist > 16.0 then return end

                        local cacheKey = storeId .. ':' .. npcKey
                        local lc = losCache[cacheKey]
                        if not lc or (now - lc.at) >= 180 then
                            lc = { ok = hasHeadWallLos(ped, head), at = now }
                            losCache[cacheKey] = lc
                        end
                        if not lc.ok then return end

                        local targetV = tonumber(b.v) or 0.0
                        local curV = smoothVals[cacheKey]
                        if curV == nil then
                            curV = targetV
                        else
                            curV = curV + (targetV - curV) * lerpK
                        end
                        smoothVals[cacheKey] = curV

                        local scale = math.max(0.70, math.min(1.06, 1.06 - (dist / 16.0) * 0.28))
                        drawWorldIntimidationBar(
                            head.x, head.y, head.z + 0.34,
                            curV,
                            b.aimed == true,
                            b.calling == true,
                            scale,
                            aspect,
                            now
                        )
                    end

                    renderNpcBar(resolveNetPed(netInfo.clerkNet), 'clerk')
                    for idx, sNet in pairs(netInfo.shoppers or {}) do
                        renderNpcBar(resolveNetPed(sNet), 'shopper_' .. idx)
                    end
                end
            end

            Wait(0)
        end

        ::continue_bars::
    end
end)

-- Dedicated smooth alarm strobe, live CCTV red status LEDs & sticky bomb LED (0.00 ms when idle or casually shopping!)
CreateThread(function()
    while true do
        if not next(activeStores) then
            Wait(1000)
            goto continue_lights
        end

        local anyLight = false
        for storeId, rt in pairs(activeStores) do
            local st = getStoreState(storeId)
            if (st.alarmTriggered and not st.alarmDisabled and not st.closed)
                or (rt.wasInside and st.active and not st.closed and not st.dvrWiped)
                or activeBombProps[storeId] then
                anyLight = true
                break
            end
        end

        if not anyLight then
            Wait(500)
        else
            local netMs = GetNetworkTimeAccurate()
            local alarmWave  = (math.sin(netMs * 0.0038) + 1.0) * 0.5
            local alarmInt   = 0.08 + (alarmWave * alarmWave) * 0.68
            local camPulse   = (math.sin(netMs * 0.0045) > 0.25) and 0.42 or 0.12
            local bombBlink  = (math.sin(netMs * 0.018) > 0.0)

            for storeId, rt in pairs(activeStores) do
                local st  = getStoreState(storeId)
                local cfg = Config.Stores[storeId]
                if cfg then
                    if st.alarmTriggered and not st.alarmDisabled and not st.closed then
                        DrawLightWithRange(cfg.center.x, cfg.center.y, cfg.center.z + 2.35, 225, 18, 18, 11.5, alarmInt)
                    end
                    if rt.wasInside and st.active and not st.closed and not st.dvrWiped then
                        for idx, c in ipairs(cfg.cameras or {}) do
                            if not st.disabledCams[idx] then
                                DrawLightWithRange(c.pos.x, c.pos.y, c.pos.z - 0.08, 255, 20, 20, 0.55, camPulse)
                            end
                        end
                    end
                    local bomb = activeBombProps[storeId]
                    if bomb and DoesEntityExist(bomb) and bombBlink then
                        local bp = GetEntityCoords(bomb)
                        DrawLightWithRange(bp.x, bp.y, bp.z + 0.06, 255, 25, 25, 0.9, 1.4)
                    end
                end
            end
            Wait(0)
        end

        ::continue_lights::
    end
end)

-- Server-confirmed safe code reaction: plays door-open succeed ONLY on right code, frustrated gesture on wrong code!
RegisterNetEvent('gem_robbery:safeCodeResult', function(storeId, success)
    local ped = PlayerPedId()
    if IsEntityDead(ped) then return end
    CreateThread(function()
        if success then
            if loadAnimDict('mini@safe_cracking') then
                TaskPlayAnim(ped, 'mini@safe_cracking', 'door_open_succeed_stand', 4.0, -4.0, 1250, 48, 0.0, false, false, false)
            end
        else
            setPedMood(ped, 'mood_angry_1')
            if loadAnimDict('gestures@m@standing@casual') then
                TaskPlayAnim(ped, 'gestures@m@standing@casual', 'gesture_damn', 4.0, -4.0, 1100, 48, 0.0, false, false, false)
            end
            Wait(1100)
            setPedMood(ped, 'mood_normal_1')
        end
    end)
end)

-- =============================================================================
-- MULTIPLAYER SYNC, STORE CLOSURE TP & AUDIO / PTFX BROADCAST RECEIVERS
-- =============================================================================
RegisterNetEvent('gem_robbery:playFx', function(storeId, fxType, coords)
    if not coords then return end
    local p = vector3(coords.x, coords.y, coords.z)
    if #(GetEntityCoords(PlayerPedId()) - p) > 40.0 then return end

    if fxType == 'alarm_disabled' then
        PlaySoundFromCoord(-1, 'Beep_Green', p.x, p.y, p.z, 'DLC_HEIST_HACKING_SNAKE_SOUNDS', false, 10.0, false)
        SetTimeout(180, function()
            PlaySoundFromCoord(-1, 'CONFIRM_BEEP', p.x, p.y, p.z, 'HUD_MINI_GAME_SOUNDSET', false, 8.0, false)
        end)
    elseif fxType == 'cam_broken' then
        playSparkFx(p)
        PlaySoundFromCoord(-1, 'EMP_Vehicle_Hit', p.x, p.y, p.z, 'DLC_Biker_EMP_Sounds', false, 20.0, false)
        PlaySoundFromCoord(-1, 'Drill_Pin_Break', p.x, p.y, p.z, 'DLC_HEIST_FLEECA_SOUNDSET', false, 16.0, false)
    elseif fxType == 'dvr_wiped' then
        PlaySoundFromCoord(-1, 'CONFIRM_BEEP', p.x, p.y, p.z, 'HUD_MINI_GAME_SOUNDSET', false, 10.0, false)
    elseif fxType == 'npc_tied' then
        playSfx('zip_tie', 0.65)
    elseif fxType == 'clerk_cash_bag' then
        spawnClerkCashBag(storeId, Config.Stores[storeId])
    elseif fxType == 'safe_code_wrong' then
        PlaySoundFromCoord(-1, 'Beep_Red', p.x, p.y, p.z, 'DLC_HEIST_HACKING_SNAKE_SOUNDS', false, 10.0, false)
    elseif fxType == 'safe_opened' then
        local rt = activeStores[storeId]
        playSafeOpenFx(storeId, (rt and rt.safePos) or p)
    elseif fxType == 'bomb_planted' then
        local rt = activeStores[storeId]
        local bp = (rt and rt.safePos) or p
        local mdl = `prop_bomb_01_s`
        if loadModel(mdl) then
            local obj = CreateObjectNoOffset(mdl, bp.x, bp.y, bp.z + 0.02, false, false, false)
            if obj ~= 0 and DoesEntityExist(obj) then
                if rt and rt.safeObj ~= 0 and DoesEntityExist(rt.safeObj) then
                    SetEntityHeading(obj, GetEntityHeading(rt.safeObj))
                end
                FreezeEntityPosition(obj, true)
                SetEntityCollision(obj, false, false)
                activeBombProps[storeId] = obj
            end
            SetModelAsNoLongerNeeded(mdl)
        end
        CreateThread(function()
            local delays = { 900, 900, 600, 600, 400, 400, 250, 250, 150, 150, 150 }
            for _, d in ipairs(delays) do
                if not activeBombProps[storeId] then break end
                PlaySoundFromCoord(-1, 'Beep_Red', bp.x, bp.y, bp.z, 'DLC_HEIST_HACKING_SNAKE_SOUNDS', false, 14.0, false)
                Wait(d)
            end
        end)
    elseif fxType == 'bomb_detonated' then
        local rt = activeStores[storeId]
        local bp = (rt and rt.safePos) or p
        if activeBombProps[storeId] and DoesEntityExist(activeBombProps[storeId]) then
            DeleteEntity(activeBombProps[storeId])
        end
        activeBombProps[storeId] = nil
        AddExplosion(bp.x, bp.y, bp.z, 2, 0.0, true, false, 0.8)
        playSparkFx(bp)
        playSmokeFx(bp)
        playSafeOpenFx(storeId, bp)
    elseif fxType == 'alarm_triggered' then
        updateAlarmAudio(GetEntityCoords(PlayerPedId()))
    end
end)

RegisterNetEvent('gem_robbery:storeClosed', function(storeId)
    local cfg = Config.Stores[storeId]
    local rt  = activeStores[storeId]
    if not cfg then return end

    if storesState[storeId] then
        storesState[storeId].closed = true
    end
    refreshStoreBlip(storeId)
    if rt then
        applyFrontDoorsClosure(storeId, cfg, rt)
        clearAllPedsInsideStore(cfg, rt)
    else
        clearAllPedsInsideStore(cfg, nil)
    end

    local ped      = PlayerPedId()
    local pedInt   = GetInteriorFromEntity(ped)
    local storeInt = GetInteriorAtCoords(cfg.center.x, cfg.center.y, cfg.center.z)
    local isInside = (storeInt ~= 0 and pedInt == storeInt)
        or (pedInt ~= 0 and #(GetEntityCoords(ped) - cfg.center) <= 11.5)

    if isInside then
        local exitPos = (rt and rt.outsideExitPos) or cfg.outsideFallbackPos
        DoScreenFadeOut(300)
        Wait(350)
        SetEntityCoordsNoOffset(ped, exitPos.x, exitPos.y, exitPos.z + 0.05, false, false, false)
        SetEntityHeading(ped, exitPos.w or 180.0)
        Wait(100)
        DoScreenFadeIn(400)
        notify('Store closed due to an incident.', 'warning')
    end
    updateAlarmAudio(GetEntityCoords(ped))
end)

RegisterNetEvent('gem_robbery:syncAll', function(allStates, allNpcs)
    storesState  = allStates or {}
    storeNpcsNet = allNpcs or {}
    storeBars    = {}
    for sid, st in pairs(storesState) do
        if type(st) == 'table' and type(st.npcBars) == 'table' then
            storeBars[sid] = st.npcBars
        end
    end
    refreshAllStoreBlips()
    for storeId, rt in pairs(activeStores) do
        local cfg = Config.Stores[storeId]
        syncRegisterSwaps(storeId, rt)
        syncNoteProps(storeId, rt)
        if cfg then
            syncCounterCashBag(storeId, cfg, rt)
            applyFrontDoorsClosure(storeId, cfg, rt, true)
        end
        registerNpcWalletInteractions(storeId, rt)
    end
    updateAlarmAudio(GetEntityCoords(PlayerPedId()))
end)

RegisterNetEvent('gem_robbery:checkClerkSawLockpick', function(storeId, doorCoords)
    local cfg = Config.Stores[storeId]
    local st  = getStoreState(storeId)
    if not cfg or st.closed or st.clerkState ~= 'idle' then return end

    local ped = PlayerPedId()
    if getStoreArea(storeId, cfg, ped) ~= 'front' then return end

    local netInfo = storeNpcsNet[storeId]
    local clerk = netInfo and resolveNetPed(netInfo.clerkNet) or 0
    if clerk == 0 or IsEntityDead(clerk) then return end

    local clerkEye = GetPedBoneCoords(clerk, 31086, 0.0, 0.0, 0.0)
    local pedChest = GetPedBoneCoords(ped, 24818, 0.0, 0.0, 0.0)
    if #(clerkEye - pedChest) > 12.0 then return end

    local probe = StartExpensiveSynchronousShapeTestLosProbe(
        clerkEye.x, clerkEye.y, clerkEye.z,
        pedChest.x, pedChest.y, pedChest.z,
        1, clerk, 7
    )
    local _, hit = GetShapeTestResult(probe)
    if hit == 0 then
        TriggerServerEvent('gem_robbery:clerkSpottedLockpick', storeId)
    end
end)

RegisterNetEvent('gem_robbery:syncStore', function(storeId, st)
    if storeId and st then
        local wasClosed = storesState[storeId] and (storesState[storeId].closed == true) or false
        storesState[storeId] = st
        if type(st.npcBars) == 'table' then
            storeBars[storeId] = st.npcBars
        elseif st.closed or not st.active then
            storeBars[storeId] = {}
        end
        refreshStoreBlip(storeId)
        local rt  = activeStores[storeId]
        local cfg = Config.Stores[storeId]
        if rt then
            syncRegisterSwaps(storeId, rt)
            syncNoteProps(storeId, rt)
            syncSafeCashProp(storeId, rt)
            if cfg then
                syncCounterCashBag(storeId, cfg, rt)
                applyFrontDoorsClosure(storeId, cfg, rt, true)
            end
            if cfg and not st.closed then
                applyNpcCrowdState(storeId, cfg, rt)
            end
            if wasClosed and not st.closed then
                rt.reportedDeaths = {}
                TriggerServerEvent('gem_robbery:requestNpcSpawn', storeId)
            end
            if not st.handsUp and (st.clerkState == 'idle' or not st.clerkState) then
                rt.reportedDeaths       = {}
                rt.appliedClerkState    = nil
                rt.appliedShopperStates = {}
                rt.clerkLastAimedAt     = 0
                rt.clerkTelegraphed     = false
                rt.clerkNextScenarioAt  = 0
                rt.shopperLastAimedAt   = {}
                rt.shopperCallEnd       = {}
                rt.shopperAi            = {}
                rt.guardAggro           = false
                if cfg and not st.closed and not st.active and not st.codeDiscovered and not next(st.searchedSpots or {}) and not next(rt.noteProps or {}) then
                    if rt.interiorSynced then
                        discoverStoreProps(storeId, cfg, rt)
                        registerStoreInteractions(storeId, cfg, rt)
                    end
                end
            end
        end
        updateAlarmAudio(GetEntityCoords(PlayerPedId()))
    end
end)

RegisterNetEvent('gem_robbery:syncNpcs', function(storeId, netInfo)
    if not storeId or not netInfo then return end
    storeNpcsNet[storeId] = netInfo
    local rt = activeStores[storeId]
    if rt then
        rt.appliedClerkState    = nil
        rt.appliedShopperStates = {}
        rt.shopperAi            = {}
        rt.clerkNextScenarioAt  = 0
        if not netInfo.clerkNet or netInfo.clerkNet == 0 then
            if not getStoreState(storeId).closed then
                TriggerServerEvent('gem_robbery:requestNpcSpawn', storeId)
            end
        else
            SetTimeout(500, function()
                if activeStores[storeId] then
                    registerNpcWalletInteractions(storeId, activeStores[storeId])
                end
            end)
        end
    end
end)

AddEventHandler('onClientResourceStart', function(res)
    if res ~= 'gem_interaction' then return end
    Wait(300)
    for storeId, rt in pairs(activeStores) do
        local cfg = Config.Stores[storeId]
        if cfg then
            registerStoreInteractions(storeId, cfg, rt)
        end
    end
end)

RegisterCommand('robdebug', function()
    debugMode = not debugMode
    notify('Robbery debug overlay: ' .. (debugMode and 'ON' or 'OFF'), 'info')
end, false)

-- Instant MLO prop scanner for mapping future 24/7 stores or verifying hashes
RegisterCommand('robprops', function()
    local pPos = GetEntityCoords(PlayerPedId())
    local objs = GetGamePool('CObject')
    local rows = {}
    for i = 1, #objs do
        local o = objs[i]
        if DoesEntityExist(o) then
            local op = GetEntityCoords(o)
            local d = #(op - pPos)
            if d <= 10.0 then
                rows[#rows + 1] = {
                    dist  = d,
                    model = GetEntityModel(o),
                    pos   = op,
                }
            end
        end
    end
    table.sort(rows, function(a, b) return a.dist < b.dist end)
    print('^3[gem_robbery /robprops]^7 ' .. #rows .. ' objects within 10m:')
    for i = 1, math.min(#rows, 40) do
        local r = rows[i]
        print(('  #%02d dist=%.2fm hash=%d pos=(%.2f, %.2f, %.2f)'):format(
            i, r.dist, r.model, r.pos.x, r.pos.y, r.pos.z
        ))
    end
    notify(('Logged %d nearby props to F8 console.'):format(#rows), 'info')
end, false)

CreateThread(function()
    Wait(500)
    refreshAllStoreBlips()
    TriggerServerEvent('gem_robbery:requestSync')
end)

exports('GetPlayerStoreArea', function(storeId)
    if storeId then
        return getStoreArea(storeId, Config.Stores[storeId], PlayerPedId())
    end
    local ped = PlayerPedId()
    for id, cfg in pairs(Config.Stores) do
        local a = getStoreArea(id, cfg, ped)
        if a ~= 'outside' then return a, id end
    end
    return 'outside', nil
end)

exports('IsStoreClosed', function(storeId)
    local st = storesState[storeId]
    return (st and st.closed == true) or false
end)

exports('IsStoreRobberyActive', function(storeId)
    local st = storesState[storeId]
    return (st and st.active == true and st.closed ~= true) or false
end)

exports('GetStoreClerk', function(storeId)
    local netInfo = storeNpcsNet[storeId]
    if not netInfo or not netInfo.clerkNet then return 0 end
    return resolveNetPed(netInfo.clerkNet)
end)

-- Read-only snapshot for depot_devtools debug overlay
exports('GetDebugState', function()
    local ped = PlayerPedId()
    local pPos = GetEntityCoords(ped)
    local count, nearestId, nearestDist = 0, nil, 99999.0
    for storeId in pairs(activeStores) do
        count = count + 1
        local cfg = Config.Stores[storeId]
        if cfg then
            local d = #(pPos - cfg.center)
            if d < nearestDist then
                nearestId, nearestDist = storeId, d
            end
        end
    end

    local st  = nearestId and getStoreState(nearestId) or nil
    local rt  = nearestId and activeStores[nearestId] or nil
    local cfg = nearestId and Config.Stores[nearestId] or nil

    local regTotal, regLooted = 0, 0
    local camsTotal, camsLive = 0, 0
    local notesSpawned, notesSearched = 0, 0
    local clerkNerveLeft = -1.0
    local shopperSummary = 'none'

    if cfg and st and rt then
        for regKey in pairs(rt.registerMap or {}) do
            regTotal = regTotal + 1
            if st.registersLooted and st.registersLooted[regKey] then
                regLooted = regLooted + 1
            end
        end
        camsTotal = #(cfg.cameras or {})
        for idx = 1, camsTotal do
            if not (st.disabledCams and st.disabledCams[idx]) then
                camsLive = camsLive + 1
            end
        end
        for _, obj in pairs(rt.noteProps or {}) do
            if obj and DoesEntityExist(obj) then notesSpawned = notesSpawned + 1 end
        end
        for _ in pairs(st.searchedSpots or {}) do
            notesSearched = notesSearched + 1
        end
        if st.clerkState == 'hands_up' and rt.clerkLastAimedAt and rt.clerkLastAimedAt > 0 then
            local nerveMs = (Config.ClerkNerveRecoverySec or 10) * 1000
            clerkNerveLeft = math.max(0.0, (nerveMs - (GetGameTimer() - rt.clerkLastAimedAt)) / 1000.0)
        end
        local sCount = #(cfg.shoppers or {})
        if sCount > 0 then
            local parts = {}
            for idx = 1, sCount do
                parts[#parts + 1] = tostring((st.shopperStates and st.shopperStates[idx]) or (st.handsUp and 'hands_up' or 'idle'))
            end
            shopperSummary = ('%d (%s)'):format(sCount, table.concat(parts, ', '))
        end
    end

    return {
        activeStoresCount    = count,
        nearestStoreId       = nearestId,
        nearestDist          = nearestId and nearestDist or nil,
        area                 = nearestId and getStoreArea(nearestId, cfg, ped) or 'outside',
        inProgress           = (st and st.active == true and st.closed ~= true) or false,
        startReason          = st and st.startReason or nil,
        occupantsCount       = st and st.occupantsCount or 0,
        closeRemaining       = st and st.closeRemaining or 0,
        reopenRemaining      = st and st.reopenRemaining or 0,
        frontDoorsCount      = rt and #(rt.frontDoors or {}) or 0,
        frontDoorsLocked     = (st and st.closed == true) or false,
        registersTotal       = regTotal,
        registersLootedCount = regLooted,
        camsTotal            = camsTotal,
        camsLive             = camsLive,
        clerkNerveLeft       = clerkNerveLeft,
        shopperSummary       = shopperSummary,
        notesSpawned         = notesSpawned,
        notesSearched        = notesSearched,
        state                = st,
        hasStickyBomb        = hasStickyBomb,
        hasZipTie            = hasZipTie,
        alarmActive          = alarmActive,
        isBusy               = isBusy,
    }
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    setAlarmNui(false, 0.0)
    removeAllStoreBlips()
    for id, obj in pairs(activeBombProps) do
        if DoesEntityExist(obj) then DeleteEntity(obj) end
        activeBombProps[id] = nil
    end
    for storeId in pairs(activeStores) do
        teardownStore(storeId)
    end
end)
