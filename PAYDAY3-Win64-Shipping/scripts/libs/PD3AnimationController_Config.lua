local configui = require("libs/configui")
    PD3AnimationControllerConfig = {}

    local uevrUtils = require("libs/uevr_utils")
    local animation = require('libs/animation')
    local PD3Utility = require("PD3Utility")
    local handsAnimation    = require("libs/hands_animation")
    local PD3AnimationController = require("libs/PD3AnimationController")

-- This module's idea is to make it easier for me and non-technical users to access stuff
-- Should include:
-- Dropdown view of every calibrated Animation
-- (Rotations? eh)
-- Has Calibrated
-- Option to delete calibrated animation
-- Option to Calibrate
-- Option to enable Re-calibrate every run (Devmode?)
local isInitialized

    local DefaultHandsTable = {
        ["PrimaryHand"] = {
            CurrentObjectName = "", -- in the json file, this wraps all of the table, then in lua it is unpacked to DefaultHandsTable's form
            Animations = {
                ["GripPose"] = {},
                ["ReloadPose"] = {},
                ["FirePose"] = {},
                ["OriginalPose"] = {},
            },
            ActivePose = "",
            CustomLocations = nil,
            IsPoseRecorded = false,
            IsActive = false -- ehh why do is active if activepose could be "" or OriginalPose

        },
        ["SecondaryHand"] = {
            CurrentObjectName = "",
            Animations = {
                ["GripPose"] = {},
                ["ReloadPose"] = {},
                ["FirePose"] = {},
                ["OriginalPose"] = {},
            },

            ActivePose = "",
            CustomLocations = nil,
            IsPoseRecorded = false,
            IsActive = false -- ehh why do is active if activepose could be "" or OriginalPose
        },
    }
    local DefaultConfigTable = {
        ["Obj"] = {
                 Animations = {
                ["GripPose"] = {},
                ["ReloadPose"] = {},
                ["FirePose"] = {},
                ["OriginalPose"] = {},
            },
             CustomLocations = nil,
        }
    }
 local configDefinition = {
    {
        panelLabel = "My Config",
        layout = {
            {
                widgetType = "tree_node",
                id = "obj",
                label = "Obj",
                initialOpen = true
            },

            {
                widgetType = "tree_node",
                id = "animations",
                label = "Animations"
            },


          
      
          

            {
                widgetType = "tree_pop"
            },

            {
                widgetType = "text",
                label = "CustomLocations"
            },

            {
                widgetType = "tree_pop"
            }
        }
    }
}
local defaultElement =             {
                widgetType = "text",
                label = "GripPose"
            }

    local function createDropdown(config,name)
     local anims = config.Animations
     for i,_ in pairs(anims) do
        local element = uevrUtils.deepCopyTable(defaultElement)
        element.label = i
        table.insert(configDefinition[1].layout,element)
     end
 end
    local function insertElementDropdown(config,PoseName)

    end
      local function updateElementDropdown(config,PoseName)

    end
    -- On initation  if its alrdy calibrated or on finish of calibration

        PD3AnimationControllerConfig.OnCalibrationFinished(function(config)
            -- On load, lets load it to the IMGUI, each gun gets its own  thing under a dropdown-like/table/search

createDropdown(config)
    end)
    PD3AnimationControllerConfig.OnSave(function(config,pose)
        -- On save, lets update the data
          updateElementDropdown(config,pose)
    end)


    local isdevMode =  false -- turn on to disable reading from a file, writing is unaffected but easily changeable


    return PD3AnimationControllerConfig
