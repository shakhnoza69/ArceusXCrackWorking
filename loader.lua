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
      * Shared values are written to BOTH getgenv() and _G (some mobile
        executors keep them apart).
      * Every startup step runs inside pcall, so one failing step (missing
        executor function, network error, ...) never aborts the whole UI.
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
        boolean properties and pause/resume MainFrame animations safely.
      * Fixes env.listfiles typo (`lisfiles`), LoadUrl nil `res.Body` crash,
        http:Request GET fallback, and DownloadFile 404/HTML validation.
      * Filesystem safety net: executors that whitelist writefile extensions
        (error `196: disallowed file extension`) refuse the UI's .ax configs,
        extension-less raw sprites and cache files. Every FS function tries
        the real executor one first, then falls back to an in-memory file
        table (isfile/readfile/listfiles stay consistent), so a refused
        write can never abort the UI.
      * Logs: ArceusUI/last_step.txt (current step) and ArceusUI/log.txt
        (warnings, HTTP failures, close/open steps).

    Optional overrides before running:
        getgenv().__ARCEUS_IS_MOBILE    = true/false  -- auto-detected by default
        getgenv().__ARCEUS_MAX_RES      = 64  -- mobile: max sprite side in px (default 64, 0 = source value)
        getgenv().__ARCEUS_MAX_FRAMES   = 24  -- mobile: max frames per sprite (default 24, 0 = source value)
        getgenv().__ARCEUS_USE_RAW     = false -- true = download the original axv5/raw/* sprites (39 MB)
]]

local BASE = "https://raw.githubusercontent.com/shakhnoza69/ArceusXCrackWorking/main"
local DIR = "ArceusUI"
local LOG_FILE = DIR .. "/log.txt"

local genv = typeof(getgenv) == "function" and getgenv() or _G
local G = _G or genv
if genv.__ARCEUS_UI_LOADER_LOADED or G.__ARCEUS_UI_LOADER_LOADED then
    warn("[ArceusUI Loader] Already loaded in this session. Rejoin and run again to restart.")
    return
end

-- ===== Filesystem safety net ==============================================
-- Some executors (mobile builds, Lynx, ...) whitelist the file extensions
-- writefile may create and throw e.g. `196: disallowed file extension`.
-- The UI stores its configs as .ax files (.settings.ax / .license.ax /
-- .plugins.ax / .version.ax / .cloudscripts.ax), writes extension-less raw
-- sprites and cache assets, and the framework auto-saves settings on every
-- change - a single refused write aborts the whole UI startup.
-- Every FS function below calls the REAL executor function first (pcall) and
-- silently falls back to an in-memory file table when the executor refuses.
-- isfile / isfolder / readfile / listfiles stay consistent with the writes of
-- the current session, so the UI keeps working end to end.
-- Installed BEFORE the UI chunk runs: the adapter, the framework
-- (wave.env.*) and the UI all capture these safe versions.
do
    local realWrite, realRead = writefile, readfile
    local realIsFile, realIsFolder = isfile, isfolder
    local realMakeFolder, realAppend = makefolder, appendfile
    local realDelFile, realDelFolder, realListFiles = delfile, delfolder, listfiles

    local memFiles, memFolders = {}, {}

    local function pathOf(p)
        return type(p) == "string" and p or tostring(p)
    end

    -- remember every parent folder of an in-memory file (for isfolder)
    local function rememberDirs(path)
        local dir = string.match(path, "^(.+)/[^/]+$")
        while dir do
            memFolders[dir] = true
            dir = string.match(dir, "^(.+)/[^/]+$")
        end
    end

    local function safeWriteFile(path, content)
        path = pathOf(path)
        if type(realWrite) == "function" then
            local ok = pcall(realWrite, path, content)
            if ok then return end
        end
        memFiles[path] = content == nil and "" or tostring(content)
        rememberDirs(path)
    end

    local function safeReadFile(path)
        path = pathOf(path)
        if memFiles[path] ~= nil then return memFiles[path] end
        if type(realRead) ~= "function" then return "" end
        return realRead(path) -- stock behaviour kept (missing files still error)
    end

    local function safeIsFile(path)
        path = pathOf(path)
        if memFiles[path] ~= nil then return true end
        if type(realIsFile) ~= "function" then return false end
        local ok, res = pcall(realIsFile, path)
        return ok and res == true
    end

    local function safeIsFolder(path)
        path = pathOf(path)
        if memFolders[path] then return true end
        if type(realIsFolder) ~= "function" then return false end
        local ok, res = pcall(realIsFolder, path)
        return ok and res == true
    end

    local function safeMakeFolder(path)
        path = pathOf(path)
        memFolders[path] = true
        rememberDirs(path)
        if type(realMakeFolder) == "function" then pcall(realMakeFolder, path) end
    end

    local function safeAppendFile(path, content)
        path = pathOf(path)
        local extra = content == nil and "" or tostring(content)
        if memFiles[path] ~= nil then
            memFiles[path] = memFiles[path] .. extra
            return
        end
        if type(realAppend) == "function" then
            local ok = pcall(realAppend, path, content)
            if ok then return end
        end
        local current = ""
        if type(realRead) == "function" then
            local ok, res = pcall(realRead, path)
            if ok and type(res) == "string" then current = res end
        end
        safeWriteFile(path, current .. extra)
    end

    local function safeDelFile(path)
        path = pathOf(path)
        memFiles[path] = nil
        if type(realDelFile) == "function" then pcall(realDelFile, path) end
    end

    local function safeDelFolder(path)
        path = pathOf(path)
        memFolders[path] = nil
        local prefix = path .. "/"
        for k in pairs(memFiles) do
            if string.sub(k, 1, #prefix) == prefix then memFiles[k] = nil end
        end
        if type(realDelFolder) == "function" then pcall(realDelFolder, path) end
    end

    local function safeListFiles(path)
        path = pathOf(path)
        local out, seen = {}, {}
        if type(realListFiles) == "function" then
            local ok, res = pcall(realListFiles, path)
            if ok and type(res) == "table" then
                for _, f in ipairs(res) do
                    out[#out + 1] = f
                    seen[pathOf(f)] = true
                end
            end
        end
        local prefix = path .. "/"
        for k in pairs(memFiles) do
            if not seen[k] and string.sub(k, 1, #prefix) == prefix then
                out[#out + 1] = k
            end
        end
        return out
    end

    local function install(name, fn)
        pcall(function() genv[name] = fn end)
        if G ~= genv then pcall(function() G[name] = fn end) end
    end

    writefile = safeWriteFile
    readfile = safeReadFile
    isfile = safeIsFile
    isfolder = safeIsFolder
    makefolder = safeMakeFolder
    appendfile = safeAppendFile
    delfile = safeDelFile
    delfolder = safeDelFolder
    listfiles = safeListFiles
    install("writefile", safeWriteFile)
    install("readfile", safeReadFile)
    install("isfile", safeIsFile)
    install("isfolder", safeIsFolder)
    install("makefolder", safeMakeFolder)
    install("appendfile", safeAppendFile)
    install("delfile", safeDelFile)
    install("delfolder", safeDelFolder)
    install("listfiles", safeListFiles)
end
-- ===== end filesystem safety net =====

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

-- Publish a value to both environment tables the UI may read from.
local function publish(key, value)
    genv[key] = value
    if G ~= genv then pcall(function() G[key] = value end) end
end

local okPlatform, platform = pcall(function()
    return game:GetService("UserInputService"):GetPlatform()
end)
if not okPlatform then platform = Enum.Platform.Unknown end

local autoMobile = platform == Enum.Platform.IOS or platform == Enum.Platform.Android
if not autoMobile then
    pcall(function()
        local uis = game:GetService("UserInputService")
        if uis.TouchEnabled and not uis.KeyboardEnabled then autoMobile = true end
    end)
end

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

publish("__ARCEUS_LOADER", true)
publish("__ARCEUS_IS_MOBILE", IS_MOBILE)
publish("__ARCEUS_MAX_RES", MAX_RES)
publish("__ARCEUS_MAX_FRAMES", MAX_FRAMES)
publish("__ARCEUS_USE_RAW", USE_RAW)
publish("__ARCEUS_HTTP_GET_FIRST", IS_MOBILE) -- mobile: plain HttpGet before request() for GET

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
publish("__ARCEUS_BUDGET", budget)

local logBuf = {}
local function logLine(msg)
    msg = tostring(msg)
    pcall(function()
        if makefolder then pcall(makefolder, DIR) end
        table.insert(logBuf, os.date("%H:%M:%S ") .. msg:sub(1, 300))
        while #logBuf > 80 do table.remove(logBuf, 1) end
        writefile(LOG_FILE, table.concat(logBuf, "\n"))
    end)
end
publish("__ARCEUS_LOG", logLine)

local function logStep(msg)
    logLine(msg)
    pcall(function()
        if makefolder then pcall(makefolder, DIR) end
        writefile(DIR .. "/last_step.txt", tostring(msg))
    end)
end
publish("__ARCEUS_LOG_STEP", logStep)

-- Mirror warn() into the log file so errors are readable without a console
do
    local origWarn = warn
    warn = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
        logLine("warn: " .. table.concat(parts, " "))
        if origWarn then return origWarn(...) end
    end
end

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
        logLine("http failed: " .. url .. " (" .. tostring(lastErr) .. ")")
        error("[ArceusUI Loader] Failed to fetch " .. url .. " (" .. tostring(lastErr) .. ")", 0)
    end
    return body
end

-- Expose the working HTTP getter to the framework/UI (mobile-safe: tries all HTTP APIs)
publish("__ARCEUS_HTTP_GET", httpGet)

local function replacePlain(s, old, replacement)
    local a, b = string.find(s, old, 1, true)
    if not a then return s, false end
    return string.sub(s, 1, a - 1) .. replacement .. string.sub(s, b + 1), true
end

local function apply(src, old, new, label, required)
    if type(old) ~= "string" or type(new) ~= "string" then
        error("[ArceusUI Loader] Build error: missing patch text for " .. label, 0)
    end
    local out, ok = replacePlain(src, old, new)
    if ok then
        print("[ArceusUI Loader] patch applied: " .. label)
        return out
    end
    local msg = "[ArceusUI Loader] pattern not found: " .. label .. " (the upstream source changed)"
    if required then
        logLine(msg)
        error(msg, 0)
    end
    warn(msg)
    return out
end

-- ===== OLD patterns are inserted here by the build script (exact source text) =====
local OLD_RECURSIVE = [==[	local function recursive(dest: {any}, tab: SharedTable)
		env.protectfunction(dest)
		
		for name, closure in pairs(tab) do
			if typeof(closure) == "table" then
				if not dest[name] then
					local tbl = {}
					env.protectfunction(tbl)
					dest[name] = tbl
				end

				recursive(dest[name], closure)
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
		
		return dest
	end]==]

local OLD_LISTFILES_TYPO = [==[	env.listfiles = env.GCProtectedFunction(lisfiles or notFound)]==]

local OLD_PROTECT_DECL = [==[	local protected, references, functions = {}, {}, {}]==]

local OLD_DEEP = [==[	local function deepCopy(data: SharedTable)
		local copy = {}
		for key, value in pairs(data) do
			copy[key] = typeof(value) == "table" and deepCopy(value) or value
		end

		return copy
	end
	
	local function deepForeach(x: {any}, funct: (key: any, value: any) -> ())
		for i, v in pairs(x) do
			if typeof(v) == "table" then
				deepForeach(v, funct)
			else
				funct(i, v)
			end
		end
	end]==]

local OLD_PROTECT_TABLE = [==[function protected:ProtectTable(data: {any})
		self:GCProtect(data)]==]

local OLD_UTILS_DEEPCOPY = [==[		tables.deepCopy = LPH_NO_VIRTUALIZE(function(data: {any})
			local copy = {}

			for key, value in pairs(data) do
				copy[key] = typeof(value) == "table" and tables.deepCopy(value) or value
			end

			return copy
		end)]==]

local OLD_UTILS_DEEPFOREACH = [==[		tables.deepForeach = LPH_NO_VIRTUALIZE(function(x: {any}, funct: (key: any, value: any) -> ())
			for i, v in pairs(x) do
				if typeof(v) == "table" then
					tables.deepForeach(v, funct)
				else
					funct(i, v)
				end
			end
		end)]==]

local OLD_GET_UND_ASYNC = [==[		assetsCache[contentId] = assetsCache[contentId] or
			(isImage and Content.fromObject(as:CreateEditableImageAsync(contentId, options))
				or Content.fromObject(as:CreateEditableMeshAsync(contentId, options)))

		return assetsCache[contentId] or Content.none]==]

local OLD_GET_INST_UND = [==[							local s, callback = pcall(f, instance, v)					
							instance:GetPropertyChangedSignal(i):Connect(function()
								local cid = instance[i]
								if cid == "" then return end
									
								instance[i] = ""
								if callback and typeof(callback) == "function" then
									pcall(callback, cid)
								else
									pcall(f, instance, cid)
								end
							end)]==]

local OLD_HTTP_REQUEST = [==[		function http:Request(url: string, method: string?, headers: {any}?, body: any?): string
			if not wave.env.request then
				return false, "Requests are not supported by the executor."
			end

			local succ, req = pcall(wave.env.request, {
				Url = url,
				Method = method or "GET",
				Headers = headers,
				Body = type(body) == "table" and self.json.encode(body) or body
			});

			if req == 404 then return false, {} end
			if succ == false or req.Success == false then
				self.OnErrorCodeRecived:Fire(req.StatusCode)
				return false, req;
			end

			return req;
		end]==]

local OLD_HTTP_GET = [==[		function http:Get(url: string)
			local succ, res = pcall(function()
				return wave.protected:IsStudio() and HTTP_SERVICE:GetAsync(url) or _game:HttpGet(url, true)
			end)
			
			return succ and res or nil
		end]==]

local OLD_ANIM_COMPUTE = [==[			data.fpr = wave.utils.maths.floor(configs.md /data.resx)
			data.efc = data.fpr *wave.utils.maths.floor(configs.md /data.resy)
			data.efc = wave.utils.maths.min(data.den, data.efc)
			data.ui = data.efc -1]==]

local OLD_ANIM_GENERATE = [==[			for idx=0, data.ui, 1 do
				local col, row = idx %data.fpr, wave.utils.maths.floor(idx /data.fpr)
				local buff = buffer.create(data.resx * data.resy *4)

				local function writePixel(idx: number, r: number, g: number, b: number, a: number)
					buffer.writeu8(buff, idx, r); buffer.writeu8(buff, idx +1, g); buffer.writeu8(buff, idx +2, b); buffer.writeu8(buff, idx +3, a)
				end

				frameGen(writePixel, data.res, idx, data.efc)
				edit:WritePixelsBuffer(Vector2.new(col *data.resx, row *data.resy), data.res, buff)
			end]==]

local OLD_ANIM_RENDER_PENDING = [==[		function binding:Render() -- Overwrite
			if not self.Loaded then return self end
			data.once = false]==]

local OLD_INIT_LUA = [==[	pcall(function() loadstring(game:HttpGet(`{endpoints.arceus_neo}/init.lua`))() end)]==]

local OLD_LOAD_URL = [==[		urlAttemp:Fire(url, c, res.Body)
		return res.Body
	end]==]

local OLD_DOWNLOAD_FILE = [==[	function exploit:DownloadFile(path: string)
		local res = framework.utils.http:Request(`{endpoints.arceus_v}{path}`)
		return res and res.Body or false
	end]==]

local OLD_GET_INFOS = [==[	local getInfos = framework.protected:GCProtect(function()
		if not infos then
			local res = exploit:LoadUrl(`{endpoints.arceus_v}/configs.json`, 0)
			infos = framework.utils.http.json.decode(res)
		end
		
		return infos
	end]==]

local OLD_PLUGINS = [==[	local plugins = framework.protected:IsStudio() and require(script.Parent.Parent:WaitForChild("Arceus Plugins"):WaitForChild("Loader")) or
		loadstring(framework.utils.http:Get(`{endpoints.arceus_neo}/plugin-loader`))(framework)]==]

local OLD_ADD_ANIMATION = [==[function utils:AddAnimation(id: string, options: {any}, frameGen: (idx: number, frames: number) -> buffer, priority: number, ...: any)
	local quality = utils.framework.settings:GetDefaultSetting("Anim_Quality")
	local res = options.Resolution

	options.Resolution = res or self:GetAnimationResolution(quality)
	options.Density = options.Density or self:GetAnimationDensity(quality, options.Duration)

	local raws = utils.framework.storage:GetDirectory("raw")
	local content = options.raw

	if not content and not raws:IsFile(id) and not utils.framework.protected:IsStudio() then
		local res = utils.framework.dependencies.exploit:DownloadFile(`/raw/{id}`)
		if res then raws:WriteFile(id, res)
			content = res
		end
	end

	local anim = utils.framework.animator.fromRaw(id, options, content or raws:ReadFile(id), frameGen)
	anim.RenderOnLoad = options.RenderOnLoad
	anim.Duration = options.Duration
	anim.FixedResolution = res

	for _, tag in ipairs(options.Tags or {}) do
		utils.animsTags[tag] = utils.animsTags[tag] or {}
		utils.framework.utils.tables.insert(utils.animsTags[tag], anim)
	end

	function anim:Save()
		if not anim.Loaded then return end
		raws:WriteFile(id, anim:GetRaw())
	end

	if utils.framework.protected:IsStudio() then
		local fps = anim:GetMaxFPS();
		(fps < 24 and utils.framework.console.warn or utils.framework.console.print
		)(`Animation '{id}' running at max: {fps} FPS`)
	end

	utils.framework.utils.tables.insert(utils.anims, anim)
	return anim
end]==]

local OLD_LOAD_ANIMS = [==[function this:LoadAnimations()
	for _, anim in ipairs(utils.anims) do
		if not anim.Loaded then
			anim:Generate()
			anim:Save()
			task.wait()
		end

		if anim.RenderOnLoad then
			anim:Render()
		end
	end
	utils.animsInitialized = true
end]==]

local OLD_ANIM_QUALITY_HANDLER = [==[	framework.settings:GetSettingChangedSignal("Anim_Quality"):Connect(framework.protected:GCProtect(LPH_NO_VIRTUALIZE(function(value: string)
		if not utils.animsInitialized then return end
		for _, anim in ipairs(utils.anims) do
			local value = anim.FixedResolution or value

			anim:Generate(utils:GetAnimationResolution(value), utils:GetAnimationDensity(value, anim.Duration))
			anim:Save()

			if anim.RenderOnLoad then anim:Render() end
		end
	end))]==]

local OLD_CLOSE_OPEN = [==[		local open = true
		local lastPos, lastSize

		ui.close = framework.protected:GCProtect(LPH_JIT_MAX(function()
			utils:AnimateCascade(ui:Get("CloseButton").instance, {
				AnimateSelf = true,
				ScaleCascade      = true,
				ScaleDirection = "In",
				SkipTransparency  = true
			})

			if not open or utils:ClosePopup() then return end
			local main, ficon = ui:Get("MainFrame"), ui:Get("FloatingIcon")

			lastPos = main.instance.Position
			main:Tween(tweens.windows, {
				Size = UDim2.fromScale(0, 0),
			})

			main:Tween(tweens.slow_default, {
				Position = UDim2.fromScale(.5, 1),
				GroupTransparency = 1,
				Visible = false
			})

			for _, anim in ipairs(utils:GetAnimationByTag("MainFrame")) do anim:Pause() end
			ficon.instance.Visible = true
			ficon:Tween(tweens.windows, {
				ImageTransparency = 0,
				Size = lastSize

			}).Completed:Wait()

			utils:AnimateCascade(ficon, {
				AnimateSelf = true,
				SkipTransparency  = true,
				ScaleCascade      = true,
				ScaleDirection    = "Out"
			})

			open = false
		end))

		ui.open = framework.protected:GCProtect(LPH_JIT_MAX(function()
			if open then return end
			local main, ficon = ui:Get("MainFrame"), ui:Get("FloatingIcon")

			utils:AnimateCascade(ficon.instance, {
				SkipTransparency  = true
			})

			lastSize = ficon.instance.Size
			ficon:Tween(tweens.windows, {
				Size = UDim2.fromScale(0, 0),
				ImageTransparency = 1,
				Visible = false
			})

			main.instance.Visible = true
			main:Tween(tweens.windows, {
				Size = ui.currentSize(),
			})

			utils:AnimateCascade(utils.currentPage, {
				EnterTweenInfo = TweenInfo.new(.15, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
				TweenInfo = TweenInfo.new(.4,  Enum.EasingStyle.Back,   Enum.EasingDirection.Out),
				ExcludeNames = { "BarFilter", "GridFilter", "CloudBestScriptsBar", "BestScriptsBar", "AIPlayerBackgroundOverlay", "Slider_Gravity_Bar", "Slider_Jump_Bar", "Slider_Speed_Bar" },
				SkipTransparency = true,
				ScaleDirection = "In",
				DelayBetween = .005,
				ScaleCascade = true,
				Limit = nil
			})

			for _, anim in ipairs(utils:GetAnimationByTag("MainFrame")) do anim:Render() end
			main:Tween(tweens.slow_default, {
				GroupTransparency = 0,
				Position = lastPos,

			}).Completed:Wait()
			open = true
		end))]==]

local OLD_MIGRATE = [==[	framework.dependencies.exploit:Migrate()]==]

local OLD_LOAD_SETTINGS = [==[	framework.settings:LoadSettings() -- Update
	tabs:GetSelection():GetData()
		.instance:Select()]==]

local OLD_SHANDLER = [==[	shandler:Start()]==]

local OLD_FPS = [==[		if fps ~= 60 then
			framework.env.setfpscap(fps or 60)
		end]==]

local OLD_VERSION = [==[		local newer = auth:GetVersion()
		framework.utils.versioning:SetVersion(ver or "0.0.0")

		if framework.utils.versioning:Compare(newer) == framework.enums.versioning.newer then]==]

local OLD_SERVERSIDE = [==[	task.spawn(serverside.Connect, serverside)]==]

local OLD_AUTOEXEC = [==[		task.spawn(recursiveAutoexec, ARCEUS_FOLDERS.SCRIPT_HUB:ListFiles())]==]


-- ===== NEW replacements =====

-- Cycle-safe env copy (stock recursive has no cycle guard -> "stack overflow")
local NEW_RECURSIVE = [==[	local recursive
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

local NEW_LISTFILES_TYPO = [==[	env.listfiles = env.GCProtectedFunction(listfiles or notFound)]==]

local NEW_PROTECT_DECL = [==[	local protected, references, functions, protectSeen = {}, {}, {}, {}]==]

local NEW_DEEP = [==[	local function deepCopy(data: SharedTable)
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

local NEW_PROTECT_TABLE = [==[	function protected:ProtectTable(data: {any})
		if protectSeen[data] then return data end
		protectSeen[data] = true
		self:GCProtect(data)]==]

local NEW_UTILS_DEEPCOPY = [==[		tables.deepCopy = LPH_NO_VIRTUALIZE(function(data: {any})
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

local NEW_UTILS_DEEPFOREACH = [==[		tables.deepForeach = LPH_NO_VIRTUALIZE(function(x: {any}, funct: (key: any, value: any) -> ())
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
local NEW_GET_UND_ASYNC = [==[		if assetsCache[contentId] == nil then
			local ok, obj = pcall(function()
				return isImage and as:CreateEditableImageAsync(contentId, options)
					or as:CreateEditableMeshAsync(contentId, options)
			end)
			if ok and obj then
				assetsCache[contentId] = Content.fromObject(obj)
			else
				assetsCache[contentId] = false -- failed: fall back to the normal asset (caller handles nil)
				if type(__ARCEUS_LOG) == "function" then __ARCEUS_LOG("asset fallback: " .. tostring(contentId)) end
			end
		end

		return assetsCache[contentId] or nil]==]

local NEW_GET_INST_UND = [==[							local s, callback = pcall(f, instance, v)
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
local NEW_HTTP_REQUEST = [==[		function http:Request(url: string, method: string?, headers: {any}?, body: any?): string
			local isGet = (not method or method == "GET") and not headers and not body
			local g = typeof(getgenv) == "function" and getgenv() or _G

			if isGet and __ARCEUS_HTTP_GET and g.__ARCEUS_HTTP_GET_FIRST then
				local okG, resBody = pcall(__ARCEUS_HTTP_GET, url)
				if okG and type(resBody) == "string" and #resBody > 0 then
					return { Success = true, StatusCode = 200, Body = resBody }
				end
			end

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
local NEW_HTTP_GET = [==[		function http:Get(url: string)
			local succ, res = pcall(function()
				return wave.protected:IsStudio() and HTTP_SERVICE:GetAsync(url) or __ARCEUS_HTTP_GET(url)
			end)

			return succ and res or nil
		end]==]

-- Clamp sprite atlas width to actual frame count so compact sprites do not waste 1024 px rows
local NEW_ANIM_COMPUTE = [==[			data.fpr = wave.utils.maths.floor(configs.md /data.resx)
			data.efc = data.fpr *wave.utils.maths.floor(configs.md /data.resy)
			data.efc = wave.utils.maths.min(data.den, data.efc)
			data.fpr = wave.utils.maths.max(1, wave.utils.maths.min(data.fpr, data.efc))
			data.ui = data.efc -1]==]

-- Guard binding.Generate against frameGen / WritePixelsBuffer errors, yield between frames
local NEW_ANIM_GENERATE = [==[			if type(frameGen) ~= "function" then return self end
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
local NEW_ANIM_RENDER_PENDING = [==[		function binding:Render() -- Overwrite
			if not self.Loaded then self.PendingRender = true return self end
			self.PendingRender = nil
			data.once = false]==]

local NEW_INIT_LUA = [==[	pcall(function() loadstring(__ARCEUS_HTTP_GET(`{endpoints.arceus_neo}/init.lua`))() end)]==]

local NEW_LOAD_URL = [==[		local body = type(res) == "table" and res.Body or nil
		urlAttemp:Fire(url, c, body)
		return body
	end]==]

local NEW_DOWNLOAD_FILE = [==[	function exploit:DownloadFile(path: string)
		local url = `{endpoints.arceus_v}{path}`
		local res = framework.utils.http:Request(url)
		local body = type(res) == "table" and res.Body or framework.utils.http:Get(url)
		if type(body) == "string" and #body > 8 and not body:find("404: Not Found", 1, true) and not body:lower():find("<!doctype html", 1, true) then
			return body
		end
		return false
	end]==]

local NEW_GET_INFOS = [==[	local getInfos = framework.protected:GCProtect(function()
		if not infos then
			local res = exploit:LoadUrl(`{endpoints.arceus_v}/configs.json`, 2)
			local okDec, decoded = pcall(framework.utils.http.json.decode, type(res) == "string" and res or "")
			infos = okDec and type(decoded) == "table" and decoded or {
				authfile = false,
				keyless = false,
				version = { android = "0.0.0", android_vng = "0.0.0", ios = "0.0.0" }
			}
		end

		return infos
	end]==]

local NEW_PLUGINS = [==[	local plugins = framework.protected:IsStudio() and require(script.Parent.Parent:WaitForChild("Arceus Plugins"):WaitForChild("Loader")) or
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
local NEW_ADD_ANIMATION = [==[local function arceusEnv()
	local g = typeof(getgenv) == "function" and getgenv() or _G
	if g.__ARCEUS_LOADER == nil and _G.__ARCEUS_LOADER then return _G end
	return g
end
local function arceusAnimBudget(res, den)
	local g = arceusEnv()
	if type(g.__ARCEUS_BUDGET) == "function" then
		local ok, r, d = pcall(g.__ARCEUS_BUDGET, res, den)
		if ok and typeof(r) == "Vector2" then return r, d end
	end
	return res, den
end

function utils:AddAnimation(id: string, options: {any}, frameGen: (idx: number, frames: number) -> buffer, priority: number, ...: any)
	local fw = utils.framework
	local g = arceusEnv()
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
	if g.__ARCEUS_LOADER == nil and _G.__ARCEUS_LOADER then g = _G end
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
		local st = g.__ARCEUS_UI_STATE or _G.__ARCEUS_UI_STATE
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
		if g.__ARCEUS_LOADER == nil and _G.__ARCEUS_LOADER then g = _G end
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
-- Every step is logged to last_step.txt so a crash can be located.
local NEW_CLOSE_OPEN = [==[		local open = true
		local lastPos, lastSize
		local busy = false
		local state = { open = true }
		do
			local g = typeof(getgenv) == "function" and getgenv() or _G
			g.__ARCEUS_UI_STATE = state
			if _G ~= g then pcall(function() _G.__ARCEUS_UI_STATE = state end) end
		end

		local function step(msg)
			local g = typeof(getgenv) == "function" and getgenv() or _G
			if type(g.__ARCEUS_LOG_STEP) == "function" then pcall(g.__ARCEUS_LOG_STEP, msg) end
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

		local function doClose()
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

			step("close:1 cascade")
			lastPos = main.instance.Position
			if ficon and ficon.instance then lastSize = ficon.instance.Size end

			pcall(utils.AnimateCascade, utils, ui:Get("CloseButton").instance, {
				AnimateSelf = true,
				ScaleCascade = true,
				ScaleDirection = "In",
				SkipTransparency = true
			})

			step("close:2 pause animations")
			mainFrameAnims("pause")

			step("close:3 tween main")
			safeTween(main, tweens.windows, {
				Size = UDim2.fromScale(0, 0)
			})
			safeTween(main, tweens.slow_default, {
				Position = UDim2.fromScale(.5, 1),
				GroupTransparency = 1
			}, function()
				if not open and main.instance then main.instance.Visible = false end
				step("close:5 main hidden")
			end)

			if ficon and ficon.instance then
				step("close:4 show floating icon")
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
					step("close:6 done")
				end)
			else
				busy = false
				step("close:6 done (no floating icon)")
			end
		end

		local function doOpen()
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

			step("open:1 floating icon")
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

			step("open:2 show main")
			main.instance.Visible = true
			safeTween(main, tweens.windows, {
				Size = ui.currentSize()
			})

			step("open:3 cascade")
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

			step("open:4 animations")
			mainFrameAnims("render")

			step("open:5 tween")
			safeTween(main, tweens.slow_default, {
				GroupTransparency = 0,
				Position = lastPos
			}, function()
				busy = false
				step("open:6 done")
			end)
		end

		ui.close = framework.protected:GCProtect(LPH_JIT_MAX(function()
			local ok, err = pcall(doClose)
			if not ok then
				busy, open = false, true
				state.open = true
				warn("[ArceusUI Loader] ui.close error: " .. tostring(err))
			end
		end))

		ui.open = framework.protected:GCProtect(LPH_JIT_MAX(function()
			local ok, err = pcall(doOpen)
			if not ok then
				busy, open = false, false
				state.open = false
				warn("[ArceusUI Loader] ui.open error: " .. tostring(err))
			end
		end))]==]


-- Startup steps: each one guarded so a missing executor function or a network
-- error never aborts the UI
local NEW_MIGRATE = [==[	do
		local ok, err = pcall(framework.dependencies.exploit.Migrate, framework.dependencies.exploit)
		if not ok then warn("[ArceusUI Loader] Migrate failed: " .. tostring(err)) end
	end]==]

local NEW_LOAD_SETTINGS = [==[	pcall(framework.settings.LoadSettings, framework.settings) -- Update
	pcall(function()
		tabs:GetSelection():GetData().instance:Select()
	end)]==]

local NEW_SHANDLER = [==[	pcall(shandler.Start, shandler)]==]

local NEW_FPS = [==[		if fps ~= 60 and type(framework.env.setfpscap) == "function" then
			pcall(framework.env.setfpscap, fps or 60)
		end]==]

local NEW_VERSION = [==[		local okVer, newer = pcall(auth.GetVersion, auth)
		framework.utils.versioning:SetVersion(ver or "0.0.0")

		if okVer and type(newer) == "string" and framework.utils.versioning:Compare(newer) == framework.enums.versioning.newer then]==]

local NEW_SERVERSIDE = [==[	task.spawn(function()
		local okS, errS = pcall(serverside.Connect, serverside)
		if not okS then warn("[ArceusUI Loader] serverside connect failed: " .. tostring(errS)) end
	end)]==]

local NEW_AUTOEXEC = [==[		task.spawn(function()
			local okA, errA = pcall(recursiveAutoexec, ARCEUS_FOLDERS.SCRIPT_HUB:ListFiles())
			if not okA then warn("[ArceusUI Loader] auto-exec failed: " .. tostring(errA)) end
		end)]==]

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
fw = apply(fw, OLD_ANIM_COMPUTE, NEW_ANIM_COMPUTE, "compact sprite atlas width", true)
fw = apply(fw, OLD_ANIM_GENERATE, NEW_ANIM_GENERATE, "safe animator Generate + yield", true)
fw = apply(fw, OLD_ANIM_RENDER_PENDING, NEW_ANIM_RENDER_PENDING, "deferred Render for sprites still generating", true)

-- UI: HTTP safety + original-shader animations + safe close/open
ui = apply(ui, OLD_INIT_LUA, NEW_INIT_LUA, "multi-method init.lua fetch")
ui = apply(ui, OLD_LOAD_URL, NEW_LOAD_URL, "safe LoadUrl nil res.Body")
ui = apply(ui, OLD_DOWNLOAD_FILE, NEW_DOWNLOAD_FILE, "safe DownloadFile with 404 check")
ui = apply(ui, OLD_GET_INFOS, NEW_GET_INFOS, "bounded configs.json retry")
ui = apply(ui, OLD_PLUGINS, NEW_PLUGINS, "guarded plugin-loader")
ui = apply(ui, OLD_ADD_ANIMATION, NEW_ADD_ANIMATION, "original shaders with sprite budget", true)
ui = apply(ui, OLD_LOAD_ANIMS, NEW_LOAD_ANIMS, "progressive LoadAnimations with pcall & log", true)
ui = apply(ui, OLD_ANIM_QUALITY_HANDLER, NEW_ANIM_QUALITY_HANDLER, "safe Anim_Quality handler")
ui = apply(ui, OLD_CLOSE_OPEN, NEW_CLOSE_OPEN, "crash-safe ui.close / ui.open (UI starts closed)", true)
ui = apply(ui, OLD_MIGRATE, NEW_MIGRATE, "guarded Migrate")
ui = apply(ui, OLD_LOAD_SETTINGS, NEW_LOAD_SETTINGS, "guarded LoadSettings")
ui = apply(ui, OLD_SHANDLER, NEW_SHANDLER, "guarded shandler:Start")
ui = apply(ui, OLD_FPS, NEW_FPS, "guarded setfpscap")
ui = apply(ui, OLD_VERSION, NEW_VERSION, "guarded version check")
ui = apply(ui, OLD_SERVERSIDE, NEW_SERVERSIDE, "guarded serverside connect")
ui = apply(ui, OLD_AUTOEXEC, NEW_AUTOEXEC, "guarded auto-exec")

sources["ArceusFramework.lua"] = fw
sources["ArceusUI.patched.lua"] = ui

-- Save copies into the executor workspace (used by the UI for configs/assets too)
pcall(function() if makefolder then makefolder(DIR) end end)
for _, name in ipairs(FILES) do
    pcall(function() writefile(DIR .. "/" .. name, sources[name]) end)
end

-- Redirect the UI's readfile("ArceusUI/...") calls to the in-memory sources
-- so loading works even if writefile to that folder is restricted.
publish("__ARCEUS_LOADER_FILES", sources)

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
if G ~= genv then pcall(function() G.__ARCEUS_UI_LOADER_LOADED = true end) end
logStep("run_ui")
local ok, runErr = pcall(chunk)
if not ok then
    genv.__ARCEUS_UI_LOADER_LOADED = nil
    if G ~= genv then pcall(function() G.__ARCEUS_UI_LOADER_LOADED = nil end) end
    logStep("runtime_error: " .. tostring(runErr))
    error("[ArceusUI Loader] Runtime error: " .. tostring(runErr), 0)
end

logStep("started")
print("[ArceusUI Loader] Arceus UI started (UI is closed, tap the floating icon to open).")
