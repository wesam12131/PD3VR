local Actions              = {}
local PD3AnimController    = require("libs/PD3AnimationController")
local attachments          = require("libs/attachments")
local uevrUtils            = require("libs/uevr_utils")
local controllers          = require('libs/controllers')
local animation            = require("libs/animation")
local PD3UserConfig        = require("libs/config/PD3UserConfig")
local handsAnimation       = require("libs/hands_animation")
local ik                   = require("libs/ik")
local input                = require("libs/input")
local PD3Interactions      = require("PD3Interactions")

local EmptyCycleProperties = { "bIsEmptyCycleNeeded", "bIsCycleNeeded", "bIsLeftCycleNeeded" }

local pawn
local attributeSet
local ExperimentalModule
local isInitialized        = false


function Actions.Init(experimentalModule)
    pawn = uevrUtils.get_local_pawn()
    attributeSet = pawn.PlayerAttributeSet
    ExperimentalModule = experimentalModule
    isInitialized = false
end

function resetEmptyCycle()
    -- Essentially, ReplicatedReloadState is an array consisting of 3 elements (Primary,Secondary,Overkill)
    -- Only one is natively accessed in lua for some reason
    -- used to be c++ but I don't want it to break later on so here it is in lua, I'll keep the C++ implementation incase this doesn't work for multiplayer

    local currentReloadState        = pawn.ReplicatedReloadState
    local slot                      = pawn.CurrentEquippableIndex

    local ReloadStateStruct         = uevr.api:find_uobject("ScriptStruct /Script/Starbreeze.SBZReplicatedReloadState")
    :as_struct()
    local CombinedReloadStateStruct = uevr.api:find_uobject("ScriptStruct /Script/Starbreeze.SBZCombinedReloadState")
    :as_struct()

    local ReloadStateSize           = ReloadStateStruct:get_properties_size()
    local slotSize                  = CombinedReloadStateStruct:get_properties_size()

    local arrayOffset               = ReloadStateStruct:find_property("Array"):get_offset()
    local base                      = arrayOffset + slot * slotSize


    for _, name in ipairs(EmptyCycleProperties) do
        currentReloadState:write_byte(
            base + CombinedReloadStateStruct:find_property(name):get_offset(), 0)
    end

    pawn.CurrentEquippable.bIsEmpty = false
    pawn.CurrentEquippable.bIsReloading = false
    -- uevr.api:dispatch_custom_event("ResetReloadCycleNative", "")
end

-- Weaponslot: "Primary" | "Secondary"
--
-- AmmoType: "Loaded" "Inventory"
function Actions:GetWeaponAmmo(WeaponSlot, AmmoType)
    return attributeSet[WeaponSlot .. "EquippableAmmo" .. AmmoType].CurrentValue
end

-- Weaponslot: "Primary" | "Secondary"
--
-- AmmoType: "Loaded" "Inventory"
--
-- newValue: number value
function Actions:SetWeaponAmmo(WeaponSlot, AmmoType, newValue)
    if AmmoType == "Loaded" and Actions:GetWeaponAmmo(WeaponSlot, "Loaded") == 0 and newValue ~= 0 then resetEmptyCycle() end
    attributeSet["Multicast_Set" .. WeaponSlot .. "EquippableAmmo" .. AmmoType](attributeSet, newValue)
end

