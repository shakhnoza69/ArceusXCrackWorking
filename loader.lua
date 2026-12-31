--[[
    Arceus UI loadstring loader (raw GitHub -> executor)
    Repo: https://github.com/shakhnoza69/ArceusXCrackWorking
    Paste into Arceus X (or any executor with game:HttpGet / request).

    Mobile optimization (auto-enabled on iOS/Android):
    - Disables all EditableImage / WritePixelsBuffer allocations (avoids native
      mobile crashes) and draws crisp native backgrounds, panels, glows and
      button/icon decorations using BackgroundColor3, UIGradient and UIStroke.
    - Skips 39.3 MB raw/*.bin sprite downloads and plugin catalog download.
    - Prevents infinite retries on configs.json and guards http:Request errors.
    - Optional override before running:
        getgenv().__ARCEUS_MOBILE_LITE = true/false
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

local MOBILE_LITE
if genv.__ARCEUS_MOBILE_LITE ~= nil then
    MOBILE_LITE = genv.__ARCEUS_MOBILE_LITE == true
else
    MOBILE_LITE = platform == Enum.Platform.IOS
        or platform == Enum.Platform.Android
end

pcall(function()
    local _, name = identifyexecutor()
    print("[ArceusUI Loader] executor=" .. tostring(name)
        .. " platform=" .. tostring(platform)
        .. " mobile_lite=" .. tostring(MOBILE_LITE)
        .. " native_bg=" .. tostring(MOBILE_LITE))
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

-- Expose the working HTTP getter to the framework/UI (mobile-safe: tries all HTTP APIs)
genv.__ARCEUS_HTTP_GET = httpGet
_G.__ARCEUS_HTTP_GET = httpGet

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

-- Stock recursive({}, env.getgenv()) in ArceusFramework.lua:499 has no cycle guard
-- and dies with "stack overflow" on mobile executors whose globals contain cyclic tables.
local OLD_RECURSIVE = [[	local function recursive(dest: {any}, tab: SharedTable)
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
	end]]

-- Desktop: cycle-safe deep copy
local NEW_RECURSIVE = [[	local recursive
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
	end]]

-- Mobile: shallow copy only (no recursion, no duplication of large global tables)
local SHALLOW_RECURSIVE = [[	local function recursive(dest: {any}, tab: SharedTable)
		env.protectfunction(dest)
		for name, closure in pairs(tab) do
			if typeof(closure) == "function" then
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
	end]]

-- Guard http:Request against non-table req on pcall failure or nil response
local OLD_HTTP_REQUEST_ERR = [[			if req == 404 then return false, {} end
			if succ == false or req.Success == false then
				self.OnErrorCodeRecived:Fire(req.StatusCode)
				return false, req;
			end]]

local NEW_HTTP_REQUEST_ERR = [[			if req == 404 then return false, {} end
			if succ == false or type(req) ~= "table" or req.Success == false then
				self.OnErrorCodeRecived:Fire(type(req) == "table" and req.StatusCode or 0)
				return false, req;
			end]]

-- Framework http:Get only tries _game:HttpGet(url, true), which returns nil on some executors.
local OLD_HTTP_GET = [[		function http:Get(url: string)
			local succ, res = pcall(function()
				return wave.protected:IsStudio() and HTTP_SERVICE:GetAsync(url) or _game:HttpGet(url, true)
			end)
			
			return succ and res or nil
		end]]

local NEW_HTTP_GET = [[		function http:Get(url: string)
			local succ, res = pcall(function()
				return wave.protected:IsStudio() and HTTP_SERVICE:GetAsync(url) or __ARCEUS_HTTP_GET(url)
			end)
			
			return succ and res or nil
		end]]

-- Prevent getInfos() / auth:GetVersion() from looping forever when retries = 0 and request fails
local OLD_GET_INFOS = [[	local getInfos = framework.protected:GCProtect(function()
		if not infos then
			local res = exploit:LoadUrl(`{endpoints.arceus_v}/configs.json`, 0)
			infos = framework.utils.http.json.decode(res)
		end
		
		return infos
	end)]]

local NEW_GET_INFOS = [[	local getInfos = framework.protected:GCProtect(function()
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
	end)]]

local OLD_PLUGINS = [[	local plugins = framework.protected:IsStudio() and require(script.Parent.Parent:WaitForChild("Arceus Plugins"):WaitForChild("Loader")) or
		loadstring(framework.utils.http:Get(`{endpoints.arceus_neo}/plugin-loader`))(framework)]]

local NEW_PLUGINS = [[	local plugins = framework.protected:IsStudio() and require(script.Parent.Parent:WaitForChild("Arceus Plugins"):WaitForChild("Loader")) or
		(function()
			local src = framework.utils.http:Get(`{endpoints.arceus_neo}/plugin-loader`)
			local chunk = type(src) == "string" and loadstring(src)
			if type(chunk) == "function" then
				local ok, res = pcall(chunk, framework)
				if ok and type(res) == "table" then return res end
			end
			warn("[ArceusUI Loader] plugin-loader unavailable, continuing without plugins")
			return {}
		end)()]]

local PLUGINS_DISABLED = [[	local plugins = {
		OnPluginAdded = framework.signals.newEvent(),
		OnPluginAtached = framework.signals.newEvent(),
		OnPluginDetached = framework.signals.newEvent(),
		OnPluginLoaded = framework.signals.newEvent(),
		Load = function() end
	}]]

local OLD_LOAD_PLUGINS = [[		task.spawn(loadPlugins)]]
local NEW_LOAD_PLUGINS = [[		-- MOBILE_LITE: skip plugin catalog download]]

local OLD_USE_UND = [[framework.protected:UseUndetectedContent(not framework.protected:IsStudio())]]
local NEW_USE_UND = [[framework.protected:UseUndetectedContent(false) -- MOBILE_LITE: skip rbxassetid->EditableImage conversion (procedural bgs still work)]]

-- Clamp sprite atlas width to actual frame count so 1-frame static backgrounds
-- allocate e.g. 64x36 (~9 KB) instead of 1024x36 (~144 KB).
local OLD_ANIM_COMPUTE = [[			data.fpr = wave.utils.maths.floor(configs.md /data.resx)
			data.efc = data.fpr *wave.utils.maths.floor(configs.md /data.resy)
			data.efc = wave.utils.maths.min(data.den, data.efc)
			data.ui = data.efc -1]]

local NEW_ANIM_COMPUTE = [[			data.fpr = wave.utils.maths.floor(configs.md /data.resx)
			data.efc = data.fpr *wave.utils.maths.floor(configs.md /data.resy)
			data.efc = wave.utils.maths.min(data.den, data.efc)
			data.fpr = wave.utils.maths.max(1, wave.utils.maths.min(data.fpr, data.efc))
			data.ui = data.efc -1]]

-- Yield between generated frames so mobile UI never freezes even if frames > 1
local OLD_ANIM_GEN_LOOP = [[			for idx=0, data.ui, 1 do
				local col, row = idx %data.fpr, wave.utils.maths.floor(idx /data.fpr)]]

local NEW_ANIM_GEN_LOOP = [[			for idx=0, data.ui, 1 do
				if idx > 0 then task.wait() end
				local col, row = idx %data.fpr, wave.utils.maths.floor(idx /data.fpr)]]

-- Mobile: keep ALL backgrounds & decorations as tiny local 1-frame (or low-frame)
-- procedural sprites without downloading the 39.3 MB axv5/raw/* buffers.
local OLD_ADD_ANIMATION = [[function utils:AddAnimation(id: string, options: {any}, frameGen: (idx: number, frames: number) -> buffer, priority: number, ...: any)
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
end]]

-- Mobile: disable EditableImage / WritePixelsBuffer completely (avoids native
-- mobile crashes). Visual backgrounds & decorations are applied via native
-- BackgroundColor3 / UIGradient / UIStroke in LoadAnimations below.
local NEW_ADD_ANIMATION = [[function utils:AddAnimation(id: string, options: {any}, frameGen: (idx: number, frames: number) -> buffer, priority: number, ...: any)
	-- MOBILE_LITE: zero EditableImage allocations (styled natively in LoadAnimations)
	return nil
end]]

-- Mobile LoadAnimations: apply sleek native UI styling (no EditableImage,
-- no WritePixelsBuffer, no downloads, zero crash risk).
local OLD_LOAD_ANIMS = [[function this:LoadAnimations()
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
end]]

local NEW_LOAD_ANIMS = [[function this:LoadAnimations()
	pcall(function()
		local ui = utils.ui
		if not ui then return end
		local TweenService = game:GetService("TweenService")

		local function getInst(id)
			local obj = ui:Get(id)
			return obj and obj.instance or nil
		end

		local function ensureCorner(inst, radius)
			if not inst:FindFirstChildOfClass("UICorner") then
				local c = Instance.new("UICorner")
				c.CornerRadius = radius
				c.Parent = inst
			end
		end

		local function ensureStroke(inst, color, thickness, transparency)
			local s = inst:FindFirstChildOfClass("UIStroke")
			if not s then
				s = Instance.new("UIStroke")
				s.Color = color
				s.Thickness = thickness
				s.Transparency = transparency
				s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
				s.Parent = inst
			end
			return s
		end

		local function ensureGradient(inst, colors, rotation, transparency)
			local g = inst:FindFirstChildOfClass("UIGradient")
			if not g then
				g = Instance.new("UIGradient")
				g.Color = colors
				g.Rotation = rotation or 45
				if transparency then g.Transparency = transparency end
				g.Parent = inst
			end
			return g
		end

		local function ensureRatio(inst)
			if not inst:FindFirstChildOfClass("UIAspectRatioConstraint") then
				local r = Instance.new("UIAspectRatioConstraint")
				r.AspectRatio = 1
				r.Parent = inst
			end
		end

		local function tweenRotate(grad, duration)
			if not grad then return end
			pcall(function()
				TweenService:Create(
					grad,
					TweenInfo.new(duration, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1, false),
					{ Rotation = grad.Rotation + 360 }
				):Play()
			end)
		end

		local function tweenPulseStroke(stroke, targetTransparency, duration)
			if not stroke then return end
			pcall(function()
				TweenService:Create(
					stroke,
					TweenInfo.new(duration, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
					{ Transparency = targetTransparency }
				):Play()
			end)
		end

		local function tweenShimmer(grad, duration)
			if not grad then return end
			pcall(function()
				grad.Offset = Vector2.new(-0.25, -0.25)
				TweenService:Create(
					grad,
					TweenInfo.new(duration, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
					{ Offset = Vector2.new(0.25, 0.25) }
				):Play()
			end)
		end

		-- Main window background + animated dark-red glow
		local bgGlow = getInst("BackgroundGlow")
		if bgGlow then
			bgGlow.BackgroundColor3 = Color3.fromRGB(16, 12, 16)
			bgGlow.BackgroundTransparency = 0.06
			ensureCorner(bgGlow, UDim.new(0.075, 0))
			local g = ensureGradient(bgGlow, ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(58, 10, 18)),
				ColorSequenceKeypoint.new(0.5, Color3.fromRGB(12, 12, 16)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(36, 8, 16)),
			}), 135)
			local s = ensureStroke(bgGlow, Color3.fromRGB(219, 0, 0), 1.8, 0.35)
			tweenRotate(g, 9)
			tweenPulseStroke(s, 0.72, 2.2)
		end

		-- Starting screen splash background
		local startScreen = getInst("StartingScreen")
		if startScreen then
			startScreen.BackgroundColor3 = Color3.fromRGB(14, 12, 18)
			startScreen.BackgroundTransparency = 0.12
			local g = ensureGradient(startScreen, ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(52, 10, 18)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(10, 10, 14)),
			}), 45)
			tweenRotate(g, 8)
		end

		-- Glass card panels with subtle shimmer
		local panels = {
			"ProfilePanelBackground",
			"HomeTipBackground",
			"BestScriptsPanelBackground",
			"SlidersContainerBackground",
			"AITipsPanelBackground",
		}
		for _, id in ipairs(panels) do
			local p = getInst(id)
			if p then
				p.BackgroundColor3 = Color3.fromRGB(20, 18, 24)
				p.BackgroundTransparency = 0.25
				ensureCorner(p, UDim.new(0.08, 0))
				local g = ensureGradient(p, ColorSequence.new({
					ColorSequenceKeypoint.new(0, Color3.fromRGB(40, 28, 34)),
					ColorSequenceKeypoint.new(0.5, Color3.fromRGB(18, 18, 22)),
					ColorSequenceKeypoint.new(1, Color3.fromRGB(26, 20, 28)),
				}), 90)
				local s = ensureStroke(p, Color3.fromRGB(255, 255, 255), 1, 0.8)
				tweenShimmer(g, 4.5)
				tweenPulseStroke(s, 0.9, 3.2)
			end
		end

		-- AI panel & player overlays (keep clickable, animated gradient)
		for _, id in ipairs({ "AIPanelBackgroundOverlay", "AIPlayerBackgroundOverlay" }) do
			local p = getInst(id)
			if p then
				p.BackgroundColor3 = Color3.fromRGB(28, 18, 28)
				p.BackgroundTransparency = 0.45
				ensureCorner(p, UDim.new(0.15, 0))
				local g = ensureGradient(p, ColorSequence.new({
					ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 56, 105)),
					ColorSequenceKeypoint.new(1, Color3.fromRGB(21, 166, 254)),
				}), 35, NumberSequence.new(0.25))
				local s = ensureStroke(p, Color3.fromRGB(255, 110, 160), 1.2, 0.45)
				tweenRotate(g, 6)
				tweenPulseStroke(s, 0.78, 2)
			end
		end

		-- Profile avatar rings with breathing glow
		for _, id in ipairs({ "PFPOverlay", "PFPOverlay2" }) do
			local p = getInst(id)
			if p then
				p.BackgroundTransparency = 1
				local s = ensureStroke(p, Color3.fromRGB(219, 0, 0), 1.8, 0.12)
				tweenPulseStroke(s, 0.65, 1.8)
			end
		end

		-- AI orb icons with spinning neon gradient
		for _, id in ipairs({ "AIIcon", "AIIcon2" }) do
			local p = getInst(id)
			if p then
				p.BackgroundColor3 = Color3.fromRGB(255, 56, 105)
				p.BackgroundTransparency = 0.12
				ensureCorner(p, UDim.new(1, 0))
				ensureRatio(p)
				local g = ensureGradient(p, ColorSequence.new({
					ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 56, 105)),
					ColorSequenceKeypoint.new(1, Color3.fromRGB(21, 166, 254)),
				}), 45)
				local s = ensureStroke(p, Color3.fromRGB(255, 255, 255), 1, 0.45)
				tweenRotate(g, 3.5)
				tweenPulseStroke(s, 0.78, 1.6)
			end
		end

		-- Window control buttons (red close / blue maximize dots)
		local closeBtn = getInst("CloseButton")
		if closeBtn then
			closeBtn.BackgroundColor3 = Color3.fromRGB(235, 50, 50)
			closeBtn.BackgroundTransparency = 0.08
			ensureCorner(closeBtn, UDim.new(1, 0))
			ensureRatio(closeBtn)
			local s = ensureStroke(closeBtn, Color3.fromRGB(255, 140, 140), 1.2, 0.25)
			tweenPulseStroke(s, 0.65, 2)
		end

		local maxBtn = getInst("MaximizeButton")
		if maxBtn then
			maxBtn.BackgroundColor3 = Color3.fromRGB(88, 178, 255)
			maxBtn.BackgroundTransparency = 0.08
			ensureCorner(maxBtn, UDim.new(1, 0))
			ensureRatio(maxBtn)
			local s = ensureStroke(maxBtn, Color3.fromRGB(160, 220, 255), 1.2, 0.25)
			tweenPulseStroke(s, 0.65, 2.2)
		end

		-- Floating minimize button & sub-icons with animated red orb
		local ficon = getInst("FloatingIcon")
		if ficon then
			ficon.BackgroundColor3 = Color3.fromRGB(28, 16, 22)
			ficon.BackgroundTransparency = 0.06
			ensureCorner(ficon, UDim.new(1, 0))
			ensureRatio(ficon)
			local g = ensureGradient(ficon, ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(95, 16, 28)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(16, 14, 20)),
			}), 135)
			local s = ensureStroke(ficon, Color3.fromRGB(219, 0, 0), 2, 0.1)
			tweenRotate(g, 5)
			tweenPulseStroke(s, 0.55, 1.8)
		end

		for _, id in ipairs({
			"SubIcon_Home",
			"SubIcon_Executor",
			"SubIcon_ScriptHub",
			"SubIcon_ArceusIntelligence",
			"SubIcon_Extensions",
		}) do
			local p = getInst(id)
			if p then
				p.BackgroundColor3 = Color3.fromRGB(32, 20, 28)
				p.BackgroundTransparency = 0.12
				ensureCorner(p, UDim.new(1, 0))
				ensureRatio(p)
				local s = ensureStroke(p, Color3.fromRGB(219, 0, 0), 1.2, 0.3)
				tweenPulseStroke(s, 0.68, 2.4)
			end
		end
	end)
	utils.animsInitialized = true
end]]

-- Open MainFrame immediately after StartingScreen closes instead of auto-minimizing
local OLD_AUTO_CLOSE = [[					task.delay(1.1, ui.close)]]
local NEW_AUTO_CLOSE = [[					local main = ui:Get("MainFrame")
					if main and main.instance then
						main.instance.Visible = true
						main.instance.GroupTransparency = 0
					end]]

-- Avoid crashing/freezing when changing Anim_Quality on mobile (also fixes FixedResolution Vector2 bug)
local OLD_ANIM_QUALITY_HANDLER = [[		for _, anim in ipairs(utils.anims) do
			local value = anim.FixedResolution or value

			anim:Generate(utils:GetAnimationResolution(value), utils:GetAnimationDensity(value, anim.Duration))
			anim:Save()

			if anim.RenderOnLoad then anim:Render() end
		end]]

-- Avoid regenerating animations when changing Anim_Quality on mobile
local NEW_ANIM_QUALITY_HANDLER = [[		-- MOBILE_LITE: native UI backgrounds do not use EditableImage animations
		return]]

local OLD_ANIM_QUALITY = [[			Anim_Quality = "High",]]
local NEW_ANIM_QUALITY = [[			Anim_Quality = "Low",]]
local OLD_USER_INTRO = [[			User_Intro = true,]]
local NEW_USER_INTRO = [[			User_Intro = false,]]

-- Framework ProtectTable(wave) / deepForeach / deepCopy have no cycle guard either.
-- On some mobile executors, wave.env contains cyclic globals -> "stack overflow".
local OLD_PROTECT_DECL = [[	local protected, references, functions = {}, {}, {}]]
local NEW_PROTECT_DECL = [[	local protected, references, functions, protectSeen = {}, {}, {}, {}]]

local OLD_DEEP = [[	local function deepCopy(data: SharedTable)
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
	end]]

local NEW_DEEP = [[	local function deepCopy(data: SharedTable)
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
	end]]

local OLD_PROTECT_TABLE = [[	function protected:ProtectTable(data: {any})
		self:GCProtect(data)]]
local NEW_PROTECT_TABLE = [[	function protected:ProtectTable(data: {any})
		if protectSeen[data] then return data end
		protectSeen[data] = true
		self:GCProtect(data)]]

local OLD_UTILS_DEEPCOPY = [[		tables.deepCopy = LPH_NO_VIRTUALIZE(function(data: {any})
			local copy = {}

			for key, value in pairs(data) do
				copy[key] = typeof(value) == "table" and tables.deepCopy(value) or value
			end

			return copy
		end)]]
local NEW_UTILS_DEEPCOPY = [[		tables.deepCopy = LPH_NO_VIRTUALIZE(function(data: {any})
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
		end)]]

local OLD_UTILS_DEEPFOREACH = [[		tables.deepForeach = LPH_NO_VIRTUALIZE(function(x: {any}, funct: (key: any, value: any) -> ())
			for i, v in pairs(x) do
				if typeof(v) == "table" then
					tables.deepForeach(v, funct)
				else
					funct(i, v)
				end
			end
		end)]]
local NEW_UTILS_DEEPFOREACH = [[		tables.deepForeach = LPH_NO_VIRTUALIZE(function(x: {any}, funct: (key: any, value: any) -> ())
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
		end)]]

local FILES = { "ArceusFramework.lua", "adapter.lua", "spdm-fs.lua", "ArceusUI.patched.lua" }
local sources = {}

for _, name in ipairs(FILES) do
    sources[name] = httpGet(BASE .. "/" .. name)
    print("[ArceusUI Loader] fetched " .. name .. " (" .. #sources[name] .. " bytes)")
end

local fw = sources["ArceusFramework.lua"]
local ui = sources["ArceusUI.patched.lua"]

-- Always: cycle guards + HTTP safety + plugin-loader guard + non-infinite configs fetch
fw = apply(fw, OLD_RECURSIVE, MOBILE_LITE and SHALLOW_RECURSIVE or NEW_RECURSIVE, "env copy guard")
fw = apply(fw, OLD_PROTECT_DECL, NEW_PROTECT_DECL, "protectSeen upvalue")
fw = apply(fw, OLD_DEEP, NEW_DEEP, "cycle-safe deepCopy/deepForeach")
fw = apply(fw, OLD_PROTECT_TABLE, NEW_PROTECT_TABLE, "cycle-safe ProtectTable")
fw = apply(fw, OLD_UTILS_DEEPCOPY, NEW_UTILS_DEEPCOPY, "cycle-safe utils.deepCopy")
fw = apply(fw, OLD_UTILS_DEEPFOREACH, NEW_UTILS_DEEPFOREACH, "cycle-safe utils.deepForeach")
fw = apply(fw, OLD_HTTP_REQUEST_ERR, NEW_HTTP_REQUEST_ERR, "safe http:Request error guard")
fw = apply(fw, OLD_HTTP_GET, NEW_HTTP_GET, "multi-method http:Get")
fw = apply(fw, OLD_ANIM_COMPUTE, NEW_ANIM_COMPUTE, "compact sprite atlas width")
fw = apply(fw, OLD_ANIM_GEN_LOOP, NEW_ANIM_GEN_LOOP, "yield between generated frames")

ui = apply(ui, OLD_GET_INFOS, NEW_GET_INFOS, "bounded configs.json retry")
ui = apply(ui, OLD_PLUGINS, MOBILE_LITE and PLUGINS_DISABLED or NEW_PLUGINS,
    MOBILE_LITE and "skip plugins (mobile)" or "guarded plugin-loader")

if MOBILE_LITE then
    ui = apply(ui, OLD_ADD_ANIMATION, NEW_ADD_ANIMATION, "disable EditableImage animations (mobile)")
    ui = apply(ui, OLD_LOAD_ANIMS, NEW_LOAD_ANIMS, "animated native mobile backgrounds/decorations")
    ui = apply(ui, OLD_AUTO_CLOSE, NEW_AUTO_CLOSE, "open MainFrame on startup (mobile)")
    ui = apply(ui, OLD_ANIM_QUALITY_HANDLER, NEW_ANIM_QUALITY_HANDLER, "safe Anim_Quality handler (mobile)")
    ui = apply(ui, OLD_ANIM_QUALITY, NEW_ANIM_QUALITY, "low animation quality")
    ui = apply(ui, OLD_USER_INTRO, NEW_USER_INTRO, "skip intro")
    ui = apply(ui, OLD_LOAD_PLUGINS, NEW_LOAD_PLUGINS, "skip plugin catalog")
    ui = apply(ui, OLD_USE_UND, NEW_USE_UND, "skip rbxassetid EditableImage conversion")
end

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
_G.__ARCEUS_LOADER_FILES = sources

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
