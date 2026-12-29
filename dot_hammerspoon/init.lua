require("hs.ipc")

-- Constraint: hotkeys replaces Hammerspoon's hs.hotkey.bind to count presses, and only hotkeys bound after this line go through it.
require("hotkeys")

local reload_timer = nil
hs.pathwatcher.new(hs.configdir, function(files)
    for _, file in ipairs(files) do
        if file:match("%.lua$") then
            if reload_timer then reload_timer:stop() end
            reload_timer = hs.timer.doAfter(1, hs.reload)
            return
        end
    end
end):start()

require("wm")

if require("kanata_mode") == "active-user" then require("kanata").init() end

local audio = require("audio")

local hyper = { "cmd", "ctrl", "alt", "shift" }
local meh = { "ctrl", "alt", "shift" }

local function bindMulti(modifierSets, key, handler)
  for _, mods in ipairs(modifierSets) do
    hs.hotkey.bind(mods, key, handler)
  end
end

local audioMods = { { "cmd" }, meh }

bindMulti(audioMods, "f6", audio.deviceChooser)
bindMulti(audioMods, "f7", audio.prev)
bindMulti(audioMods, "f8", audio.play)
bindMulti(audioMods, "f9", audio.next)
bindMulti(audioMods, "f10", audio.toggleMode)
bindMulti(audioMods, "f11", audio.volumeDown)
bindMulti(audioMods, "f12", audio.volumeUp)

local utils = require("utils")

hs.hotkey.bind(hyper, "1", utils.newTerminal)
hs.hotkey.bind(hyper, "2", audio.like)
hs.hotkey.bind(hyper, "3", audio.search)