-- Handles both inserting a mag (first if clause) and grabbing mag out of the well
function Actions:Reload(HandState, HandModel, WeaponState, Handed, ReloadType)
    local MagazineState = WeaponState.MagazineState

    if ReloadType == "Manual" then
        if HandState.CurrentAction == "HoldingMag" and HandState.CurrentItem
            and (MagazineState.State == "Grabbed" or MagazineState.State == "Dropped" or WeaponState.CycleMode == "Pump") then             -- Reload logic


            -- check mag distance from actual mag
            -- if close enough and orienting mostly the same as the other mag, ,unattach the prop mag,destroy it, show the actual mag
            -- don't rely on starbreeze's reloading system, do it yourself

            local EquippableConfigData = pawn.CurrentEquippableConfig.EquippableData
            --local MaxLoadedMag = EquippableConfigData.FireData.AmmoLoadedMax     -- total in loaded
            local MinLoadedMag = WeaponState.MagazineState.MaxMagazineCapacity
            local ReserveTotal = Actions:GetWeaponAmmo(WeaponState.Slot, "Inventory")
            local currentInMag = Actions:GetWeaponAmmo(WeaponState.Slot, "Loaded")

            local TotalInMag = MagazineState.LastMagazineGrabbedCapacity ~= 0 and
                MagazineState.LastMagazineGrabbedCapacity
                or 0
            local newMagTotal = math.min(MinLoadedMag,
                MagazineState.LastMagazineGrabbedCapacity ~= 0 and MagazineState.LastMagazineGrabbedCapacity or
                TotalInMag + ReserveTotal)

            local newReserve = math.max(0, ReserveTotal - (newMagTotal - TotalInMag))

            attachments.detachGripAttachments(Handed)
            SetMeshVisibility({ HandState.CurrentItem }, false)
            SetMeshVisibility({ MagazineState.Model }, true)
            Actions:Unequip(HandState, WeaponState, Handed,
                { CollisionEnabled = false, DestroyCurrentItem = true })
            local isMagEmpty = currentInMag <= 0
            local isMagGrabbedEmpty = MagazineState.LastMagazineGrabbedCapacity <= 0
            local isAdditive = WeaponState.IsCyclePerRound



            if isMagEmpty and not PD3UserConfig.Settings["AutoChamber"]
                and (isMagGrabbedEmpty or WeaponState.State == "Unloaded") then
                Actions:SetWeaponAmmo(WeaponState.Slot, "Inventory", newReserve)

                MagazineState.LastMagazineGrabbedCapacity = newMagTotal
                WeaponState.State = "Unloaded"
            elseif isAdditive and not isMagEmpty then
                local maxLoaded = pawn.CurrentEquippableConfig.EquippableData.FireData.AmmoLoadedMax
                if ReserveTotal > 0 and currentInMag < maxLoaded then
                    resetEmptyCycle()
                    Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", currentInMag + 1)
                    Actions:SetWeaponAmmo(WeaponState.Slot, "Inventory", ReserveTotal - 1)
                end
                MagazineState.LastMagazineGrabbedCapacity = 0
            elseif isMagEmpty and isMagGrabbedEmpty and PD3UserConfig.Settings["AutoChamber"] then
                resetEmptyCycle()
                Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", newMagTotal)
                Actions:SetWeaponAmmo(WeaponState.Slot, "Inventory", newReserve)
                MagazineState.LastMagazineGrabbedCapacity = 0
            elseif not (isMagEmpty and isMagGrabbedEmpty) or PD3UserConfig.Settings["AutoChamber"] then
                --cause emptycycle is initiated automatically and the VR player can't replicate it
                resetEmptyCycle()
                Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", newMagTotal)
                Actions:SetWeaponAmmo(WeaponState.Slot, "Inventory", newReserve)
                MagazineState.LastMagazineGrabbedCapacity = 0
                WeaponState.State = "Chambered"
            end

            --        resetEmptyCycle()
            MagazineState.LastGrabbedMag = 0
            MagazineState.State = ""
        else
            -- Grab mag out of magwell

            if WeaponState.Model and MagazineState.Model then
                --    uevr.api:dispatch_custom_event("Restrict",serializeTable({ "GA_Fire", "GA_Reload", "SBZPlayerRunExitAbility" }, { true }))


                if MagazineState.State == "Gripped" then
                    attachments.detach(MagazineState.Model)
                    uevrUtils.executeUEVRCallbacks("on_accessory_detach", Handed)
                    HandState.IsAttached = false
                    handsAnimation.resetHandAnimations(Handed)
                    handsAnimation.setHoldingAttachment(Handed, false)
                end

                SetMeshVisibility({ MagazineState.Model }, false)

                Actions:Equip(WeaponState, HandState, Handed,
                    { Pose = "ReloadPose", Prop = MagazineState.Model })

                -- Equip the PropMag
                WeaponState.State = "Unloaded"
                MagazineState.State = "Grabbed"
                HandState.CurrentAction = "HoldingMag"
                if pawn.CurrentEquippable.AmmoLoaded > 0 or MagazineState.LastMagazineGrabbedCapacity <= 0 then
                    MagazineState.LastMagazineGrabbedCapacity = math.max(0,
                        Actions:GetWeaponAmmo(WeaponState.Slot, "Loaded"))
                end
                if pawn.CurrentEquippable.AmmoLoaded > 0 then Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", 1.0) end
            else             -- shotguns will need straight up a slug grab and an insert, Dynamic grab system?

            end
        end
    elseif ReloadType == "AutomaticEjection" then
        local PropMag
        local PropMag = autoCreateMesh(MagazineState.Model, { parent = pawn, useDefaultPose = false })



        QueueForGC(PropMag)

        SetMeshVisibility({ MagazineState.Model }, false)
        SetMeshVisibility({ PropMag }, true)
        PropMag:K2_SetWorldLocationAndRotation(MagazineState.Model:K2_GetComponentLocation(),
            MagazineState.Model:K2_GetComponentRotation(), false, reusable_hit_result, false)

        local downDir = kismet_math_library:NegateVector(kismet_math_library:GetUpVector(PropMag:K2_GetComponentRotation()))

        -- If proxy, apply to its proxy, if not then apply it to propmag
        local ImpulseMesh = SetMeshCollision(PropMag, true) or PropMag
        ScheduleActorDespawn(PropMag, 30, "None")
        if ImpulseMesh ~= PropMag then ScheduleActorDespawn(ImpulseMesh, 30, "None") end


        ImpulseMesh:AddImpulse(downDir * 300, uevrUtils.fname_from_string(""), true)
        MagazineState.State = "Dropped"
        MagazineState.LastMagazineGrabbedCapacity = 0
        WeaponState.State = "Unloaded"

        if pawn.CurrentEquippable.AmmoLoaded > 0 then
            Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", 1.0)
        else
            Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", 0.0)
        end
        -- later stop it?
        -- after lerping it to said position
    end
    --end
