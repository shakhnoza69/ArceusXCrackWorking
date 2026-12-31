--[[
    Arceus UI loadstring loader (raw GitHub -> executor)
    Repo: https://github.com/shakhnoza69/ArceusXCrackWorking
    Paste into Arceus X (or any executor with game:HttpGet / request).
 
    Authentic UI (zero visual modifications):
    - Keeps the EXACT original Arceus X v5 procedural backgrounds, panels,
      glows, icons and shaders. Animations are rendered from the ORIGINAL
      shader functions in the sources (animated, not static sprites).
    - Startup state: the UI is CLOSED (FloatingIcon), exactly like the
      original source. Tap the floating icon to open it.
    - The intro (BackgroundOverlay + StartingScreen) runs from the sources.
    - Desktop & Mobile fixes:
      * Falls back to standard Image/Asset assignment if CreateEditableImageAsync
        fails on external rbxassetid:// assets (fixes missing icons/images).
      * Guards animator Generate with pcall so a single failed sprite never
        aborts the remaining animations or UI startup.
      * Sprites are generated progressively (intro sprites first, the rest in
        the background) so the UI appears immediately on mobile.
      * Mobile sprite budget: sprite resolution and frame count are capped
        so generation does not freeze / crash low-end phones. The shaders
        themselves are untouched. See the overrides below.
      * ui.close / ui.open never yield inside protected functions, never tween
        boolean properties and pause/resume MainFrame animations safely
        (fixes the crash on close).
      * Fixes env.listfiles typo (`lisfiles`), LoadUrl nil `res.Body` crash,
        http:Request GET fallback, and DownloadFile 404/HTML validation.
      * Logs each step to ArceusUI/last_step.txt.
 
    Optional overrides before running:
        getgenv().__ARCEUS_IS_MOBILE    = true/false  -- auto-detected by default
        getgenv().__ARCEUS_MAX_RES      = 64  -- mobile: max sprite side in px (default 64, 0 = source value)
        getgenv().__ARCEUS_MAX_FRAMES   = 24  -- mobile: max frames per sprite (default 24, 0 = source value)
        getgenv().__ARCEUS_USE_RAW     = false -- true = download the original axv5/raw/* sprites (39 MB)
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
 
local okPlatform, platform = pcall(function()
    return game:GetService("UserInputService"):GetPlatform()
end)
if not okPlatform then platform = Enum.Platform.Unknown end
 
local autoMobile = platform == Enum.Platform.IOS or platform == Enum.Platform.Android
 
local IS_MOBILE
if genv.__ARCEUS_IS_MOBILE ~= nil then
    IS_MOBILE = genv.__ARCEUS_IS_MOBILE == true
else
    IS_MOBILE = autoMobile
end
 
local function optNumber(v, default)
    v = tonumber(v)
    if v == nil then return default end
    if v <= 0 then return nil end -- 0 = use the source value
    return v
end
 
local MAX_RES = optNumber(genv.__ARCEUS_MAX_RES or genv.__ARCEUS_MOBILE_MAX_RES, IS_MOBILE and 64 or nil)
local MAX_FRAMES = optNumber(genv.__ARCEUS_MAX_FRAMES or genv.__ARCEUS_MOBILE_FRAMES, IS_MOBILE and 24 or nil)
 
local USE_RAW
if genv.__ARCEUS_USE_RAW ~= nil then
    USE_RAW = genv.__ARCEUS_USE_RAW == true
else
    USE_RAW = genv.__ARCEUS_MOBILE_USE_RAW == true
end
 
genv.__ARCEUS_IS_MOBILE = IS_MOBILE
genv.__ARCEUS_MAX_RES = MAX_RES
genv.__ARCEUS_MAX_FRAMES = MAX_FRAMES
genv.__ARCEUS_USE_RAW = USE_RAW
 
-- Sprite budget applied to every animation (resolution, frame count).
-- Returns the source values untouched when no cap is set (desktop default).
local function budget(res, den)
    if typeof(res) == "Vector2" and MAX_RES then
        local m = math.max(res.X, res.Y)
        if m > MAX_RES then
            local s = MAX_RES / m
            res = Vector2.new(
                math.max(8, math.floor(res.X * s + 0.5)),
                math.max(8, math.floor(res.Y * s + 0.5))
            )
        end
    end
    if MAX_FRAMES and type(den) == "number" and den > MAX_FRAMES then
        den = MAX_FRAMES
    end
    return res, den
end
genv.__ARCEUS_BUDGET = budget
 
local function logStep(msg)
    pcall(function()
        if makefolder then pcall(makefolder, DIR) end
        writefile(DIR .. "/last_step.txt", tostring(msg))
    end)
end
genv.__ARCEUS_LOG_STEP = logStep
 
pcall(function()
    local _, name = identifyexecutor()
    local info = "[ArceusUI Loader] executor=" .. tostring(name)
        .. " platform=" .. tostring(platform)
        .. " mobile=" .. tostring(IS_MOBILE)
        .. " max_res=" .. tostring(MAX_RES)
        .. " max_frames=" .. tostring(MAX_FRAMES)
        .. " use_raw=" .. tostring(USE_RAW)
    print(info)
    logStep("start: " .. info)
end)
 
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
            local reqFn = request or http_request or (fluxus and fluxus.request)
            local r = reqFn and reqFn({ Url = url, Method = "GET" })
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
 
-- Expose the working HTTP getter to the framework/UI (mobile-safe: tries all HTTP APIs)
genv.__ARCEUS_HTTP_GET = httpGet
 
local function replacePlain(s, old, replacement)
    local a, b = string.find(s, old, 1, true)
    if not a then return s, false end
    return string.sub(s, 1, a - 1) .. replacement .. string.sub(s, b + 1), true
end
 
local function apply(src, old, new, label)
    local out, ok = replacePlain(src, old, new)
    if ok then
        print("[ArceusUI Loader] patch applied: " .. label)
        return out
    end
    warn("[ArceusUI Loader] pattern not found: " .. label)
    return src
end
 
-- ===== OLD patterns are inserted here by the build script (exact source text) =====
-- {{OLD_BLOCKS}}
 
-- ===== NEW replacements =====
 
-- Cycle-safe env copy (stock recursive has no cycle guard -> "stack overflow")
local NEW_RECURSIVE = [==[    local recursive
    local __copySeen, __copyDepth = {}, 0
    function recursive(dest: {any}, tab: SharedTable)
        env.protectfunction(dest)
        if __copySeen[tab] then return __copySeen[tab] end
        __copySeen[tab] = dest
        if __copyDepth > 64 then return dest end
        __copyDepth += 1
 
        for name, closure in pairs(tab) do
            if typeof(closure) == "table" then
                local existing = __copySeen[closure] or dest[name]
                if typeof(existing) ~= "table" then
                    existing = {}
                    env.protectfunction(existing)
                    dest[name] = existing
                end
                recursive(existing, closure)
            elseif typeof(closure) == "function" then
                dest[name] = env.GCProtectedFunction(closure)
            elseif typeof(closure) == "Instance" then
                local cloned = env.cloneref(closure)
                env.protectfunction(cloned)
                dest[name] = cloned
            else
                dest[name] = closure
            end
        end
 
        __copyDepth -= 1
        return dest
    end]==]
 
local NEW_LISTFILES_TYPO = [==[    env.listfiles = env.GCProtectedFunction(listfiles or notFound)]==]
 
local NEW_PROTECT_DECL = [==[    local protected, references, functions, protectSeen = {}, {}, {}, {}]==]
 
local NEW_DEEP = [==[    local function deepCopy(data: SharedTable)
        local seen = {}
        local function walk(t: SharedTable)
            if seen[t] then return seen[t] end
            local copy = {}
            seen[t] = copy
            for key, value in pairs(t) do
                copy[key] = typeof(value) == "table" and walk(value) or value
            end
            return copy
        end
        return walk(data)
    end
 
    local function deepForeach(x: {any}, funct: (key: any, value: any) -> ())
        local seen = {}
        local function walk(t: {any})
            if seen[t] then return end
            seen[t] = true
            for i, v in pairs(t) do
                if typeof(v) == "table" then
                    walk(v)
                else
                    funct(i, v)
                end
            end
        end
        walk(x)
    end]==]
 
local NEW_PROTECT_TABLE = [==[    function protected:ProtectTable(data: {any})
        if protectSeen[data] then return data end
        protectSeen[data] = true
        self:GCProtect(data)
    end]==]
 
local NEW_UTILS_DEEPCOPY = [==[        tables.deepCopy = LPH_NO_VIRTUALIZE(function(data: {any})
            local seen = {}
            local function walk(t: {any})
                if seen[t] then return seen[t] end
                local copy = {}
                seen[t] = copy
                for key, value in pairs(t) do
                    copy[key] = typeof(value) == "table" and walk(value) or value
                end
                return copy
            end
            return walk(data)
        end)]==]
 
local NEW_UTILS_DEEPFOREACH = [==[        tables.deepForeach = LPH_NO_VIRTUALIZE(function(x: {any}, funct: (key: any, value: any) -> ())
            local seen = {}
            local function walk(t: {any})
                if seen[t] then return end
                seen[t] = true
                for i, v in pairs(t) do
                    if typeof(v) == "table" then
                        walk(v)
                    else
                        funct(i, v)
                    end
                end
            end
            walk(x)
        end)]==]
 
-- Fallback to standard asset assignment when CreateEditableImageAsync fails on external rbxassetid:// assets
local NEW_GET_UND_ASYNC = [==[        if not assetsCache[contentId] then
            local ok, obj = pcall(function()
                return isImage and as:CreateEditableImageAsync(contentId, options)
                    or as:CreateEditableMeshAsync(contentId, options)
            end)
            if ok and obj then
                assetsCache[contentId] = Content.fromObject(obj)
            end
        end
 
        return assetsCache[contentId]]==]
 
local NEW_GET_INST_UND = [==[                            local s, callback = pcall(f, instance, v)
                            if not s or (typeof(props) ~= "function" and not instance[props[1]]) then
                                instance[i] = v
                            end
                            instance:GetPropertyChangedSignal(i):Connect(function()
                                local cid = instance[i]
                                if cid == "" or cid == v then return end
 
                                if callback and typeof(callback) == "function" then
                                    local okCb = pcall(callback, cid)
                                    if okCb then instance[i] = "" end
                                else
                                    local okF = pcall(f, instance, cid)
                                    if okF and (typeof(props) == "function" or instance[props[1]]) then
                                        instance[i] = ""
                                    end
                                end
                            end)]==]
 
-- Guard http:Request against non-table req and fallback to __ARCEUS_HTTP_GET on GET
local NEW_HTTP_REQUEST = [==[        function http:Request(url: string, method: string?, headers: {any}?, body: any?): string
            local isGet = (not method or method == "GET") and not headers and not body
            if wave.env.request then
                local succ, req = pcall(wave.env.request, {
                    Url = url,
                    Method = method or "GET",
                    Headers = headers,
                    Body = type(body) == "table" and self.json.encode(body) or body
                });
 
                if succ and type(req) == "table" and req.Success ~= false and (not req.StatusCode or (req.StatusCode >= 200 and req.StatusCode < 400)) then
                    return req
                end
                if not isGet then
                    self.OnErrorCodeRecived:Fire(type(req) == "table" and req.StatusCode or 0)
                    return false, req
                end
            end
 
            if isGet and __ARCEUS_HTTP_GET then
                local ok, resBody = pcall(__ARCEUS_HTTP_GET, url)
                if ok and type(resBody) == "string" and #resBody > 0 then
                    return { Success = true, StatusCode = 200, Body = resBody }
                end
            end
 
            return false, "Requests are not supported by the executor."
        end]==]
 
-- Framework http:Get only tries _game:HttpGet(url, true), which returns nil on some executors.
local NEW_HTTP_GET = [==[        function http:Get(url: string)
            local succ, res = pcall(function()
                return wave.protected:IsStudio() and HTTP_SERVICE:GetAsync(url) or __ARCEUS_HTTP_GET(url)
            end)
 
            return succ and res or nil
        end]==]
 
-- Clamp sprite atlas width to actual frame count so compact sprites do not waste 1024 px rows
local NEW_ANIM_COMPUTE = [==[            data.fpr = wave.utils.maths.floor(configs.md /data.resx)
            data.efc = data.fpr *wave.utils.maths.floor(configs.md /data.resy)
            data.efc = wave.utils.maths.min(data.den, data.efc)
            data.fpr = wave.utils.maths.max(1, wave.utils.maths.min(data.fpr, data.efc))
            data.ui = data.efc -1]==]
 
-- Guard binding.Generate against frameGen / WritePixelsBuffer errors, yield between frames
local NEW_ANIM_GENERATE = [==[            if type(frameGen) ~= "function" then return self end
            for idx=0, data.ui, 1 do
                if idx > 0 then task.wait() end
                local col, row = idx %data.fpr, wave.utils.maths.floor(idx /data.fpr)
                local buff = buffer.create(data.resx * data.resy *4)
 
                local function writePixel(pidx: number, r: number, g: number, b: number, a: number)
                    buffer.writeu8(buff, pidx, r); buffer.writeu8(buff, pidx +1, g); buffer.writeu8(buff, pidx +2, b); buffer.writeu8(buff, pidx +3, a)
                end
 
                local okGen, genErr = pcall(frameGen, writePixel, data.res, idx, data.efc)
                if not okGen then
                    warn("[ArceusUI Loader] frameGen error: " .. tostring(genErr))
                    return self
                end
                local okWrite, writeErr = pcall(edit.WritePixelsBuffer, edit, Vector2.new(col *data.resx, row *data.resy), data.res, buff)
                if not okWrite then
                    warn("[ArceusUI Loader] WritePixelsBuffer error: " .. tostring(writeErr))
                    return self
                end
            end]==]
 
-- Render() on a sprite that is still being generated is remembered and applied once it is loaded
local NEW_ANIM_RENDER_PENDING = [==[        function binding:Render() -- Overwrite
            if not self.Loaded then self.PendingRender = true return self end
            self.PendingRender = nil
            data.once = false]==]
 
local NEW_INIT_LUA = [==[    pcall(function() loadstring(__ARCEUS_HTTP_GET(`{endpoints.arceus_neo}/init.lua`))() end)]==]
 
local NEW_LOAD_URL = [==[        local body = type(res) == "table" and res.Body or nil
        urlAttemp:Fire(url, c, body)
        return body
    end]==]
 
local NEW_DOWNLOAD_FILE = [==[    function exploit:DownloadFile(path: string)
        local url = `{endpoints.arceus_v}{path}`
        local res = framework.utils.http:Request(url)
        local body = type(res) == "table" and res.Body or framework.utils.http:Get(url)
        if type(body) == "string" and #body > 8 and not body:find("404: Not Found", 1, true) and not body:lower():find("<!doctype html", 1, true) then
            return body
        end
        return false
    end]==]
 
local NEW_GET_INFOS = [==[    local getInfos = framework.protected:GCProtect(function()
        if not infos then
            local res = exploit:LoadUrl(`{endpoints.arceus_v}/configs.json`, 2)
            local decoded = type(res) == "string" and framework.utils.http.json.decode(res)
            infos = type(decoded) == "table" and decoded or {
                authfile = false,
                keyless = false,
                version = { android = "0.0.0", android_vng = "0.0.0", ios = "0.0.0" }
            }
        end
 
        return infos
    end)]==]
 
local NEW_PLUGINS = [==[    local plugins = framework.protected:IsStudio() and require(script.Parent.Parent:WaitForChild("Arceus Plugins"):WaitForChild("Loader")) or
        (function()
            local src = framework.utils.http:Get(`{endpoints.arceus_neo}/plugin-loader`)
            local chunk = type(src) == "string" and loadstring(src)
            if type(chunk) == "function" then
                local ok, res = pcall(chunk, framework)
                if ok and type(res) == "table" then return res end
            end
            warn("[ArceusUI Loader] plugin-loader unavailable, continuing without plugins")
            return {
                OnPluginAdded = framework.signals.newEvent(),
                OnPluginAtached = framework.signals.newEvent(),
                OnPluginDetached = framework.signals.newEvent(),
                OnPluginLoaded = framework.signals.newEvent(),
                Load = function() end,
                Add = function() end,
                GetSaved = function() return {} end,
            }
        end)()]==]
 
-- AddAnimation: sprites are always rendered from the ORIGINAL shader functions.
-- The sprite budget (__ARCEUS_BUDGET) only caps resolution / frame count on mobile.
local NEW_ADD_ANIMATION = [==[local function arceusAnimBudget(res, den)
    local g = typeof(getgenv) == "function" and getgenv() or _G
    if type(g.__ARCEUS_BUDGET) == "function" then
        local ok, r, d = pcall(g.__ARCEUS_BUDGET, res, den)
        if ok and typeof(r) == "Vector2" then return r, d end
    end
    return res, den
end
 
function utils:AddAnimation(id: string, options: {any}, frameGen: (idx: number, frames: number) -> buffer, priority: number, ...: any)
    local fw = utils.framework
    local g = typeof(getgenv) == "function" and getgenv() or _G
    local useRaw = g.__ARCEUS_USE_RAW == true
    local quality = fw.settings:GetDefaultSetting("Anim_Quality")
    local res = options.Resolution
    local raws = fw.storage:GetDirectory("raw")
    local content = options.raw
 
    options.Resolution = res or self:GetAnimationResolution(quality)
    options.Density = options.Density or self:GetAnimationDensity(quality, options.Duration)
    options.Resolution, options.Density = arceusAnimBudget(options.Resolution, options.Density)
 
    if useRaw then
        if not content and raws and not raws:IsFile(id) and not fw.protected:IsStudio() then
            if g.__ARCEUS_LOG_STEP then g.__ARCEUS_LOG_STEP("download: " .. tostring(id)) end
            local ok, downloaded = pcall(fw.dependencies.exploit.DownloadFile, fw.dependencies.exploit, `/raw/{id}`)
            if ok and type(downloaded) == "string" then
                pcall(raws.WriteFile, raws, id, downloaded)
                content = downloaded
            end
        end
        if not content and raws and raws:IsFile(id) then
            local ok, saved = pcall(raws.ReadFile, raws, id)
            if ok and type(saved) == "string" then content = saved end
        end
    else
        content = "" -- always regenerate from the source shader
    end
 
    if g.__ARCEUS_LOG_STEP then g.__ARCEUS_LOG_STEP("fromRaw: " .. tostring(id)) end
    local anim = fw.animator.fromRaw(id, options, content or "", frameGen)
    anim.RenderOnLoad = options.RenderOnLoad
    anim.Duration = options.Duration
    anim.FixedResolution = res
 
    for _, tag in ipairs(options.Tags or {}) do
        utils.animsTags[tag] = utils.animsTags[tag] or {}
        fw.utils.tables.insert(utils.animsTags[tag], anim)
    end
 
    function anim:Save()
        if not useRaw or not anim.Loaded or not raws then return end
        local ok, raw = pcall(anim.GetRaw, anim)
        if ok and raw then pcall(raws.WriteFile, raws, id, raw) end
    end
 
    fw.utils.tables.insert(utils.anims, anim)
    return anim
end]==]
 
-- LoadAnimations: intro sprites first (synchronously), everything else in the
-- background so the UI is usable immediately. A failed sprite never aborts the rest.
local NEW_LOAD_ANIMS = [==[function this:LoadAnimations()
    local g = typeof(getgenv) == "function" and getgenv() or _G
    local log = g.__ARCEUS_LOG_STEP
 
    local order = { StartingScreen = 0, BackgroundOverlay = 1 }
    local mainTag = {}
    for _, anim in ipairs(utils:GetAnimationByTag("MainFrame") or {}) do mainTag[anim] = true end
 
    local list = {}
    for _, anim in ipairs(utils.anims) do list[#list + 1] = anim end
    table.sort(list, function(a, b)
        return (order[tostring(a.id)] or 10) < (order[tostring(b.id)] or 10)
    end)
 
    local function render(anim)
        if not anim.Loaded then return end
        if not (anim.RenderOnLoad or anim.PendingRender) then return end
        local st = g.__ARCEUS_UI_STATE
        if mainTag[anim] and st and st.open == false then return end -- hidden while the UI is closed
        anim.PendingRender = nil
        pcall(anim.Render, anim)
    end
 
    local function process(anim)
        if anim.Loaded then render(anim) return end
        if anim.__busy then return end
        anim.__busy = true
        if log then log("generate_start: " .. tostring(anim.id)) end
        local ok, err = pcall(anim.Generate, anim)
        anim.__busy = nil
        if not ok then
            warn("[ArceusUI Loader] Generate failed for " .. tostring(anim.id) .. ": " .. tostring(err))
        end
        if log then log("generate_done: " .. tostring(anim.id) .. " loaded=" .. tostring(anim.Loaded)) end
        render(anim)
    end
 
    local urgent = math.min(2, #list)
    for i = 1, urgent do
        process(list[i])
        task.wait()
    end
    utils.animsInitialized = true
    if log then log("load_anims_intro_done") end
 
    if #list > urgent then
        task.spawn(function()
            for i = urgent + 1, #list do
                local ok, err = pcall(process, list[i])
                if not ok then warn("[ArceusUI Loader] animation step error: " .. tostring(err)) end
                task.wait(0.1)
            end
            if log then log("load_anims_done") end
        end)
    end
end]==]
 
-- Anim_Quality setting handler: regenerate safely with the same sprite budget
local NEW_ANIM_QUALITY_HANDLER = [==[framework.settings:GetSettingChangedSignal("Anim_Quality"):Connect(framework.protected:GCProtect(LPH_NO_VIRTUALIZE(function(value: string)
        if not utils.animsInitialized then return end
        local g = typeof(getgenv) == "function" and getgenv() or _G
        for _, anim in ipairs(utils.anims) do
            if not anim.__busy then
                local res = anim.FixedResolution or utils:GetAnimationResolution(value)
                local den = utils:GetAnimationDensity(value, anim.Duration)
                if type(g.__ARCEUS_BUDGET) == "function" then
                    local okB, r, d = pcall(g.__ARCEUS_BUDGET, res, den)
                    if okB and typeof(r) == "Vector2" then res, den = r, d end
                end
                anim.__busy = true
                pcall(anim.Generate, anim, res, den)
                anim.__busy = nil
            end
            if anim.Loaded and anim.RenderOnLoad then pcall(anim.Render, anim) end
            task.wait(0.05)
        end
    end))]==]
 
-- ui.close / ui.open: no yields inside protected functions, no tweening of
-- boolean properties, MainFrame animations paused / resumed with pcall.
local NEW_CLOSE_OPEN = [==[        local open = true
        local lastPos, lastSize
        local busy = false
        local state = { open = true }
        do
            local g = typeof(getgenv) == "function" and getgenv() or _G
            g.__ARCEUS_UI_STATE = state
        end
 
        local function safeTween(obj, info, props, onDone)
            if not obj or not obj.instance then
                if onDone then task.defer(onDone) end
                return
            end
            props.Visible = nil -- boolean properties are set directly, never tweened
            local duration = (typeof(info) == "TweenInfo" and info.Time) or 0.5
            local tween
            if next(props) then
                local ok, result = pcall(obj.Tween, obj, info, props)
                if ok then tween = result end
            end
            if not onDone then return end
 
            local done = false
            local function finish()
                if done then return end
                done = true
                pcall(onDone)
            end
            if tween then
                pcall(function()
                    local conn
                    conn = tween.Completed:Connect(function()
                        if conn then pcall(conn.Disconnect, conn) end
                        finish()
                    end)
                end)
            end
            task.delay(duration + 0.1, finish) -- fallback if Completed never fires
        end
 
        local function mainFrameAnims(mode)
            for _, anim in ipairs(utils:GetAnimationByTag("MainFrame") or {}) do
                anim.PendingRender = nil
                if mode == "pause" then pcall(anim.Pause, anim) else pcall(anim.Render, anim) end
            end
        end
 
        ui.close = framework.protected:GCProtect(LPH_JIT_MAX(function()
            if busy or not open then return end
            if utils:ClosePopup() then return end
            busy, open = true, false
            state.open = false
 
            local main, ficon = ui:Get("MainFrame"), ui:Get("FloatingIcon")
            if not main or not main.instance then
                busy, open = false, true
                state.open = true
                return
            end
 
            lastPos = main.instance.Position
            if ficon and ficon.instance then lastSize = ficon.instance.Size end
 
            pcall(utils.AnimateCascade, utils, ui:Get("CloseButton").instance, {
                AnimateSelf = true,
                ScaleCascade = true,
                ScaleDirection = "In",
                SkipTransparency = true
            })
 
            mainFrameAnims("pause")
 
            safeTween(main, tweens.windows, {
                Size = UDim2.fromScale(0, 0)
            })
            safeTween(main, tweens.slow_default, {
                Position = UDim2.fromScale(.5, 1),
                GroupTransparency = 1
            }, function()
                if not open and main.instance then main.instance.Visible = false end
            end)
 
            if ficon and ficon.instance then
                ficon.instance.Visible = true
                safeTween(ficon, tweens.windows, {
                    ImageTransparency = 0,
                    Size = lastSize
                }, function()
                    pcall(utils.AnimateCascade, utils, ficon, {
                        AnimateSelf = true,
                        SkipTransparency = true,
                        ScaleCascade = true,
                        ScaleDirection = "Out"
                    })
                    busy = false
                end)
            else
                busy = false
            end
        end))
 
        ui.open = framework.protected:GCProtect(LPH_JIT_MAX(function()
            if busy or open then return end
            busy, open = true, true
            state.open = true
 
            local main, ficon = ui:Get("MainFrame"), ui:Get("FloatingIcon")
            if not main or not main.instance then
                busy, open = false, false
                state.open = false
                return
            end
            lastPos = lastPos or UDim2.fromScale(.5, .5)
 
            if ficon and ficon.instance then
                pcall(utils.AnimateCascade, utils, ficon.instance, { SkipTransparency = true })
                lastSize = ficon.instance.Size
                safeTween(ficon, tweens.windows, {
                    Size = UDim2.fromScale(0, 0),
                    ImageTransparency = 1
                }, function()
                    if open and ficon.instance then ficon.instance.Visible = false end
                end)
            end
 
            main.instance.Visible = true
            safeTween(main, tweens.windows, {
                Size = ui.currentSize()
            })
 
            pcall(utils.AnimateCascade, utils, utils.currentPage, {
                EnterTweenInfo = TweenInfo.new(.15, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
                TweenInfo = TweenInfo.new(.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
                ExcludeNames = { "BarFilter", "GridFilter", "CloudBestScriptsBar", "BestScriptsBar", "AIPlayerBackgroundOverlay", "Slider_Gravity_Bar", "Slider_Jump_Bar", "Slider_Speed_Bar" },
                SkipTransparency = true,
                ScaleDirection = "In",
                DelayBetween = .005,
                ScaleCascade = true,
                Limit = nil
            })
 
            mainFrameAnims("render")
 
            safeTween(main, tweens.slow_default, {
                GroupTransparency = 0,
                Position = lastPos
            }, function()
                busy = false
            end)
        end))]==]
 
local FILES = { "ArceusFramework.lua", "adapter.lua", "spdm-fs.lua", "ArceusUI.patched.lua" }
local sources = {}
 
for _, name in ipairs(FILES) do
    logStep("fetch: " .. name)
    sources[name] = httpGet(BASE .. "/" .. name)
    print("[ArceusUI Loader] fetched " .. name .. " (" .. #sources[name] .. " bytes)")
end
 
local fw = sources["ArceusFramework.lua"]
local ui = sources["ArceusUI.patched.lua"]
 
-- Framework: cycle guards + asset fallback + HTTP safety + animation safety
fw = apply(fw, OLD_RECURSIVE, NEW_RECURSIVE, "env copy guard")
fw = apply(fw, OLD_LISTFILES_TYPO, NEW_LISTFILES_TYPO, "fix env.listfiles typo")
fw = apply(fw, OLD_PROTECT_DECL, NEW_PROTECT_DECL, "protectSeen upvalue")
fw = apply(fw, OLD_DEEP, NEW_DEEP, "cycle-safe deepCopy/deepForeach")
fw = apply(fw, OLD_PROTECT_TABLE, NEW_PROTECT_TABLE, "cycle-safe ProtectTable")
fw = apply(fw, OLD_UTILS_DEEPCOPY, NEW_UTILS_DEEPCOPY, "cycle-safe utils.deepCopy")
fw = apply(fw, OLD_UTILS_DEEPFOREACH, NEW_UTILS_DEEPFOREACH, "cycle-safe utils.deepForeach")
fw = apply(fw, OLD_GET_UND_ASYNC, NEW_GET_UND_ASYNC, "pcall GetUndetectedContent async")
fw = apply(fw, OLD_GET_INST_UND, NEW_GET_INST_UND, "fallback image when EditableImageAsync fails")
fw = apply(fw, OLD_HTTP_REQUEST, NEW_HTTP_REQUEST, "safe http:Request with GET fallback")
fw = apply(fw, OLD_HTTP_GET, NEW_HTTP_GET, "multi-method http:Get")
fw = apply(fw, OLD_ANIM_COMPUTE, NEW_ANIM_COMPUTE, "compact sprite atlas width")
fw = apply(fw, OLD_ANIM_GENERATE, NEW_ANIM_GENERATE, "safe animator Generate + yield")
fw = apply(fw, OLD_ANIM_RENDER_PENDING, NEW_ANIM_RENDER_PENDING, "deferred Render for sprites still generating")
 
-- UI: HTTP safety + original-shader animations + safe close/open
ui = apply(ui, OLD_INIT_LUA, NEW_INIT_LUA, "multi-method init.lua fetch")
ui = apply(ui, OLD_LOAD_URL, NEW_LOAD_URL, "safe LoadUrl nil res.Body")
ui = apply(ui, OLD_DOWNLOAD_FILE, NEW_DOWNLOAD_FILE, "safe DownloadFile with 404 check")
ui = apply(ui, OLD_GET_INFOS, NEW_GET_INFOS, "bounded configs.json retry")
ui = apply(ui, OLD_PLUGINS, NEW_PLUGINS, "guarded plugin-loader")
ui = apply(ui, OLD_ADD_ANIMATION, NEW_ADD_ANIMATION, "original shaders with sprite budget")
ui = apply(ui, OLD_LOAD_ANIMS, NEW_LOAD_ANIMS, "progressive LoadAnimations with pcall & log")
ui = apply(ui, OLD_ANIM_QUALITY_HANDLER, NEW_ANIM_QUALITY_HANDLER, "safe Anim_Quality handler")
ui = apply(ui, OLD_CLOSE_OPEN, NEW_CLOSE_OPEN, "crash-safe ui.close / ui.open (UI starts closed)")
 
sources["ArceusFramework.lua"] = fw
sources["ArceusUI.patched.lua"] = ui
 
-- Save copies into the executor workspace (used by the UI for configs/assets too)
pcall(function() if makefolder then makefolder(DIR) end end)
for _, name in ipairs(FILES) do
    pcall(function() writefile(DIR .. "/" .. name, sources[name]) end)
end
 
-- Redirect the UI's readfile("ArceusUI/...") calls to the in-memory sources
-- so loading works even if writefile to that folder is restricted.
genv.__ARCEUS_LOADER_FILES = sources
 
for _, name in ipairs({ "adapter.lua", "ArceusFramework.lua", "spdm-fs.lua" }) do
    local oldCall = 'loadstring(readfile("' .. DIR .. '/' .. name .. '")'
    local newCall = 'loadstring(__ARCEUS_LOADER_FILES["' .. name .. '"]'
    local replaced
    ui, replaced = replacePlain(ui, oldCall, newCall)
    if not replaced then
        warn("[ArceusUI Loader] Could not patch in-memory loader for " .. name .. ", falling back to readfile")
    end
end
 
logStep("compile_ui")
local chunk, compileErr = loadstring(ui, "@ArceusUI.patched.lua")
if not chunk then
    logStep("compile_error: " .. tostring(compileErr))
    error("[ArceusUI Loader] Compile error: " .. tostring(compileErr), 0)
end
 
genv.__ARCEUS_UI_LOADER_LOADED = true
logStep("run_ui")
local ok, runErr = pcall(chunk)
if not ok then
    genv.__ARCEUS_UI_LOADER_LOADED = nil
    logStep("runtime_error: " .. tostring(runErr))
    error("[ArceusUI Loader] Runtime error: " .. tostring(runErr), 0)
end
 
logStep("started")
print("[ArceusUI Loader] Arceus UI started")
