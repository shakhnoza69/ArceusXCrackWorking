--[[
    Arceus UI loadstring loader (raw GitHub -> executor)
    Repo: https://github.com/shakhnoza69/ArceusXCrackWorking
    Paste into Arceus X (or any executor with game:HttpGet / request).
]]

local BASE = "https://raw.githubusercontent.com/shakhnoza69/ArceusXCrackWorking/main"
local DIR = "ArceusUI"

local genv = typeof(getgenv) == "function" and getgenv() or _G
if genv.__ARCEUS_UI_LOADER_LOADED then
    warn("[ArceusUI Loader] Already loaded in this session. Rejoin and run again to restart.")
    return
end

-- Compatibility shims (safe on both Arceus X and other executors)
if not protectfunction then function protectfunction(f) return f end end
if not protectgui then function protectgui(...) end end
if not clonefunction then function clonefunction(f) return f end end
if not cloneref then function cloneref(...) return ... end end
if not gethwid then function gethwid() return "ArceusUI-Loader" end end
if not identifyexecutor then function identifyexecutor() return "Arceus", "5.0.0" end end
if not writefile then function writefile(...) end end
if not readfile then function readfile() return "" end end
if not syn then syn = {} end

local function httpGet(url)
    local lastErr
    local function attempt(fn)
        local ok, res = pcall(fn)
        if ok and type(res) == "string" and #res > 0 then
            if not res:find("404: Not Found", 1, true) and not res:lower():find("<!doctype html", 1, true) then
                return res
            end
            lastErr = "HTTP 404 / HTML from " .. url
        else
            lastErr = tostring(res)
        end
        return nil
    end

    local body
    body = attempt(function() return game:HttpGet(url, true) end)
        or attempt(function() return httpget(url) end)
        or attempt(function()
            local r = request({ Url = url, Method = "GET" })
            return r and r.Body
        end)
        or attempt(function()
            local r = syn.request({ Url = url, Method = "GET" })
            return r and r.Body
        end)

    if not body then
        error("[ArceusUI Loader] Failed to fetch " .. url .. " (" .. tostring(lastErr) .. ")", 0)
    end
    return body
end

local function replacePlain(s, old, replacement)
    local a, b = string.find(s, old, 1, true)
    if not a then return s, false end
    return string.sub(s, 1, a - 1) .. replacement .. string.sub(s, b + 1), true
end

local FILES = { "ArceusFramework.lua", "adapter.lua", "spdm-fs.lua", "ArceusUI.patched.lua" }
local sources = {}

for _, name in ipairs(FILES) do
    sources[name] = httpGet(BASE .. "/" .. name)
    print("[ArceusUI Loader] fetched " .. name .. " (" .. #sources[name] .. " bytes)")
end

-- Save copies into the executor workspace (used by the UI for configs/assets too)
pcall(function() if makefolder then makefolder(DIR) end end)
for _, name in ipairs(FILES) do
    pcall(function() writefile(DIR .. "/" .. name, sources[name]) end)
end

-- Redirect the UI's readfile("ArceusUI/...") calls to the in-memory sources
-- so loading works even if writefile to that folder is restricted.
genv.__ARCEUS_LOADER_FILES = sources
_G.__ARCEUS_LOADER_FILES = sources

local ui = sources["ArceusUI.patched.lua"]
for _, name in ipairs({ "adapter.lua", "ArceusFramework.lua", "spdm-fs.lua" }) do
    local oldCall = 'loadstring(readfile("' .. DIR .. '/' .. name .. '")'
    local newCall = 'loadstring(__ARCEUS_LOADER_FILES["' .. name .. '"]'
    local replaced
    ui, replaced = replacePlain(ui, oldCall, newCall)
    if not replaced then
        warn("[ArceusUI Loader] Could not patch in-memory loader for " .. name .. ", falling back to readfile")
    end
end

local chunk, compileErr = loadstring(ui, "@ArceusUI.patched.lua")
if not chunk then
    genv.__ARCEUS_UI_LOADER_LOADED = nil
    error("[ArceusUI Loader] Compile error: " .. tostring(compileErr), 0)
end

genv.__ARCEUS_UI_LOADER_LOADED = true
local ok, runErr = pcall(chunk)
if not ok then
    genv.__ARCEUS_UI_LOADER_LOADED = nil
    error("[ArceusUI Loader] Runtime error: " .. tostring(runErr), 0)
end

print("[ArceusUI Loader] Arceus UI started.")