end

local function moveBoltGroup(WeaponState, rackedBone, xOffset)
    local gunPos = WeaponState.Model:K2_GetComponentToWorld()
    for _, bone in ipairs(WeaponState.BoltBones or {}) do
        local actualBone = animation.findBoneFName(WeaponState.Model, bone)
        local loc = kismet_math_library:InverseTransformLocation(gunPos, WeaponState.Model:GetSocketLocation(actualBone))
        loc.X = loc.X + xOffset
        WeaponState.FakeModel:SetBoneLocationByName(actualBone, kismet_math_library:TransformLocation(gunPos, loc))
    end
end


-- Handles manual bolting, auto-firing bolts (because SBZ doesn't animate some gun bolts and they do to some and somehow I broke the ones that DO animate soooo
-- really fun shit)
function Actions:BoltWeapon(HandState, WeaponState, HandModel, HandedIndex, currentState, boltBone, boltType)
    local MagazineState = WeaponState.MagazineState
    if boltType == "Manual" and currentState == "Grab" then
        -- if its a bolt bone, it should already be attached from prior,

        uevrUtils.destroyDeferral("AutoBoltMovement")
        uevrUtils.destroyDeferral("BoltSettle")
        if WeaponState.CycleMode ~= "Pump" then
            AttachHandAccurate(
                HandedIndex,
                ExperimentalModule.VRState.BaseModel,
                WeaponState.FakeModel,
                boltBone,
                HandedIndex == 0 and { 17.5, 0, 90 } or { 42.5, 0, 90 },
                nil,
                HandedIndexToString(HandedIndex),
                "PalmSurface"
            )

            handsAnimation.setAutoHandleInput(false)
            handsAnimation.resetHandAnimations(HandedIndex)
            handsAnimation.handleInputForHands(
                GetLastState(),
                handsAnimation.getHoldingAttachment(Handed.Right),
                handsAnimation.getHoldingAttachment(Handed.Left),
                true,
                false,
                true
            )

            moveBoltGroup(WeaponState, boltBone, 0)
        else
            local boneFName = uevrUtils.fname_from_string(boltBone)
            local lastX, still, moved = nil, 0, false
            local startTime = os.clock()
            loopUntil("BoltSettle", 16, function()
                if not uevrUtils.getValid(WeaponState.Model) then return false end
                moveBoltGroup(WeaponState, boltBone, 0)
                local x = WeaponState.Model:GetSocketTransform(boneFName, 2).Translation.X
                if lastX and math.abs(x - lastX) >= 0.01 then
                    moved, still = true, 0
                else
                    still = still + 1
                end
                lastX = x
                -- game anim playing: follow it until it settles; nothing moving: hand over after ~50 ms
                if still >= (moved and 10 or 3) or os.clock() - startTime > 2 then return false end
            end)
        end




        HandState.IsAttached = true
        HandState.CurrentAction = "HoldingBolt"

        WeaponState.FakeModel:SetBoneLocationByName(uevrUtils.fname_from_string(boltBone),
            WeaponState.Model:GetSocketLocation(uevrUtils.fname_from_string(boltBone)))
        WeaponState.FakeModel:UnHideBoneByName(uevrUtils.fname_from_string(boltBone))


        SetBoneVisibility(WeaponState.Model, WeaponState.BoltBones, false)
        SetBoneVisibility(WeaponState.FakeModel, WeaponState.BoltBones, true)
        SetBoneVisibility(WeaponState.Model, { boltBone }, false)
        local lastControllerLocal = kismet_math_library:InverseTransformLocation(
            WeaponState.Model:K2_GetComponentToWorld(), controllers.getControllerLocation(HandedIndex))

        SlidBackFully = false
        loopUntil("Bolting", 20, function()
            local currentInMag = Actions:GetWeaponAmmo(WeaponState.Slot, "Loaded")
            local controllerPos = controllers.getControllerLocation(HandedIndex)
            if lastControllerLocal then
                local worldTransform = WeaponState.Model:K2_GetComponentToWorld()
                local boneFName = uevrUtils.fname_from_string(boltBone)

                local handLocal = kismet_math_library:InverseTransformLocation(worldTransform, controllerPos)
                local handleLocal = WeaponState.Model:GetSocketTransform(boneFName, 2).Translation.X
                local bodyLocal = handleLocal + (WeaponState.BoltTravelX or 0)

                local delta = handLocal.X - lastControllerLocal.X
                local travel = math.abs(bodyLocal - handleLocal)
                local lo, hi = math.min(handleLocal, bodyLocal), math.max(handleLocal, bodyLocal)

                local position = kismet_math_library:InverseTransformLocation(worldTransform,
                    WeaponState.FakeModel:GetSocketLocation(boneFName))
                local posLocal = position.X
                local newLocal = math.max(lo, math.min(hi, posLocal + delta))
                local boltProgress = travel > 0 and math.abs(newLocal - handleLocal) / travel or 0

                --.MaxBoltTravel is a location socket loc in local space
                if boltProgress >= 0.9 then SlidBackFully = true end


                if boltProgress <= 0 and (WeaponState.State == "Unloaded" and currentInMag == 0 or currentInMag == 0) and SlidBackFully then
                    -- resetEmptyCycle()
                    if not WeaponState.IsCyclePerRound then
                        Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded",
                            WeaponState.MagazineState.LastMagazineGrabbedCapacity)
                        MagazineState.LastMagazineGrabbedCapacity = 0
                    elseif MagazineState.LastMagazineGrabbedCapacity > 0 then     -- shotgun and pending bullet
                        resetEmptyCycle()
                        Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", MagazineState.LastMagazineGrabbedCapacity)
                        MagazineState.LastMagazineGrabbedCapacity = 0
                        WeaponState.State = "Loaded"
                    end
                    WeaponState.State = "Loaded"
                elseif boltProgress <= 0 and currentInMag >= 0 and SlidBackFully then
                    if not WeaponState.IsCyclePerRound then
                        WeaponState.State = "Loaded"
                    else
                        RestrictAbilities(false, { "GA_PlayerEndCycle" })
                        uevr.api:dispatch_custom_event("ActivateAbility", "GA_PlayerEndCycleReload")
                        WeaponState.State = "Loaded"
                    end
                elseif boltProgress >= 0.75 and WeaponState.State ~= "Unloaded" and currentInMag >= 1 then
                    WeaponState.State = "Unloaded"
                    SlidBackFully = true
                    for i, v in pairs(WeaponState.Parts) do
                        if v and v:get_full_name():find("Ammo") then
                            -- Needs two branches, one for actual reloads and one for IsCyclePerRound
                            -- Actual reloads stays but iscycleperround needs to:
                            -- eject actual mag, and only unlock GA_Fire when loaded and slidback fully
                            local newBullet = autoCreateMesh(v)
                            local shellLoc = WeaponState.Model:GetSocketLocation(uevrUtils.fname_from_string("L_Shell"))
                            local shellRot = WeaponState.Model:GetSocketRotation(uevrUtils.fname_from_string("L_Shell"))
                            local meshProxy = SetMeshCollision(newBullet, true)

                            newBullet:K2_SetWorldLocation(shellLoc, false, reusable_hit_result, false)
                            meshProxy:AddImpulse(uevrUtils.getForwardVector(shellRot) * 250, "", true)

                            QueueForGC(newBullet)
                            ScheduleActorDespawn(meshProxy, 15, "None")
                            Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded",
                                currentInMag - 1 == 0 and 0 or currentInMag - 1)
                        end
                    end
                end
                if boltProgress <= 0 and SlidBackFully then
                    SlidBackFully = false
                end

                ---------

                WeaponState.FakeModel:SetBoneLocationByName(boneFName,
                    kismet_math_library:TransformLocation(worldTransform,
                        uevrUtils.vector_3f(newLocal, position.Y, position.Z)))

                moveBoltGroup(WeaponState, boltBone, newLocal - handleLocal)
            end

            -- Set offset of the connection so that it updates fast
            lastControllerLocal = kismet_math_library:InverseTransformLocation(
                WeaponState.Model:K2_GetComponentToWorld(), controllers.getControllerLocation(HandedIndex))
        end)
    elseif currentState == "Auto" then
        uevrUtils.destroyDeferral("AutoBoltMovement")
        uevrUtils.destroyDeferral("BoltSettle")
        -- need to factor in if the person grabs mid shot need to be ignored
        SetBoneVisibility(WeaponState.Model, WeaponState.BoltBones, false)
        SetBoneVisibility(WeaponState.FakeModel, WeaponState.BoltBones, true)
        local alpha = 0
        local start = os.clock()
        local fireRate = WeaponState.Equippable.EquippableConfig.EquippableData.FireData.RoundsPerMinute or 0
        local kick = math.min(60 / fireRate * 0.8, 0.08) * (0.9 + math.random() * 0.2)
        loopUntil("AutoBoltMovement", 20, function()
            local alpha = math.min((os.clock() - start) / kick, 1)
            local amount = 1 - math.abs(2 * alpha - 1) * (0.95 + math.random() * 0.05)
            moveBoltGroup(WeaponState, boltBone, WeaponState.BoltTravelX * amount)
            if alpha == 1 then
                SetBoneVisibility(WeaponState.Model, WeaponState.BoltBones, true)
                SetBoneVisibility(WeaponState.FakeModel, WeaponState.BoltBones, false)
                return false
            end
        end)
    elseif currentState == "Drop" then
        if SlidBackFully then
            if WeaponState.State == "Unloaded" and MagazineState.LastMagazineGrabbedCapacity > 0 and not WeaponState.IsCyclePerRound then
                resetEmptyCycle()

                Actions:SetWeaponAmmo(WeaponState.Slot, "Loaded", MagazineState.LastMagazineGrabbedCapacity)
            elseif WeaponState.State == "Unloaded" and MagazineState.LastMagazineGrabbedCapacity > 0 and WeaponState.IsCyclePerRound then

            end
            if not WeaponState.IsCyclePerRound then MagazineState.LastMagazineGrabbedCapacity = 0 end
        end
        SlidBackFully = false
        uevrUtils.destroyDeferral("Bolting")

        moveBoltGroup(WeaponState, boltBone, 0)
        SetBoneVisibility(WeaponState.Model, WeaponState.BoltBones, true)
        SetBoneVisibility(WeaponState.FakeModel, WeaponState.BoltBones, false)
        SetBoneVisibility(WeaponState.Model, { boltBone }, true)
        SetBoneVisibility(WeaponState.FakeModel, { boltBone }, false)
        WeaponState.FakeModel:SetBoneLocationByName(
            uevrUtils.fname_from_string(boltBone),
            WeaponState.Model:GetSocketLocation(
                uevrUtils.fname_from_string(boltBone)))

        handsAnimation.setAutoHandleInput(true)
        handsAnimation.resetHandAnimations(HandedIndex)
        handsAnimation.setHoldingAttachment(HandedIndex, false)
        if WeaponState.CycleMode ~= "Pump" then
            Actions:Unequip(HandState, WeaponState, HandedIndex)
        end
    end
