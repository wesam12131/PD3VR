--- For now its just to de-clutter experimental.lua
local PD3Inventory = {}
local uevrUtils = require("libs/uevr_utils")
local VRState
local weaponsTable
local ExperimentalModule
local PrimaryHandName 
local isInitiated = false
PD3Inventory.Init = function(Experimental)
    if not isInitiated then
    ExperimentalModule = Experimental
    VRState = Experimental.VRState
    weaponsTable = Experimental.Weapons
    PrimaryHandName = HandedIndexToString(Experimental.VRState.PrimaryHandIndex)

    initializeHolsters()
    isInitiated = true
    end
end

function PD3Inventory.Reset()
    isInitiated = false
end
PD3Inventory.defaultInventorySlotState   = {
    isVisible = true,
    OriginalMesh = nil, -- Actual mesh for the holster to be derived off of
    Mesh = nil,         -- Replicated mesh
    IsRegisteredForGC = false
}
PD3Inventory.InventorySlots = {
    Secondary = uevrUtils.deepCopyTable(PD3Inventory.defaultInventorySlotState),
    Pouch     = uevrUtils.deepCopyTable(PD3Inventory.defaultInventorySlotState),
    Phone     = uevrUtils.deepCopyTable(PD3Inventory.defaultInventorySlotState),
    Throwable = uevrUtils.deepCopyTable(PD3Inventory.defaultInventorySlotState)
}

   function PD3Inventory.updateHolster(name, meshSource, type, isVisible)
        local holster = PD3Inventory.InventorySlots[name]
        if holster.Mesh and isVisible ~= nil then
            holster.isVisible = isVisible
            SetMeshVisibility({ holster.Mesh }, isVisible)
        else
            -- source mesh
            if holster.SourceMesh == meshSource and uevrUtils.getValid(holster.Mesh) then return end
            if holster.Mesh then
                uevrUtils.destroyComponent(holster.Mesh, false)
                holster.Mesh = nil
            end

            holster.SourceMesh = meshSource
            holster.Mesh = autoCreateMesh(meshSource, { parent = pawn }, type)
            QueueForGC(holster.Mesh)
            holster.IsRegisteredForGC = true
            ReorderSlots()
        end
    end

        function  ReorderSlots()
        local handedString         = PrimaryHandName == "RightHand" and "Right" or "Left"
        local oppositeHandedString = PrimaryHandName == "RightHand" and "Left" or "Right"


        local lastIteration  = 0
        local itemsInBetween = 0

        -- Start at 1, if there's no end then the second one will be the end
        -- If theres a start and an end, take the first and offset
        local InvertYOffset  = VRState.IsLeftHanded and 1 or -1
        local OrderedSlots   = {}
        for n in pairs(PD3Inventory.InventorySlots) do table.insert(OrderedSlots, n) end
        table.sort(OrderedSlots)
  
for _, slot in pairs(PD3Inventory.InventorySlots) do if slot.Mesh then SetMeshVisibility({ slot.Mesh }, slot.isVisible ~= false) end end

        for _, name in ipairs(OrderedSlots) do
            local mesh = PD3Inventory.InventorySlots[name].Mesh
            if  mesh  and uevrUtils.validate_object(mesh) then    
            local isSecondary = name == "Secondary"
            lastIteration     = lastIteration + 1
            --  local lastSavedLocation = PD3UserConfig.Settings["Slots"][i] or nil

            mesh:K2_SetWorldRotation(
                kismet_math_library:MakeRotFromX(
                    uevrUtils.vector_3f(0, 0, -1)
                ),
                false,
                reusable_hit_result,
                false
            )

            local side = isSecondary and handedString .. "UpLeg" or oppositeHandedString .. "UpLeg"
            local loc = VRState.BaseModel:GetSocketLocation(uevrUtils.fname_from_string(side))
            local yOffset = isSecondary and 25.0 * InvertYOffset or -25.0 * InvertYOffset

            -- Static positions, Left and right, anything inbetween gets inserted from the pouch and depending on how many stuff
            if (isSecondary or name == "Pouch") then
                mesh:K2_DetachFromComponent(0)
                mesh:K2_AttachToComponent(VRState.BaseModel, uevrUtils.fname_from_string(side), 2, 2, 2, true)
                mesh:K2_SetRelativeRotation(uevrUtils.rotator(0, 90, 180), false, reusable_hit_result, false)
                mesh:K2_SetRelativeLocation(
                    uevrUtils.vector_3f(-yOffset / 2, yOffset / 2, yOffset/1.5),
                    false, reusable_hit_result, false
                )
            else
                itemsInBetween = itemsInBetween + 1
                mesh:K2_AttachToComponent(VRState.BaseModel, uevrUtils.fname_from_string(side), 2, 2, 2, true)
                mesh:K2_SetRelativeRotation(uevrUtils.rotator(0, 0, 0), false, reusable_hit_result, false)
                mesh:K2_SetRelativeLocation(
                    uevrUtils.vector_3f(-yOffset / 2 * (1 - (0.5 * (itemsInBetween == 1 and itemsInBetween * 4.5 or 2))),
                        yOffset / 2, yOffset/1.5),
                    false, reusable_hit_result, false
                )
            end
          end
            -- uevrutils.setcomponentoffset instead better
        end
    end
     function initializeHolsters()
        -- Initiate physical slots

        -- Need to populare OG meshes first
        -- source throwable directly from experimental.Tools since the replicatedthrowablearray can be nil when throwables run out
        local current           = weaponsTable.Current
        local secondaryWeapon   = weaponsTable["Secondary"]
        local magMesh           = current and current.MagazineState.Model or weaponsTable["Secondary"].MagazineState.Model
        local weaponMesh        = secondaryWeapon.FakeModel
        local phoneMesh         = pawn.PrimaryTool.Mesh
        local settings = {parent = pawn,useDefaultPose = true}

        local secondarySlotMesh = PD3Inventory.InventorySlots.Secondary
        local meshSources       = {
            ["Secondary"] = secondaryWeapon.FakeModel,
            ["Throwable"] = ExperimentalModule.Tools["Throwable"].Model,
            ["Pouch"]     = magMesh,
            ["Phone"]     = phoneMesh,
        }
        for i, v in pairs(PD3Inventory.InventorySlots) do
            local meshSource = meshSources[i]
            if meshSources[i] ~= nil then
                local newMesh
                if i ~= "Throwable" then
                    newMesh = autoCreateMesh(meshSource,settings, "PoseableMesh")
                else
                    newMesh = autoCreateMesh(meshSource,settings)
                end

                PD3Inventory.InventorySlots[i].Mesh = newMesh
                PD3Inventory.InventorySlots[i].isVisible = true
                PD3Inventory.InventorySlots[i].IsRegisteredForGC = false
            end
        end

        for i,v in pairs(PD3Inventory.InventorySlots) do
           if v.Mesh and not  v.IsRegisteredForGC then  QueueForGC(v.Mesh)  end
        end

        BindMeshVisibilityToParent(secondaryWeapon.Model, { PD3Inventory.InventorySlots.Secondary.Mesh }, { reverse = true })

        ReorderSlots()
    end
return PD3Inventory