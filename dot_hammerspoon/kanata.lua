local M = {}

local function launchctl(args)
    local out, ok = hs.execute("/usr/bin/sudo -n /bin/launchctl " .. args)
    if not ok then print("[kanata] launchctl " .. args .. " failed: " .. (out or "")) end
end

function M.start() launchctl("kickstart system/com.kanata") end
function M.stop() launchctl("kill TERM system/com.kanata") end

function M.init()
    -- Constraint: nothing but Hammerspoon starts kanata in active-user mode, so after a reboot kanata runs only if macOS opens Hammerspoon at login.
    hs.autoLaunch(true)
    local w = hs.caffeinate.watcher
    M.watcher = w.new(function(event)
        if event == w.sessionDidBecomeActive then
            M.start()
        elseif event == w.sessionDidResignActive or event == w.systemWillPowerOff then
            M.stop()
        end
    end):start()
    M.start()
    return M
end

return M