end

local throwStrengthMultiplier = 6
local minimumThrowSpeed       = 300

-- could be broken in MP :shrug:
local function redirectThrownProjectile(throwVelocity, thrownActor, throwingHandIndex, releaseLocation)
    local frames = 0
    local handSpeed = math.sqrt(throwVelocity.X ^ 2 + throwVelocity.Y ^ 2 + throwVelocity.Z ^ 2)
    if handSpeed < 0.0001 then return end                  -- FIX: no swing, nothing to scale (avoids divide by 0)

    uevrUtils.destroyDeferral("RedirectThrow")             -- FIX: a fast second throw doesn't stack loops
    loopUntil("RedirectThrow", 16, function()
        frames = frames + 1
        if frames > 60 or not uevrUtils.validate_object(thrownActor) then return false end

        local projectileMovement = thrownActor.ProjectileMovementComponent
        if not projectileMovement then return end             -- FIX: not a projectile yet, keep waiting

        local gameVelocity = projectileMovement.Velocity
        local gameSpeed = math.sqrt(gameVelocity.X ^ 2 + gameVelocity.Y ^ 2 + gameVelocity.Z ^ 2)

        if gameSpeed <= 500 then return end             -- not launched yet, keep waiting

        if releaseLocation then thrownActor:K2_SetActorLocation(releaseLocation, false, reusable_hit_result, true) end

        local targetSpeed = math.max(minimumThrowSpeed, math.min(handSpeed * throwStrengthMultiplier, gameSpeed))
        -- FIX: keep the game's direction (= your aim mode), only scale speed by your swing
        projectileMovement.Velocity = uevrUtils.vector(
            gameVelocity.X / gameSpeed * targetSpeed,
            gameVelocity.Y / gameSpeed * targetSpeed,
            gameVelocity.Z / gameSpeed * targetSpeed)
        return false
    end)
