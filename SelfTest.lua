-- Questweaver - self-test (/qw selftest)
-- Runs the main features against your real character, data and RestedXP guide, and saves what
-- happened (results, generated guide texts, timings, errors with their stack) in Questweaver's
-- saved variables. Nothing is loaded into RestedXP and nothing changes in the game. After
-- /reload the results are in WTF\Account\<account>\SavedVariables\Questweaver.lua.

local ADDON, ns = ...
local QCB = ns.QCB

local SelfTest = {}
QCB.SelfTest = SelfTest

local function Version(addon)
    local meta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
    return meta and meta(addon, "Version") or nil
end

local function Now() return debugprofilestop and debugprofilestop() or 0 end

-- Short text of a guide (header + first steps) so the saved file stays readable
local function Head(text, lines)
    if type(text) ~= "string" then return nil end
    local out, n = {}, 0
    for line in text:gmatch("[^\n]+") do
        n = n + 1
        if n > lines then table.insert(out, "..."); break end
        table.insert(out, line)
    end
    return table.concat(out, "\n")
end

local function ExcludedList(excluded, max)
    local out = {}
    for i, ex in ipairs(excluded or {}) do
        if i > max then table.insert(out, ("... and %d more"):format(#excluded - max)); break end
        table.insert(out, ("%d %s: %s"):format(ex.id or 0, QCB.QuestName(ex.id or 0), tostring(ex.reason)))
    end
    return out
end

function SelfTest.Run()
    local report = {
        time = date("%Y-%m-%d %H:%M:%S"),
        versions = {
            questweaver = Version(ADDON), questieDB = Version("QuestieDB"), rxp = Version("RXPGuides"),
            questie = Version("Questie"), game = select(1, GetBuildInfo()), build = select(2, GetBuildInfo()),
        },
        tests = {},
    }
    local _, _, raceId = UnitRace("player")
    report.character = ("%s %s, level %d, %s, race id %s, zone %s"):format(UnitRace("player"), UnitClass("player"),
        UnitLevel("player"), tostring(UnitFactionGroup("player")), tostring(raceId), tostring(QCB.PlayerZone()))

    local passed, failed = 0, 0
    -- saved right away and after every test, so a run that breaks off still shows how far it got
    report.unfinished = true
    QuestweaverDB.selftest = report
    QCB.Print("Self-test running...")
    local function Test(name, fn)
        local t = { name = name }
        local start = Now()
        local ok, err = xpcall(function() t.info = fn() end, function(e)
            return tostring(e) .. "\n" .. (debugstack and debugstack(2, 12, 0) or "")
        end)
        t.ms = math.floor(Now() - start)
        if ok and not (type(t.info) == "table" and t.info.fail) then
            t.ok = true
            passed = passed + 1
        else
            t.ok = false
            t.error = err or (type(t.info) == "table" and t.info.fail) or "failed"
            failed = failed + 1
        end
        table.insert(report.tests, t)
        report.passed, report.failed, report.lastTest = passed, failed, name
        return ok and t.info
    end

    -- 0. Where every map is in the world (from the game). The developer's play-through tests use
    -- it so routes are tested on the real map, not an approximation. Saved once per game build.
    Test("Map geometry", function()
        if not (C_Map and C_Map.GetWorldPosFromMapPos and C_Map.GetMapInfo and CreateVector2D) then
            return { skipped = "no map API" }
        end
        local build = select(2, GetBuildInfo())
        local geo = QuestweaverDB.mapGeometry
        if geo and geo.build == build and geo.range == 3000 and geo.count and geo.count > 0 then return { maps = geo.count, cached = true } end
        geo = { build = build, range = 3000, maps = {}, count = 0 }
        for id = 1, 3000 do
            local info = C_Map.GetMapInfo(id)
            if info and info.mapType and info.mapType >= 2 and info.mapType <= 4 then
                local ok1, c1, a = pcall(C_Map.GetWorldPosFromMapPos, id, CreateVector2D(0, 0))
                local ok2, c2, b = pcall(C_Map.GetWorldPosFromMapPos, id, CreateVector2D(1, 1))
                if ok1 and ok2 and c1 and a and b then
                    local ax, ay = a.x, a.y
                    if type(a.GetXY) == "function" then ax, ay = a:GetXY() end
                    local bx, by = b.x, b.y
                    if type(b.GetXY) == "function" then bx, by = b:GetXY() end
                    geo.maps[id] = { c1, ax, ay, bx, by, info.mapType, info.parentMapID, info.name }
                    geo.count = geo.count + 1
                end
            end
        end
        QuestweaverDB.mapGeometry = geo
        return { maps = geo.count }
    end)

    -- 1. Data source
    Test("QuestieDB data", function()
        local DB = ns.DB
        if DB.problem then return { fail = DB.problem } end
        local ids = DB.Quest.GetAllIds()
        local sample = ids[math.floor(#ids / 2)]
        return { quests = #ids, source = DB.SourceText(), sampleQuest = sample, sampleName = DB.Quest.name(sample),
                 riverglades = QCB.ZoneName(16591), hyjal = QCB.ZoneName(616),
                 uiMapRiverglades = QCB.UiMapForArea(16591), uiMapHyjal = QCB.UiMapForArea(616),
                 hiddenFromQuestie = (_G.QuestieLoader ~= nil) }
    end)

    -- 2. Quest index
    Test("Quest index", function()
        QCB.quests = nil -- rebuild, so the timing is real
        if not QCB.EnsureIndex() then return { fail = "EnsureIndex failed" } end
        local n = 0
        for _ in pairs(QCB.quests) do n = n + 1 end
        return { quests = n, chains = #QCB.chains, zones = #QCB.zones, seconds = QCB.indexTime }
    end)

    -- 3. Status of quests in this zone
    Test("Quest status here", function()
        local zone = QCB.PlayerZone()
        local z = zone and QCB.zoneById[zone]
        if not z then return { zone = zone, note = "no quests indexed for this zone" } end
        local counts = {}
        local function count(id) local s = QCB.Status(id); counts[s] = (counts[s] or 0) + 1 end
        for _, chain in ipairs(z.chains) do for _, id in ipairs(chain.quests) do count(id) end end
        for _, id in ipairs(z.singles) do count(id) end
        return { zone = z.name, chains = #z.chains, singles = #z.singles, status = counts }
    end)

    -- 4. Quest givers and map points
    Test("Quest giver locations", function()
        local withLoc, without, missing = 0, 0, {}
        local zone = QCB.PlayerZone()
        local z = zone and QCB.zoneById[zone]
        for _, id in ipairs(z and z.singles or {}) do
            local info = QCB.StarterInfo(id)
            if info and info.mapZone and info.mapX and info.mapX >= 0 then
                withLoc = withLoc + 1
            else
                without = without + 1
                if #missing < 10 then table.insert(missing, ("%d %s"):format(id, QCB.QuestName(id))) end
            end
        end
        return { withLocation = withLoc, without = without, examples = missing }
    end)

    -- 5. RestedXP guide check (including collect steps)
    local plan = Test("RestedXP guide check", function()
        if not (QCB.Guide and QCB.Guide.Available and QCB.Guide.Available()) then
            return { note = "RestedXP not loaded or no guide" }
        end
        local p = QCB.Guide.Analyze()
        if not p then return { note = "no plan" } end
        local list = {}
        for _, rec in ipairs(p.skip) do
            table.insert(list, ("skip   %d %s (step %d)%s"):format(rec.id, QCB.QuestName(rec.id), rec.firstStep or 0,
                rec.collectItem and (" - collect item " .. rec.collectItem) or ""))
        end
        for _, rec in ipairs(p.pickup) do
            table.insert(list, ("pickup %d %s (step %d)%s"):format(rec.id, QCB.QuestName(rec.id), rec.firstStep or 0,
                rec.collectItem and (" - collect item " .. rec.collectItem) or ""))
        end
        local aheadState, aheadGuides = "n/a", 0
        if QCB.Items and QCB.Items.AheadState then aheadState, aheadGuides = QCB.Items.AheadState() end
        return { guide = p.name, step = p.current, steps = p.total, skip = #p.skip, pickup = #p.pickup,
                 ok = p.okCount, done = p.doneCount, items = list, upcomingGuides = aheadGuides,
                 upcomingState = aheadState, plan = p }
    end)

    -- 6. Catch-up guide (built, not loaded)
    Test("Catch-up guide", function()
        local p = plan and plan.plan
        if not p then return { note = "no RestedXP plan" } end
        local rxp = _G.RXP
        local r = QCB.Catchup.Build(p, rxp.currentGuide.group, rxp.currentGuide.name)
        return { quests = #r.quests, steps = r.count, flights = r.flights, excluded = ExcludedList(r.excluded, 20),
                 text = r.text }
    end)
    if plan then plan.plan = nil end -- too big for the saved file

    -- 7. Zone guides (built, not loaded): this zone, Riverglades, Mount Hyjal
    local zones, seen = {}, {}
    for _, z in ipairs({ QCB.PlayerZone(), 16591, 616 }) do
        if z and not seen[z] and QCB.zoneById and QCB.zoneById[z] then seen[z] = true; table.insert(zones, z) end
    end
    for _, zoneId in ipairs(zones) do
        Test("Zone guide: " .. QCB.ZoneName(zoneId), function()
            local r = QCB.ZoneGuide.Build(zoneId, nil)
            return { quests = r.quests, steps = r.count, yards = r.yards and math.floor(r.yards),
                     logPeak = r.logPeak, logMax = r.logMax, endLevel = r.endLevel,
                     excluded = ExcludedList(r.excluded, 30), text = r.text }
        end)
    end

    -- 8. Bags
    Test("Your bags", function()
        if not (QCB.Items and QCB.Items.ScanBags) then return { note = "no Items module" } end
        local list = QCB.Items.ScanBags()
        local out = {}
        for i, e in ipairs(list) do
            if i > 30 then break end
            local first = e.res.lines and e.res.lines[1] and e.res.lines[1][1] or ""
            table.insert(out, ("%s %d x%d: %s"):format(e.res.verdict, e.id, e.count or 1, first))
        end
        return { items = #list, list = out }
    end)

    -- 9. Quest rewards: how much reward data there is, and the bags
    local bagList = Test("Quest rewards", function()
        if not QCB.Rewards then return { fail = "Rewards module missing" } end
        if not QCB.Rewards.Build() then return { fail = "Rewards.Build failed" } end
        local all = QCB.Rewards.List({ kind = "all", usable = false, hideDone = false })
        local kinds = {}
        for _, e in ipairs(all) do kinds[e.kind] = (kinds[e.kind] or 0) + 1 end
        local bags = QCB.Rewards.List({ kind = "bag", usable = false, hideDone = false })
        local out, newZones = {}, {}
        for i, e in ipairs(bags) do
            local line = ("%d %s - %s - quest %d %s [%s]%s"):format(e.itemId, QCB.Rewards.ItemDisplay(e.itemId), e.typeText,
                e.questId, QCB.QuestName(e.questId), e.zone and QCB.ZoneName(e.zone) or "?", e.done and " (done)" or "")
            if e.zone == 616 or e.zone == 16591 then table.insert(newZones, line) end
            if i <= 25 then table.insert(out, line) end
        end
        local learnedQuests = 0
        for _ in pairs(QuestweaverDB.learnedRewards or {}) do learnedQuests = learnedQuests + 1 end
        return { stats = QCB.Rewards.stats, kinds = kinds, bagsTotal = #bags, bags = out, learnedQuests = learnedQuests,
                 bagsInHyjalAndRiverglades = newZones, firstBagQuest = bags[1] and bags[1].questId }
    end)

    -- 9b. Every bag QuestieDB knows (even without a reward link), Forever's new items first
    Test("Bags in the data", function()
        local lib = ns.DB.lib
        if not (lib and lib.Item) then return { fail = "no QuestieDB" } end
        local I = lib.Item
        local out, n = {}, 0
        for _, id in ipairs(I.GetAllIds()) do
            local cls = I.class and I.class(id)
            if cls == 1 then
                n = n + 1
                local rel = I.relatedQuests and I.relatedQuests(id)
                local rew = I.questRewards and I.questRewards(id)
                local vend = I.vendors and I.vendors(id)
                local drops = I.npcDrops and I.npcDrops(id)
                local relNames = {}
                for _, q in ipairs(type(rel) == "table" and rel or {}) do
                    table.insert(relNames, q .. " " .. QCB.QuestName(q))
                end
                if id >= 200000 or (type(rel) == "table" and #rel > 0) then
                    table.insert(out, ("%d %s%s%s%s%s"):format(id, tostring(I.name and I.name(id)),
                        type(rew) == "table" and (" | rewarded by " .. table.concat(rew, ",")) or "",
                        #relNames > 0 and (" | related: " .. table.concat(relNames, "; ")) or "",
                        type(vend) == "table" and " | sold by vendors" or "",
                        type(drops) == "table" and " | drops from mobs" or ""))
                end
            end
        end
        table.sort(out, function(a, b) return a > b end)
        return { containersInData = n, newOrRelated = out }
    end)

    -- 9b. Journey: which zones it would pick and the first steps (planned, not started)
    Test("Journey plan", function()
        local J = QCB.Journey
        local start = Now()
        local ids, zones, list = J.Pick()
        local pickMs = math.floor(Now() - start)
        start = Now()
        local steps, excluded = QCB.ZoneGuide.PlanSteps(ids)
        local planMs = math.floor(Now() - start)
        local top = {}
        for i, z in ipairs(list) do
            if i > 6 then break end
            table.insert(top, ("%s: score %.1f, %d quests"):format(QCB.ZoneName(z.zone), z.score, z.count))
        end
        local first = {}
        for i, s in ipairs(steps) do
            if i > 15 then break end
            local txt = J.StepText(s):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
            local p = s.place
            table.insert(first, ("%d %s%s"):format(i, txt, p and (" @ %d %.1f,%.1f"):format(p.zone, p.x, p.y) or ""))
        end
        local chosen = {}
        for _, z in ipairs(zones) do table.insert(chosen, QCB.ZoneName(z)) end
        local tracker = J.IsActive() and J.TrackerText and J.TrackerText(6) or nil
        local diary = {}
        local d = J.State().diary or {}
        for i = math.max(1, #d - 40), #d do
            local e = d[i]
            table.insert(diary, ("%s L%s %s %s"):format(date("%H:%M", e.t), tostring(e.lvl), tostring(e.ev), tostring(e.d or "")))
        end
        local live = J.plan and { steps = #J.plan.steps, current = J.Current(), left = J.plan.left, trainHint = J.plan.trainHint } or nil
        return { quests = #ids, steps = #steps, leftOut = ExcludedList(excluded, 10), zones = table.concat(chosen, ", "), tracker = tracker, diary = diary, live = live, trainedLevel = J.State().trainedLevel,
                 topZones = top, firstSteps = first, pickMs = pickMs, planMs = planMs, active = J.IsActive() }
    end)

    -- 10. Chain guide for the first bag's quest (built, not loaded)
    Test("Chain guide for a reward", function()
        local qid = bagList and bagList.firstBagQuest
        if not qid then return { note = "no bag reward found" } end
        local path = QCB.UnlockPath(qid)
        if not path then return { note = "quest " .. qid .. " can't be unlocked here" } end
        local ids = {}
        for _, id in ipairs(path) do if not QCB.IsCompleted(id) then table.insert(ids, id) end end
        local r = QCB.ZoneGuide.Build(nil, nil, ids, "Chain: test")
        return { quest = qid .. " " .. QCB.QuestName(qid), pathLength = #path, quests = r.quests, steps = r.count,
                 yards = r.yards and math.floor(r.yards), excluded = ExcludedList(r.excluded, 10), text = r.text }
    end)

    -- 10b. Flights: known flight points for Mount Hyjal / Winterspring and the steps between
    Test("Flight paths", function()
        local C = QCB.Catchup
        local hyjal, winter = QCB.ParentZone(QCB.AreaForUiMap(2482)), QCB.ParentZone(QCB.AreaForUiMap(1452))
        local function names(area)
            local out = {}
            for _, fp in ipairs(area and C.KnownFlightPoints(area) or {}) do
                table.insert(out, ("%s (%s)%s"):format(tostring(fp.name), tostring(fp.id), fp.pos and "" or " no position"))
            end
            return table.concat(out, ", ")
        end
        local here = QCB.PlayerZone()
        local steps = (hyjal and winter) and C.TravelSteps(winter, hyjal) or {}
        return { hyjalArea = hyjal, winterspringArea = winter, hyjal = names(hyjal), winterspring = names(winter),
                 here = here and (QCB.ZoneName(here) .. ": " .. names(here)),
                 winterspringToHyjal = table.concat(steps, "\n") }
    end)

    -- 10c. Red Bag chain (QuestieDB lacks the links; Questweaver adds them)
    Test("Red Bag chain", function()
        local q = QCB.quests and QCB.quests[84146]
        local path = QCB.UnlockPath(84146)
        local names = {}
        for _, id in ipairs(path or {}) do table.insert(names, QCB.QuestName(id)) end
        local _, why = QCB.FindBlocker(84146)
        local ok, cant = QCB.Rewards.CanGet(226697, 84146)
        return { known = q ~= nil, pre = q and q.preSingle and table.concat(q.preSingle, ","), status = QCB.Status(84146),
                 path = table.concat(names, " > "), blocker = why, canGet = ok, cantWhy = cant }
    end)

    -- 10d. Reward filters
    Test("Reward filters", function()
        local R = QCB.Rewards
        local out = {}
        for _, f in ipairs({
            { kind = "all", canGet = false, level = "any", sort = "best" },
            { kind = "all", canGet = true, level = "any", sort = "best" },
            { kind = "weapon", canGet = true, usable = true, level = "now", sort = "best" },
            { kind = "armor", canGet = true, usable = true, level = "soon", sort = "level" },
        }) do
            local list, _, hidden = R.List(f)
            local top = list[1]
            table.insert(out, ("%s canGet=%s level=%s: %d shown, %d hidden%s"):format(f.kind, tostring(f.canGet), f.level, #list, hidden or 0,
                top and (" | first: " .. tostring((R.ItemDisplay(top.itemId))) .. " ilvl " .. tostring(top.ilvl)) or ""))
        end
        local reasons = {}
        for _, e in ipairs((R.List({ kind = "all", canGet = false, level = "any" }))) do
            if e.why then reasons[e.why] = (reasons[e.why] or 0) + 1 end
        end
        local why = {}
        for k, n in pairs(reasons) do table.insert(why, n .. " x " .. k) end
        table.sort(why)
        return { filters = out, cantGetReasons = why }
    end)

    -- 10e. Game data probe: what can the Forever client tell us about quests by itself?
    -- (asking the server whether a quest exists, quest lines, quest classification, arrow and
    -- flight APIs). Server answers arrive a moment later and are added to this report.
    Test("Game data probe", function()
        local ids = {
            { 84146, "Red Bag Blues (Forever, in the game)" },
            { 93269, "Top of the Post (Forever's Mount Hyjal)" },
            { 79976, "This Must Be The Place (sleeping bag)" },
            { 783, "A Threat Within (classic, in the game)" },
            { 81731, "Duskwood Mission II (Season of Discovery)" },
            { 73, "Questie lists as not in the game" },
            { 908, "Questie lists as not in the game" },
            { 999990, "made-up quest id" },
        }
        local function list(tbl)
            local out = {}
            if type(tbl) == "table" then for k, v in pairs(tbl) do if type(v) == "function" then table.insert(out, k) end end end
            table.sort(out)
            return table.concat(out, ", ")
        end
        local function dump(v, depth)
            depth = depth or 0
            if type(v) ~= "table" then return tostring(v) end
            if depth > 2 then return "{...}" end
            local parts = {}
            for k, x in pairs(v) do table.insert(parts, tostring(k) .. "=" .. dump(x, depth + 1)) end
            table.sort(parts)
            return "{" .. table.concat(parts, ", ") .. "}"
        end
        local quests = {}
        local server = {}
        local probe = { apis = {
            C_QuestLine = list(C_QuestLine), C_QuestInfoSystem = list(C_QuestInfoSystem),
            RequestLoadQuestByID = C_QuestLog and C_QuestLog.RequestLoadQuestByID and "yes" or "no",
            GetTitleForQuestID = C_QuestLog and C_QuestLog.GetTitleForQuestID and "yes" or "no",
            HaveQuestData = HaveQuestData and "yes" or "no",
            GetAvailableQuests = C_GossipInfo and C_GossipInfo.GetAvailableQuests and "yes" or "no",
            GetPlayerFacing = GetPlayerFacing and tostring(GetPlayerFacing()) or "no",
            TakeTaxiNode = TakeTaxiNode and "yes" or "no",
            GetAllCompletedQuestIDs = C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs
                and (#(C_QuestLog.GetAllCompletedQuestIDs() or {}) .. " completed") or "no",
        }, quests = quests, server = server }
        for _, e in ipairs(ids) do
            local id = e[1]
            local r = { what = e[2] }
            r.haveData = HaveQuestData and HaveQuestData(id) or false
            r.title = C_QuestLog and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(id)
            if C_QuestLine and C_QuestLine.GetQuestLineInfo then
                local ok, info = pcall(C_QuestLine.GetQuestLineInfo, id)
                r.questLine = ok and dump(info) or ("error: " .. tostring(info))
                local lineId = ok and type(info) == "table" and info.questLineID
                if lineId and C_QuestLine.GetQuestLineQuests then
                    local ok2, qs = pcall(C_QuestLine.GetQuestLineQuests, lineId)
                    r.questLineQuests = ok2 and dump(qs) or ("error: " .. tostring(qs))
                end
            end
            if C_QuestInfoSystem and C_QuestInfoSystem.GetQuestClassification then
                local ok, c = pcall(C_QuestInfoSystem.GetQuestClassification, id)
                r.classification = ok and tostring(c) or ("error: " .. tostring(c))
            end
            quests[tostring(id)] = r
        end
        -- ask the server about each quest; answers are written into this report when they come
        if C_QuestLog and C_QuestLog.RequestLoadQuestByID then
            local f = CreateFrame("Frame")
            f:RegisterEvent("QUEST_DATA_LOAD_RESULT")
            f:SetScript("OnEvent", function(_, _, questId, success)
                server[tostring(questId)] = { success = success and true or false,
                    title = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(questId) }
            end)
            for _, e in ipairs(ids) do pcall(C_QuestLog.RequestLoadQuestByID, e[1]) end
            C_Timer.After(10, function() f:UnregisterAllEvents(); server.done = true end)
        end
        return probe
    end)

    -- 11. Window art: which game pictures this client has (for the window's look)
    Test("Window art", function()
        local probe = (QCB.frame or UIParent):CreateTexture(nil, "BACKGROUND")
        probe:Hide()
        local paths = {
            "Interface\\FrameGeneral\\UI-Background-Rock",
            "Interface\\FrameGeneral\\UI-Background-Marble",
            "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
            "Interface\\Glues\\LoadingScreens\\LoadScreenEasternKingdom",
            "Interface\\Glues\\LoadingScreens\\LoadScreenKalimdor",
            "Interface\\Glues\\LoadingScreens\\LoadScreenDireMaul",
            "Interface\\Glues\\LoadingScreens\\LoadScreenBlackrockDepths",
            "Interface\\Glues\\LoadingScreens\\LoadScreenBlackrockSpire",
            "Interface\\Glues\\LoadingScreens\\LoadScreenScholomance",
            "Interface\\Glues\\LoadingScreens\\LoadScreenStratholme",
            "Interface\\Glues\\LoadingScreens\\LoadScreenNaxxramas",
            "Interface\\Glues\\LoadingScreens\\LoadScreenMoltenCore",
            "Interface\\TalentFrame\\DruidFeralCombat-TopLeft",
            "Interface\\TalentFrame\\WarriorArms-TopLeft",
            "Interface\\Stationery\\StationeryTest1",
            "Interface\\QuestFrame\\QuestBG",
            "Interface\\ACHIEVEMENTFRAME\\UI-Achievement-Parchment-Horizontal",
            "Interface\\FrameGeneral\\UI-Background-Rock",
            "Interface\\This\\Does\\Not\\Exist",
        }
        local found = {}
        for _, p in ipairs(paths) do
            local id = GetFileIDFromPath and GetFileIDFromPath(p)
            table.insert(found, ("%s = %s"):format(p, GetFileIDFromPath and (id and ("file " .. id) or "missing") or "can't tell"))
        end
        local atlases = {}
        if C_Texture and C_Texture.GetAtlasInfo then
            for _, a in ipairs({ "QuestLog-main-background", "questlog-parchment", "UI-Frame-Neutral-PortraitWiderDisable",
                "talents-background-druid-feral", "_UI-Frame-Metal-EdgeTop", "Campaign-QuestLog-LoreBook" }) do
                table.insert(atlases, ("%s = %s"):format(a, C_Texture.GetAtlasInfo(a) and "yes" or "no"))
            end
        end
        return { heroArt = QCB.heroArtUsed, parchment = QCB.parchmentUsed, textures = found, atlases = atlases }
    end)

    -- Keys, attunements, Tier 0.5: what the game says about every quest of each chain, the items
    -- you hold, and other quests by the same names you have done (WoW Forever has its own copies)
    Test("Endgame progress", function()
        local J = QCB.Journey
        if not (J and J.ENDGAME and J.EndgameStatus) then return { note = "no journey" } end
        local done = {}
        if GetQuestsCompleted then
            local t = {}
            pcall(GetQuestsCompleted, t)
            done = t
        elseif C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
            for _, id in ipairs(C_QuestLog.GetAllCompletedQuestIDs() or {}) do done[id] = true end
        end
        local nDone = 0
        for _ in pairs(done) do nDone = nDone + 1 end
        local byName = {}
        for id in pairs(done) do
            local n = ns.DB.Quest.name and ns.DB.Quest.name(id)
            if type(n) == "string" then byName[n] = byName[n] or {}; table.insert(byName[n], id) end
        end
        local out = { completedQuests = nDone }
        for _, g in ipairs(J.ENDGAME) do
            local st = J.EndgameStatus(g.key) or {}
            local e = { item = g.item and (("%d: %d held (bags+bank)"):format(g.item, GetItemCount and GetItemCount(g.item, true) or -1)),
                final = st.final, done = st.done, have = st.have, total = st.total, next = st.next, blocked = st.blocked, chain = {} }
            for _, id in ipairs(st.chain or {}) do
                local n = QCB.QuestName(id)
                local others = {}
                for _, o in ipairs(byName[n] or {}) do if o ~= id then table.insert(others, o) end end
                table.insert(e.chain, ("%d %s: %s%s%s"):format(id, n, QCB.IsCompleted(id) and "done" or "not done",
                    QCB.IsOnQuest(id) and ", in log" or "", #others > 0 and (", same name done: " .. table.concat(others, " ")) or ""))
            end
            out[g.key] = e
        end
        return out
    end)

    report.passed, report.failed, report.unfinished = passed, failed, nil
    QuestweaverDB.selftest = report
    QCB.Print(("Self-test done: %d passed, %d failed. Type /reload so the results get saved.")
        :format(passed, failed))
    for _, t in ipairs(report.tests) do
        if not t.ok then QCB.Print("|cffff4040Failed:|r " .. t.name .. " - " .. tostring(t.error):match("^[^\n]*")) end
    end
end