end


function Actions:ActivateThrowable(throwableState, ASBZThrowable)
    -- FIX: always set (before, only aim mode 5 set it, so it was nil for 2/3/4)
    local HandToThrow
    if throwableState.Config.IsPin then
        HandToThrow = ExperimentalModule.VRState.PrimaryHandIndex
    else
        HandToThrow = ExperimentalModule.VRState.SecondaryHandIndex
    end

    local preferredAimMode = input.GetAimMethod()
    if preferredAimMode == input.AimMethod.UEVR then preferredAimMode = nil end            -- UEVR aim mode: leave the game's throw alone

    local function Throw()
        local wasRestricted = AreAbilitiesRestricted()
        if wasRestricted then RestrictAbilities(false, { "GA_ThrowItem_C" }) end
        pawn.AbilitySystem:PressInputID(14)
        uevrUtils.delay(100, function()
            pawn.AbilitySystem:ReleaseInputID(14)
            if wasRestricted and AreAbilitiesRestricted() then
                RestrictAbilities(true, { "GA_ThrowItem_C" })             -- only put back what we lifted
            end
        end)
    end

    -- FIX: removed the "== 1 then return" that sat before Throw() (UEVR aim mode never threw)
    -- FIX: removed PD3UserConfig.OverrideSetting (SeekChanges only applies it every 500 ms, too late for a throw)

    -- pin grenades: first call pulls the pin
    if throwableState.Config.IsPin and throwableState.State ~= "Active" and throwableState.State ~= "Thrown" then
        Throw()
        throwableState.State = "Active"
        return
    end

    -- FIX: aim with the throwing hand during the throw, applied next tick; HMD keeps aiming with your head
    if preferredAimMode and preferredAimMode ~= input.AimMethod.HEAD then
        input.setOverrideAimMethod(HandToThrow == Handed.Right and input.AimMethod.RIGHT_CONTROLLER or
        input.AimMethod.LEFT_CONTROLLER)
        uevrUtils.delay(1000, function() input.setOverrideAimMethod(nil) end)             -- always restored
    end

    if not throwableState.Config.IsPin then Throw() end

    if not preferredAimMode then return end

    -- FIX: uncommented, and reads the throwing hand (was the aim mode number, so nil)
    local peakVelocity = GetControllerVelocity(HandToThrow, true)
    if not peakVelocity then return end

    -- FIX: read at release, not 150 ms later
    local releaseLocation = controllers.getControllerLocation(HandToThrow)

    -- the game throws the grenade that is in hand right now; prefer the live one over a cached reference
    local liveHeldThrowable = pawn.ReplicatedThrowableArray and pawn.ReplicatedThrowableArray[1]
    local thrownActor = uevrUtils.validate_object(liveHeldThrowable) and liveHeldThrowable or ASBZThrowable

    uevrUtils.delay(150, function()
        if uevrUtils.validate_object(thrownActor) then
            redirectThrownProjectile(peakVelocity, thrownActor, HandToThrow, releaseLocation)
        end
        -- FIX: removed OverrideSetting restore (the delay above restores the aim)
    end)
end

local peak = 0
local RecoilOffset = { Pitch = 0, Yaw = 0, LastUpdated = 0 }
local RecoveryRate = 0.9
local RecoverySpeed = 2
-- local Scale= 1
local recoveryStartTime = nil
local lastTickTime = nil
local lastShot = nil
local isRecoilEnabled = false


function Actions:EnableRecoil(isEnabled)
    if not isInitialized then
        isInitialized = true

        local function interceptRecoil()
            if not isRecoilEnabled then return end
            if not lastShot or os.clock() - lastShot >= 0.2 then
                input.resetRecoil()
                peak = 0
            end
            lastShot = os.clock()
            recoveryStartTime = nil

            uevrUtils.destroyDeferral("CaptureRecoil")
            loopUntil("CaptureRecoil", 10, function()
                if not isRecoilEnabled then return end
                local p, y = input.getRecoil()
                local now = os.clock()
                local sinceShot = now - lastShot

                peak = math.max(peak, p)

                if sinceShot <= 0.3 then
                    RecoilOffset.Pitch, RecoilOffset.Yaw = p, y
                    recoveryStartTime = nil
                else
                    if recoveryStartTime == nil then recoveryStartTime = now end
                    local recoveryElapsed = now - recoveryStartTime


                    local accel = math.exp(-RecoverySpeed * recoveryElapsed)
                    RecoilOffset.Pitch = p * accel
                    RecoilOffset.Yaw = y * accel

                    if p <= 0 or math.abs(RecoilOffset.Pitch) < 0.01 then
                        input.resetRecoil()
                        RecoilOffset.Pitch, RecoilOffset.Yaw = 0, 0
                        peak = 0
                        return false
                    end
                end
            end)
        end

        ik.setTargetModifier(function(hand, loc, rot)
            if not isRecoilEnabled then return end

            if hand ~= ExperimentalModule.VRState.PrimaryHandIndex then return end

            if ExperimentalModule.VRState.HandStates[HandedIndexToString(hand) .. "State"].CurrentAction ~= "HoldingWeapon" then return end
            if RecoilOffset.Pitch == 0 and RecoilOffset.Yaw == 0 then return end


            local s = (ExperimentalModule.VRState.HandStates[HandedIndexToString(ExperimentalModule.VRState.SecondaryHandIndex) .. "State"].CurrentAction == "HoldingWeapon" and 0.5 or 1.0)
            local kick = uevrUtils.rotator(RecoilOffset.Pitch * s, RecoilOffset.Yaw * s, 0)
            return loc, kismet_math_library:ComposeRotators(kick, rot)
        end)

        RegisterGASActivation("GA_Fire", "On", false, interceptRecoil)
    end


    isRecoilEnabled = isEnabled
end

-- Handles equipping a  weapon or  a prop
function Actions:Equip(WeaponState, HandState, Handed, settings)
    settings               = settings or {}
    WeaponState            = WeaponState or {}
    local Prop             = settings.Prop
    local PropName         = settings.PropName
    local Pose             = settings.Pose or "GripPose"
    local CollisionEnabled = settings.CollisionEnabled or false
    local KeepRotation     = settings.KeepRotation and 1 or 2
    local useOriginalProp  = settings.UseOriginalProp or false
    local PoseMesh         = ExperimentalModule.VRState.HandModel       -- fingers you see
    local AttachMesh       = ExperimentalModule.VRState.BaseModel       -- where props hang
    -- if not  PD3UserConfig.Settings["isCalibrating"] then
    local newProp                = nil
    local MagazineState    = WeaponState and WeaponState.MagazineState
    local HandedName       = HandedIndexToString(Handed)

    if not Prop then             -- Weapon meshs hould already be attached
        if MagazineState.State ~= "" then MagazineState.LastMagazineGrabbedCapacity = 0 end

        HandState.CurrentAction = "HoldingWeapon"
        SetMeshVisibility({ pawn.CurrentEquippable.Mesh, WeaponState.Model }, true)

        RestrictAbilities(true)
        RestrictAbilities(false, { "GA_Fire" })
        -- Switch to secondary/primary
    elseif Prop then
        if not useOriginalProp then
            local propType = Prop:get_class():get_fname():to_string()
            newProp = autoCreateMesh(Prop, { parent = pawn, useDefaultPose = false }, "SkeletalMesh")
        else
            newProp = Prop
        end

        QueueForGC(newProp)


        if CollisionEnabled then SetMeshCollision(newProp, true) end

        SetMeshVisibility({ newProp }, true)
        newProp:K2_AttachToComponent(
            AttachMesh,
            uevrUtils.fname_from_string(HandedName .. "Weapon"),
            2,
            KeepRotation,
            1,
            true
        )

        if not PropName or PropName and not (PropName:find("Grenade") or PropName:find("Knife")) then
            -- the function returns the hand to object offset, so negate it for the opposite
            local DynHandOffset = CalculateDynamicHandOffset(
                AttachMesh,
                HandedName:find("Right") and "Right" or "Left",
                AttachMesh,
                HandedName .. "Weapon",
                HandedName .. "Weapon",
                "PalmSurface")

            newProp:K2_SetRelativeLocation(uevrUtils.vector_3f(-DynHandOffset[1], -DynHandOffset[2], -DynHandOffset[3]),
                false, reusable_hit_result, false)
            -- the above only corrects it but its origin point can be its top point so it looks like the head of the item is at the palm and the rest is dangling
            -- instead of the item looking like its gripped by its center, so this corrects it

            local asset = newProp.GetSkeletalMeshAsset and newProp:GetSkeletalMeshAsset()
            if asset then
                local boundsOrigin, worldTransform = asset:GetImportedBounds().Origin, newProp:K2_GetComponentToWorld()

                local centerOffset = kismet_math_library:TransformLocation(worldTransform,
                        uevrUtils.vector_3f(boundsOrigin.X, boundsOrigin.Y, boundsOrigin.Z))
                    - kismet_math_library:TransformLocation(worldTransform, uevrUtils.vector_3f(0, 0, 0))
                newProp:K2_AddWorldOffset(centerOffset * -1, false, reusable_hit_result, false)
            end
        end
    end


    handsAnimation.setHoldingAttachment(Handed, true)
    PD3AnimController.ApplyHandPose({ TargetMesh = PoseMesh, AnimSlot = HandedName, Pose = Pose, PoseType = "Rotation", ObjectName =
    WeaponState and WeaponState.Name or PropName })

    HandState.CurrentItem = newProp or WeaponState.Model
end

-- unequipping a prop/weapon and resetting weaponstate
function Actions:Unequip(HandState, WeaponState, Handed, settings)
    settings                 = settings or {}
    WeaponState              = WeaponState or {}
    local propName           = settings.PropName
    local CollisionEnabled   = settings.CollisionEnabled or false
    local DestroyCurrentItem = settings.DestroyCurrentItem or false
    local PoseMesh           = ExperimentalModule.VRState.HandModel
    local AttachMesh         = ExperimentalModule.VRState.BaseModel
    local HandedName         = HandedIndexToString(Handed)
    local MagazineState      = WeaponState and WeaponState.MagazineState or nil

    if WeaponState and HandState.CurrentItem == WeaponState.Model and Handed == PD3UserConfig.Settings["PreferredHand"] then
        --- do offhand
      local OffHand = ExperimentalModule.VRState.SecondaryHandIndex
if ExperimentalModule.VRState.HandStates[HandedIndexToString(OffHand) .. "State"].IsAttached then
    for _, name in pairs({ "RackWeapon", "SecondaryHandWeaponGrip", "MagGrip" }) do   PD3Interactions.ForceReleaseInteraction(name, OffHand) end
end

    if not (MagazineState and MagazineState.State == "" and MagazineState.LastMagazineGrabbedCapacity > 0) then WeaponState.State = "" end

        --MagazineState.State = ""

        -- the OVK actor gets replaced by the game, so drop its cache and fake model
        if WeaponState.Slot == "Overkill" then
            if WeaponState.FakeModel and uevrUtils.getValid(WeaponState.FakeModel) then
                WeaponState.FakeModel:K2_DestroyComponent()
            end
            WeaponState.Model, WeaponState.FakeModel = nil, nil
        end
        if ExperimentalModule.Weapons.Current then SetMeshVisibility({ ExperimentalModule.Weapons.Current.Model }, false) end

        handsAnimation.resetHandAnimations(Handed)
        handsAnimation.setHoldingAttachment(Handed, false)
        PD3AnimController.ApplyHandPose({
            TargetMesh = PoseMesh,
            AnimSlot = HandedName,
            Pose = "OriginalPose",
            PoseType = "Rotation",
            ObjectName = WeaponState.Name or propName
        })


        ExperimentalModule.Weapons.Current = nil
        RestrictAbilities(true)
        RestrictAbilities(true, { "GA_Fire" })
        attachments.detachGripAttachments(Handed)
        HandState.CurrentItem = nil
        HandState.IsAttached = false
        HandState.CurrentAction = ""

        uevrUtils.executeUEVRCallbacks("on_accessory_detach", Handed)
    elseif HandState.CurrentItem or HandState.IsAttached then             -- prop
        uevrUtils.executeUEVRCallbacks("on_accessory_detach", Handed)
        if DestroyCurrentItem and HandState.CurrentItem then
            HandState.CurrentItem:K2_DetachFromComponent(0)

            HandState.CurrentItem:K2_DestroyComponent()
        else
            attachments.detachGripAttachments(Handed)
        end
        if HandState.CurrentItem and CollisionEnabled then
            local isProxy = SetMeshCollision(HandState.CurrentItem, true)
            local inheritedVelocity = GetControllerVelocity(Handed)

            ScheduleActorDespawn(HandState.CurrentItem, 30, "None")
            if isProxy then ScheduleActorDespawn(isProxy, 30, "None") end
            -- proxy gets attached to a sphere so detaching it here will freeze it in place
            if not isProxy then
                attachments.detachGripAttachments(Handed)
                HandState.CurrentItem:AddImpulse(inheritedVelocity, uevrUtils.fname_from_string(""), false)
            else
                HandState.CurrentItem.AttachParent:AddImpulse(inheritedVelocity, uevrUtils.fname_from_string(""), false)
            end
        end
        HandState.CurrentItem = nil
        HandState.IsAttached = false
        HandState.CurrentAction = ""
        handsAnimation.resetHandAnimations(Handed)
        handsAnimation.setHoldingAttachment(Handed, false)
        PD3AnimController.ApplyHandPose({
            TargetMesh = PoseMesh,
            AnimSlot = HandedName,
            Pose = "OriginalPose",
            PoseType = "Rotation",
            ObjectName = propName or WeaponState.Name
        }
        )
    end

    -- hide weapon
end

-- GA_Phone_C's input ID is 27
function Actions:ActivatePhone(pawn, type)
    if type == "RequestOVKWeapon" then
        pawn.AbilitySystem:PressInputID(27)
        uevrUtils.delay(2000, function()
            pawn.AbilitySystem:ReleaseInputID(27)
        end)
    elseif type == "ActivateTool" then
        pawn.AbilitySystem:PressInputID(27)
        pawn.AbilitySystem:ReleaseInputID(27)
    end
end

function Actions:Melee()
    uevr.api:dispatch_custom_event("ActivateAbility", "GA_Melee")
end

-- Gameplay abilities activation C++ can only crouch and not uncrouch
function Actions:SetCrouching(IsCrouching)
    pawn.CharacterMovement.bWantsToCrouch = IsCrouching
end

function Actions:Jump()
    -- two methods here, either call GAS via C++ or just call pawn:Jump()
    pawn:Jump()
end

return Actions
