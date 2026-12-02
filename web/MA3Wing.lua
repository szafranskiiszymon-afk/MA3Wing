-- MA3 Wing sync: zapisuje pozycje faderow (2xx) i galek (3xx, 4xx) z aktualnej strony
-- do pliku tymczasowego, ktory czyta most MA3 Wing na tym samym laptopie.
-- Uruchom raz (klik na plugin w puli). Ponowne klikniecie = restart i zapis wszystkiego od nowa.

local COLUMNS = 15        -- ile kolumn executorow sprawdzac (x01..x15)
local PERIOD  = 0.1       -- co ile sekund sprawdzac zmiany
local ROWS = {200, 300, 400}
-- Konsola grandMA3 (albo gdy nie da sie zapisac pliku): dane ida przez siec komenda SendOSC.
local OSC_LINE  = 1       -- numer linii w Menu - In & Out - OSC, ktora wysyla (Send=Yes) do laptopa z mostem
local FORCE_NET = false   -- true = zawsze przez siec, nawet na onPC (do testu)

local function say(t) if Printf then Printf('MA3 Wing: ' .. t) else print('MA3 Wing: ' .. t) end end

local function stateFile()
    local dir = nil
    if os and os.getenv then dir = os.getenv('TEMP') or os.getenv('TMP') end
    return (dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-faders.txt'
end

local function faderValue(n)
    local ok, ex = pcall(GetExecutor, n)
    if not ok or ex == nil then return 0 end
    local ok2, v = pcall(function() return ex:GetFader({}) end)
    if ok2 and type(v) == 'number' then return v end
    return 0
end

local function pageNumber()
    local ok, _, page = pcall(GetExecutor, 201)
    if ok and page ~= nil then
        local ok2, no = pcall(function() return page.no end)
        if ok2 and tonumber(no) then return tonumber(no) end
    end
    return 1
end

-- bezpieczny odczyt wlasciwosci obiektu MA (rozne wersje: h.name / h.Name / h:Get('Name'))
local function prop(h, k)
    if h == nil then return nil end
    local K = k:sub(1,1):upper() .. k:sub(2)
    for _, key in ipairs({k, K}) do
        local ok, v = pcall(function() return h[key] end)
        if ok and v ~= nil and v ~= '' then return v end
    end
    local ok, v = pcall(function() return h:Get(K) end)
    if ok and v ~= nil and v ~= '' then return v end
    return nil
end

-- atrybuty pierwszego zaznaczonego urzadzenia:
-- { {grupa, nazwa, ladna nazwa, min, max, "channelset1;channelset2;..."}, ... }
local function children(h)
    if h == nil or type(h) == 'string' then return {} end
    local ok, c = pcall(function() return h:Children() end)
    if ok and type(c) == 'table' then return c end
    return {}
end
local uiDumped = false
local function clean(t) return (tostring(t or ''):gsub('[|=;~\r\n]', ' ')) end
local function logicalChannel(ui)
    local ok, u = pcall(GetUIChannel, ui)
    if not ok or u == nil then return nil end
    local lc = nil
    for _, k in ipairs({'logical_channel', 'logicalchannel', 'LogicalChannel'}) do
        local okk, v = pcall(function() return u[k] end)
        if okk and v ~= nil and type(v) ~= 'string' and type(v) ~= 'number' then lc = v; break end
    end
    if lc == nil and not uiDumped then
        uiDumped = true
        local keys = {}
        if type(u) == 'table' then for k, _ in pairs(u) do keys[#keys + 1] = tostring(k) end end
        say('nie znalazlem logical channel - pola UIChannel: ' .. table.concat(keys, ', '))
    end
    return lc
end
-- channel sety kanalu: kazda channel function (np. Gobo2, Gobo2WheelSpin) ma swoje sety.
-- Wynik: "funkcja~nazwa~dmx24;..." - iPad ustawia set przez: Attribute "X" At Absolute Decimal24 <dmx>
local function channelInfoRaw(lc)
    local sets, mn, mx = {}, nil, nil
    local cfMode, cfi = {}, 0
    local idx = 0      -- numer channel setu w calym kanale (jak w MA: At ChannelSet <nr> trzyma tryb kanalu)
    for _, cf in ipairs(children(lc)) do
        cfi = cfi + 1
        local fattr = tostring(prop(cf, 'attribute') or prop(cf, 'name') or '')
        if fattr == 'NoFeature' then idx = idx + #children(cf) end
        -- tryb funkcji: kanal glowny (mode master) w zakresie modefrom..modeto -> nazwa jego channel setu (np. "6 facet prism<>")
        local modeLbl = ''
        pcall(function()
            -- modemaster to nazwa kanalu DMX (np. "Main Module_EFFECTWHEEL"), szukamy go obok naszego kanalu
            local mm = prop(cf, 'modemaster')
            local mf, mt = tonumber(prop(cf, 'modefrom')), tonumber(prop(cf, 'modeto'))
            if mm == nil or not mf or not mt then return end
            mm = tostring(type(mm) == 'string' and mm or (prop(mm, 'name') or ''))
            if mm == '' then return end
            local mid = (mf + mt) / 2
            local dch = lc:Parent()
            local mode = dch and dch:Parent()
            for _, ch in ipairs(children(mode)) do
                if tostring(prop(ch, 'name') or '') == mm then
                    for _, l in ipairs(children(ch)) do
                        for _, f2 in ipairs(children(l)) do
                            for _, c in ipairs(children(f2)) do
                                local d1, d2 = tonumber(prop(c, 'dmxfrom')), tonumber(prop(c, 'dmxto'))
                                local nm = clean(prop(c, 'name') or '')
                                if d1 and d2 and nm ~= '' and nm ~= 'No Feature' and mid >= math.min(d1, d2) and mid <= math.max(d1, d2) then modeLbl = nm; return end
                            end
                        end
                    end
                end
            end
        end)
        cfMode[cfi] = modeLbl
        if fattr ~= 'NoFeature' then
            if mn == nil then
                mn = tonumber(prop(cf, 'physicalfrom')); mx = tonumber(prop(cf, 'physicalto'))
            end
            local slots = nil
            local okw, wh = pcall(function() return cf.wheel end)
            if okw and wh ~= nil and type(wh) ~= 'string' then slots = children(wh) end
            for _, cs in ipairs(children(cf)) do
                idx = idx + 1
                local n = clean(prop(cs, 'name')):gsub('^%s+', ''):gsub('%s+$', '')
                local img, rgba = '', ''
                local si = tonumber(prop(cs, 'wheelslotindex'))
                if slots and si and slots[si] then
                    img = tostring(prop(slots[si], 'mediafilename') or ''):gsub('\\', '/')
                    local c = tostring(prop(slots[si], 'imagergba') or '')
                    if c:match('^%x%x%x%x%x%x%x%x$') and c:upper() ~= 'FFFFFFFF' then rgba = c:sub(1, 6) end
                end
                local d1 = tonumber(prop(cs, 'dmxfrom')); local d2 = tonumber(prop(cs, 'dmxto'))
                if n ~= '' and n ~= 'No Feature' and d1 and d2 and #sets < 120 then
                    local d = math.floor((d1 + d2) / 2)
                    if d > 16777215 then d = 16777215 end
                    sets[#sets + 1] = clean(fattr) .. '~' .. n .. '~' .. d .. '~' .. clean(img) .. '~' .. rgba .. '~' .. idx .. '~' .. modeLbl:gsub('[~;|]', ' ')
                end
            end
        end
    end
    local f = function(v) if v == nil then return '' end return string.format('%g', v) end
    if mn ~= nil and mx ~= nil and mn > mx then mn, mx = mx, mn end
    -- lista funkcji kanalu (jak karty enkodera w MA): "nr0~atrybut~nazwa~tryb~od~do" rozdzielone ^
    local fns = {}
    for i, cf in ipairs(children(lc)) do
        local fa = tostring(prop(cf, 'attribute') or '')
        if fa ~= '' and fa ~= 'NoFeature' then
            local pretty = fa
            pcall(function()
                local ai = GetAttributeIndex(fa)
                local ad = ShowData().LivePatch.AttributeDefinitions.Attributes[ai + 1]
                local pr = ad and tostring(prop(ad, 'pretty') or '')
                if pr and pr ~= '' then pretty = pr end
            end)
            local ml = cfMode[i] or ''
            fns[#fns + 1] = (i - 1) .. '~' .. clean(fa) .. '~' .. clean(pretty):gsub('[~%^|;]', ' ') .. '~' .. ml:gsub('[~%^|;]', ' ') .. '~' ..
                f(tonumber(prop(cf, 'physicalfrom'))) .. '~' .. f(tonumber(prop(cf, 'physicalto')))
        end
    end
    return f(mn), f(mx), table.concat(sets, ';'), table.concat(fns, '^')
end
local csCache = {}
local function channelInfo(ui)
    local lc = logicalChannel(ui)
    if lc == nil then return '', '', '', '' end
    local okk, key = pcall(function() return lc:ToAddr() end)
    if okk and key and csCache[key] then local c = csCache[key]; return c[1], c[2], c[3], c[4] end
    local a, b, c, d = channelInfoRaw(lc)
    if okk and key then csCache[key] = {a, b, c, d} end
    return a, b, c, d
end
-- numery zaznaczonych urzadzen (w kolejnosci zaznaczenia), np. "101,102,121"
local function selectionList()
    local ids, seen = {}, {}
    local ok, idx = pcall(SelectionFirst)
    local guard = 0
    while ok and idx ~= nil and guard < 3000 do
        guard = guard + 1
        local oks, sub = pcall(GetSubfixture, idx)
        if oks and sub ~= nil then
            local fid = tonumber(prop(sub, 'fid'))
            if fid == nil then
                local fx = prop(sub, 'fixture')
                if fx ~= nil and type(fx) ~= 'string' then fid = tonumber(prop(fx, 'fid')) end
            end
            if fid and not seen[fid] then seen[fid] = true; ids[#ids + 1] = fid end
        end
        ok, idx = pcall(SelectionNext, idx)
    end
    return table.concat(ids, ',')
end
local function attrsOf(sf, onlyGroups)
    local list = {}
    local ok2, chans = pcall(GetUIChannels, sf)
    if not ok2 or type(chans) ~= 'table' then return list, 'none' end
    local seen = {}
    for _, ui in ipairs(chans) do
        local ok3, a = pcall(GetAttributeByUIChannel, ui)
        if ok3 and a ~= nil then
            local name = tostring(prop(a, 'name') or '')
            if name ~= '' and not seen[name] then
                seen[name] = true
                local pretty = tostring(prop(a, 'pretty') or name)
                local grp, fname = '', ''
                local feat = prop(a, 'feature')
                if type(feat) ~= 'string' and feat ~= nil then
                    fname = tostring(prop(feat, 'pretty') or prop(feat, 'name') or '')
                    local okp, par = pcall(function() return feat:Parent() end)
                    if okp and par ~= nil then grp = tostring(prop(par, 'name') or '') end
                end
                if onlyGroups == nil or onlyGroups[grp] or name:match('^Prism') then
                    local okc, mn, mx, sets, fns = pcall(channelInfo, ui)
                    if not okc then mn, mx, sets, fns = '', '', '', '' end
                    list[#list + 1] = { grp, name, pretty, mn, mx, sets, clean(fname), fns or '' }
                end
            end
        end
    end
    return list
end
local function attrList()
    local ok, sf = pcall(SelectionFirst)
    if not ok or sf == nil then return {}, 'none' end
    local list = attrsOf(sf)
    return list, tostring(sf) .. ':' .. #list
end
-- typy urzadzen w zaznaczeniu (do zakladki Gobo): { {name, fids={...}, attrs={...gobo...}}, ... }
local typeCache = {}
local function typeOf(sf)
    local okc, chans = pcall(GetUIChannels, sf)
    if not okc or type(chans) ~= 'table' or chans[1] == nil then return nil end
    local lc = logicalChannel(chans[1])
    if lc == nil then return nil end
    local h = lc
    for _ = 1, 12 do
        local okp, par = pcall(function() return h:Parent() end)
        if not okp or par == nil then break end
        h = par
        local okk, cls = pcall(function() return h:GetClass() end)
        if okk and cls == 'FixtureType' then
            local oka, addr = pcall(function() return h:ToAddr() end)
            return (oka and addr) or tostring(prop(h, 'name')), tostring(prop(h, 'name') or '?')
        end
    end
    return nil
end
local GOBO_GROUPS = { Gobo = true }
local function selectionTypes()
    local types, byKey = {}, {}
    local ok, idx = pcall(SelectionFirst)
    local guard = 0
    while ok and idx ~= nil and guard < 3000 do
        guard = guard + 1
        local key, name = typeOf(idx)
        if key then
            local t = byKey[key]
            if not t then
                if #types >= 6 then break end
                t = { name = name, fids = {}, sf = idx, key = key }
                byKey[key] = t; types[#types + 1] = t
            end
            local oks, sub = pcall(GetSubfixture, idx)
            local fid = oks and sub and tonumber(prop(sub, 'fid'))
            if fid then t.fids[#t.fids + 1] = fid end
        end
        ok, idx = pcall(SelectionNext, idx)
    end
    for _, t in ipairs(types) do
        if not typeCache[t.key] then typeCache[t.key] = attrsOf(t.sf, GOBO_GROUPS) end
        t.attrs = typeCache[t.key]
    end
    return types
end

-- nazwy i kolory (Appearance) obiektow pod executorami
local EXECS = {}
for _, base in ipairs({100, 200, 300, 400}) do for i = 1, COLUMNS do EXECS[#EXECS + 1] = base + i end end
for i = 1, 8 do EXECS[#EXECS + 1] = 190 + i; EXECS[#EXECS + 1] = 290 + i end   -- Xkeys

local dumped = false
local function firstNum(h, names)
    for _, n in ipairs(names) do
        local v = tonumber(prop(h, n))
        if v ~= nil then return v end
    end
    return nil
end
local function appearanceColor(obj)
    local ap = prop(obj, 'appearance')
    if ap == nil or type(ap) == 'string' or type(ap) == 'number' then return '' end
    local r = firstNum(ap, {'backr', 'back_r', 'colorr', 'r'})
    local g = firstNum(ap, {'backg', 'back_g', 'colorg', 'g'})
    local b = firstNum(ap, {'backb', 'back_b', 'colorb', 'b'})
    local a = firstNum(ap, {'backalpha', 'back_alpha', 'alpha', 'a'})
    if r == nil or g == nil or b == nil then
        if not dumped then
            dumped = true
            say('nie znam nazw kolorow Appearance - ponizej opis, przeslij zrzut:')
            pcall(function() ap:Dump() end)
        end
        return ''
    end
    if a ~= nil and a <= 0 then return '' end
    local m = math.max(r, g, b)
    local k = (m <= 1) and 255 or 1       -- 0..1 albo 0..255
    local function c(x) x = math.floor(x * k + 0.5); if x < 0 then x = 0 elseif x > 255 then x = 255 end; return x end
    return string.format('#%02x%02x%02x', c(r), c(g), c(b))
end
local function execInfo()
    local out, sig = {}, {}
    for _, n in ipairs(EXECS) do
        local name, col = '', ''
        local ok, ex = pcall(GetExecutor, n)
        if ok and ex ~= nil then
            local obj = prop(ex, 'object')
            if obj ~= nil and type(obj) ~= 'string' then
                name = clean(prop(obj, 'name'))
                col = appearanceColor(obj)
            end
            if name == '' then name = clean(prop(ex, 'name')) end
        end
        out[n] = name .. '|' .. col
        sig[#sig + 1] = out[n]
    end
    return out, table.concat(sig, ';')
end

-- zawartosc pul: grupy i presety (numer -> nazwa|kolor) + lista istniejacych numerow
local PRESET_POOLS = {2, 3, 4, 6, 21, 22, 23, 24, 25}    -- 2 Position, 3 Gobo, 4 Color, 6 Focus, 21-25 All 1-5
local POOL_MAX = 500
-- drugi sposob: bezposrednio z DataPool (gdy ObjectList nic nie zwraca)
local function viaDataPool(kind, t)
    local okd, dp = pcall(DataPool)
    if not okd or dp == nil then return {} end
    if kind == 'GRP' then return children(prop(dp, 'groups')) end
    local pp = prop(dp, 'presetpools')
    for _, pool in ipairs(children(pp)) do
        if tonumber(prop(pool, 'no')) == t then return children(pool) end
    end
    local ok, pool = pcall(function() return pp[t] end)
    if ok and pool ~= nil then return children(pool) end
    return {}
end
local poolCounts = {}
-- ===== presety Gobo: typ urzadzenia + obrazek slotu z zawartosci presetu (GetPresetData) =====
local fidToSf = nil
local function sfOfFid(fid)
    if fidToSf == nil or fidToSf[fid] == nil then
        fidToSf = {}
        local okc, cnt = pcall(GetSubfixtureCnt)
        cnt = (okc and tonumber(cnt)) or 0
        for i = 1, math.min(cnt, 5000) do
            local oks, sub = pcall(GetSubfixture, i)
            local f = oks and sub and tonumber(prop(sub, 'fid'))
            if f and fidToSf[f] == nil then fidToSf[f] = i end
        end
    end
    if fidToSf[fid] == nil then
        local ok, l = pcall(ObjectList, 'Fixture ' .. fid)
        if ok and type(l) == 'table' and l[1] ~= nil then fidToSf[fid] = l[1] end
    end
    return fidToSf[fid]
end
local slotCache = {}
local function slotFor(sf, attr, v)
    local key = tostring(sf) .. '|' .. attr .. '|' .. tostring(v)
    if slotCache[key] then return slotCache[key][1], slotCache[key][2], slotCache[key][3] end
    local img, setName, rgb = '', '', ''
    local okc, chans = pcall(GetUIChannels, sf)
    if okc and type(chans) == 'table' then
        for _, ui in ipairs(chans) do
            local oka, a = pcall(GetAttributeByUIChannel, ui)
            if oka and a and tostring(prop(a, 'name')) == attr then
                local lc = logicalChannel(ui)
                for _, cf in ipairs(children(lc)) do
                  if tostring(prop(cf, 'attribute') or '') ~= 'NoFeature' then
                    local okw, wh = pcall(function() return cf.wheel end)
                    local slots = (okw and wh ~= nil and type(wh) ~= 'string') and children(wh) or nil
                    for _, cs in ipairs(children(cf)) do
                        local d1, d2 = tonumber(prop(cs, 'dmxfrom')), tonumber(prop(cs, 'dmxto'))
                        local csn = tostring(prop(cs, 'name') or '')
                        if csn ~= 'No Feature' and d1 and d2 and v >= math.min(d1, d2) and v <= math.max(d1, d2) then
                            setName = clean(prop(cs, 'name'))
                            local si = tonumber(prop(cs, 'wheelslotindex'))
                            if slots and si and slots[si] then
                                img = tostring(prop(slots[si], 'mediafilename') or ''):gsub('\\', '/')
                                local c = tostring(prop(slots[si], 'imagergba') or '')
                                if c:match('^%x%x%x%x%x%x%x%x$') and c:upper() ~= 'FFFFFFFF' then rgb = c:sub(1, 6) end
                            end
                            break
                        end
                    end
                    if setName ~= '' then break end
                  end
                end
                break
            end
        end
    end
    slotCache[key] = {img, setName, rgb}
    return img, setName, rgb
end
local presetInfoCache = {}      -- [no] = "typ|fid|atrybut|obrazek|channelset"
local presetInfoQueue = 0
local presetInfoReported = false
local function presetInfo(p)
    local ok, d = pcall(GetPresetData, p, false, true)
    if not ok or type(d) ~= 'table' or type(d.by_fixtures) ~= 'table' then return '' end
    local fid, attrs = nil, nil
    for f, a in pairs(d.by_fixtures) do
        local n = tonumber(f)
        if n and (fid == nil or n < fid) then fid, attrs = n, a end
    end
    if not fid or type(attrs) ~= 'table' then return '' end
    local attr, v = nil, nil
    for name, val in pairs(attrs) do
        if type(val) == 'table' and type(val[1]) == 'table' and val[1].absolute_value ~= nil then
            if attr == nil or tostring(name):match('^Gobo%d$') then attr, v = tostring(name), tonumber(val[1].absolute_value) end
        end
    end
    local sf = sfOfFid(fid)
    local tname = ''
    if sf then local _, n = typeOf(sf); tname = n or '' end
    local img, setName = '', ''
    if sf and attr and v then img, setName = slotFor(sf, attr, v) end
    return clean(tname) .. '|' .. fid .. '|' .. clean(attr or '') .. '|' .. clean(img) .. '|' .. setName
end
-- presety koloru: kolor do kafelka na iPadzie (RGB / CMY / kolo kolorow)
local presetColorCache = {}
local function presetColor(p)
    local ok, d = pcall(GetPresetData, p, false, true)
    if not ok or type(d) ~= 'table' or type(d.by_fixtures) ~= 'table' then return '' end
    local fid, attrs, best = nil, nil, -1
    for f, a in pairs(d.by_fixtures) do
        local n = tonumber(f)
        if n and type(a) == 'table' then
            local sc = (a.ColorRGB_R and a.ColorRGB_G and a.ColorRGB_B) and 3 or ((a.ColorRGB_C or a.ColorSub_C) and 2) or (a.Color1 and 1) or 0
            if sc > best or (sc == best and n < fid) then fid, attrs, best = n, a, sc end
        end
    end
    if type(attrs) ~= 'table' then return '' end
    local v = {}
    for name, val in pairs(attrs) do
        if type(val) == 'table' and type(val[1]) == 'table' and val[1].absolute_value ~= nil then v[tostring(name)] = tonumber(val[1].absolute_value) end
    end
    local mx = 0
    for _, x in pairs(v) do if x and x > mx then mx = x end end
    local scale = (mx > 256 and 16777216) or (mx > 1.5 and 100) or 1      -- jedna skala dla calego presetu: 24-bit DMX / procent / 0..1
    local function n01(x) if x == nil then return nil end; return math.max(0, math.min(1, x / scale)) end
    local r, g, b = n01(v.ColorRGB_R), n01(v.ColorRGB_G), n01(v.ColorRGB_B)
    if not (r or g or b) then
        local c, m, y = n01(v.ColorRGB_C or v.ColorSub_C), n01(v.ColorRGB_M or v.ColorSub_M), n01(v.ColorRGB_Y or v.ColorSub_Y)
        if c or m or y then r, g, b = 1 - (c or 0), 1 - (m or 0), 1 - (y or 0) end
    end
    local name = ''
    if not (r or g or b) then
        local sf = sfOfFid(fid)
        for _, a in ipairs({'Color1', 'Color2', 'Color3'}) do
            if sf and v[a] then
                local _, sn, rgb = slotFor(sf, a, v[a])
                if rgb ~= '' then return rgb .. '|' .. clean(sn) end
                if name == '' then name = clean(sn) end
            end
        end
        if v.CTO or v.CTC or v.CTB then return 'ffd9a8|' end
        return '|' .. name
    end
    r, g, b = r or 0, g or 0, b or 0
    local w = n01(v.ColorRGB_W) or 0          -- biel dodaje jasnosci
    r, g, b = math.min(1, r + w * 0.6), math.min(1, g + w * 0.6), math.min(1, b + w * 0.6)
    return string.format('%02x%02x%02x', math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5)) .. '|'
end
local function poolScan()
    local out, keys = {}, {}
    local function scan(prefix, query, kind, t)
        local nums = {}
        local ok, list = pcall(ObjectList, query)
        if not ok or type(list) ~= 'table' or #list == 0 then list = viaDataPool(kind, t); ok = true end
        if ok and type(list) == 'table' then
            for _, h in ipairs(list) do
                local no = tonumber(prop(h, 'no'))
                if no then
                    nums[#nums + 1] = no
                    out[prefix .. no] = clean(prop(h, 'name')) .. '|' .. appearanceColor(h)
                    keys[#keys + 1] = prefix .. no
                    if prefix == 'PRE4.' then
                        if presetColorCache[no] == nil or (presetInfoQueue % 135) < 5 then
                            local okc, col = pcall(presetColor, h)
                            presetColorCache[no] = okc and col or ''
                        end
                        if presetColorCache[no] ~= '' then
                            out['PCOL4.' .. no] = presetColorCache[no]
                            keys[#keys + 1] = 'PCOL4.' .. no
                        end
                    end
                    if prefix == 'PRE3.' then
                        -- 20 presetow na skan: nowe od razu, znane odswiezane po kolei
                        presetInfoQueue = presetInfoQueue + 1
                        if presetInfoCache[no] == nil or (presetInfoQueue % 135) < 5 then
                            if presetInfoCache[no] == nil and presetInfoQueue > 400 then presetInfoQueue = 0 end
                            local okp, info = pcall(presetInfo, h)
                            presetInfoCache[no] = okp and info or ''
                        end
                        if presetInfoCache[no] ~= '' then
                            out['PINF3.' .. no] = presetInfoCache[no]
                            keys[#keys + 1] = 'PINF3.' .. no
                        end
                    end
                end
            end
        end
        table.sort(nums)
        poolCounts[prefix] = #nums
        out[prefix .. 'LIST'] = table.concat(nums, ',')
        keys[#keys + 1] = prefix .. 'LIST'
    end
    scan('GRP', 'Group 1 Thru ' .. POOL_MAX, 'GRP')
    for _, t in ipairs(PRESET_POOLS) do scan('PRE' .. t .. '.', 'Preset ' .. t .. '.1 Thru ' .. t .. '.' .. POOL_MAX, 'PRE', t) end
    if not presetInfoReported then
        presetInfoReported = true
        local typed, withImg = 0, 0
        for _, v in pairs(presetInfoCache) do
            local t, _, _, img = v:match('^([^|]*)|([^|]*)|([^|]*)|([^|]*)')
            if t and t ~= '' then typed = typed + 1 end
            if img and img ~= '' then withImg = withImg + 1 end
        end
        local cntOk = pcall(GetSubfixtureCnt)
        say(string.format('presety gobo: %d z typem urzadzenia, %d z obrazkiem (GetSubfixtureCnt %s)', typed, withImg, cntOk and 'OK' or 'brak'))
    end
    local sig = {}
    for _, k in ipairs(keys) do sig[#sig + 1] = k .. '=' .. out[k] end
    return out, keys, table.concat(sig, ';')
end

-- ===== Layouty: elementy (pozycja, rozmiar, nazwa, adres obiektu, kolor) =====
local function addrOf(h)
    if h == nil or type(h) == 'string' or type(h) == 'number' then return '' end
    local ok, a = pcall(function() return h:ToAddr() end)
    if ok and type(a) == 'string' and a ~= '' then return a end
    ok, a = pcall(ToAddr, h)
    if ok and type(a) == 'string' then return a end
    return ''
end
local layoutDumped = false
local layoutCount, elementCount = 0, 0
local function layoutScan()
    local out, keys = {}, {}
    local function put(k, v) out[k] = v; keys[#keys + 1] = k end
    local list = {}
    local ok, l = pcall(ObjectList, 'Layout 1 Thru 999')
    if ok and type(l) == 'table' and #l > 0 then list = l
    else
        local okd, dp = pcall(DataPool)
        if okd and dp ~= nil then list = children(prop(dp, 'layouts')) end
    end
    local nums = {}
    elementCount = 0
    for _, lay in ipairs(list) do
        local no = tonumber(prop(lay, 'no'))
        if no then
            nums[#nums + 1] = no
            put('LAY' .. no, clean(prop(lay, 'name')) .. '|' .. appearanceColor(lay))
            local en = 0
            for _, e in ipairs(children(lay)) do
                if not layoutDumped then
                    -- diagnostyka: pelny opis pierwszego elementu, zeby poznac nazwy pozycji/rozmiaru
                    layoutDumped = true
                    say('opis pierwszego elementu layoutu ' .. no .. ' (przeslij zrzut):')
                    pcall(function() e:Dump() end)
                end
                local x = firstNum(e, {'posx', 'positionx', 'x'})
                local y = firstNum(e, {'posy', 'positiony', 'y'})
                if x == nil or y == nil then
                    -- brak pozycji: element pomijamy
                else
                    local w = firstNum(e, {'positionw', 'width', 'sizew', 'w'}) or 1
                    local hh = firstNum(e, {'positionh', 'height', 'sizeh', 'h'}) or 1
                    local obj = prop(e, 'object')
                    if type(obj) == 'string' or type(obj) == 'number' then obj = nil end
                    local addr = addrOf(obj)
                    local label = prop(e, 'name')
                    if (label == nil or label == '') and obj ~= nil then label = prop(obj, 'name') end
                    local col = appearanceColor(e)
                    if col == '' and obj ~= nil then col = appearanceColor(obj) end
                    en = en + 1
                    put('LAYEL' .. no .. '.' .. en, string.format('%g|%g|%g|%g|%s|%s|%s', x, y, w, hh, clean(label), clean(addr), col))
                end
            end
            put('LAYN' .. no, tostring(en))
            elementCount = elementCount + en
        end
    end
    table.sort(nums)
    layoutCount = #nums
    put('LAYLIST', table.concat(nums, ','))
    local sig = {}
    for _, k in ipairs(keys) do sig[#sig + 1] = k .. '=' .. out[k] end
    return out, keys, table.concat(sig, ';')
end

-- tekst w linii komend MA (nazwa wlasciwosci rozni sie miedzy wersjami - probujemy kilku)
local cmdProp = nil
local function cmdLine()
    local ok, co = pcall(CmdObj)
    if not ok or co == nil then return nil end
    local names = cmdProp and {cmdProp} or {'cmdtext', 'text', 'cmdline', 'input', 'commandline', 'edittext'}
    for _, n in ipairs(names) do
        local ok2, v = pcall(function() return co[n] end)
        if ok2 and type(v) == 'string' then cmdProp = n; return v end
    end
    return nil
end

-- ===== linia komend z iPada -> linia komend onPC (tylko podglad; komenda idzie przez OSC) =====
local function cmdlineFile()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    return (dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-cmdline.txt'
end
local mirrorMethod, mirrorFailed, mirrorAnnounced = nil, false, false
local clearKey = nil
-- aktualny tekst w linii komend MA
local function cmdText()
    local ok, co = pcall(CmdObj)
    if not ok or co == nil then return nil end
    for _, p in ipairs({'CmdText', 'cmdtext'}) do
        local okv, v = pcall(function() return co[p] end)
        if okv and type(v) == 'string' then return v end
    end
    return nil
end
-- wpisanie znakow wewnatrz MA (Keyboard), na chwile bez skrotow klawiszowych
local function typeChars(s)
    if s == '' then return end
    local sc, prev = nil, nil
    pcall(function() sc = CurrentProfile().KeyboardShortCuts; prev = sc.KeyboardShortcutsActive end)
    pcall(function() FindBestFocus(GetDisplayByIndex(1).CmdLineSection) end)
    if sc then pcall(function() sc.KeyboardShortcutsActive = false end) end
    for i = 1, #s do pcall(Keyboard, 1, 'char', s:sub(i, i)) end
    if sc and prev ~= nil then pcall(function() sc.KeyboardShortcutsActive = prev end) end
end
local function pressKey(k)
    pcall(Keyboard, 1, 'press', k); pcall(Keyboard, 1, 'release', k)
end
-- czyszczenie linii komend: Esc (nazwe klawisza trzeba odgadnac), w razie potrzeby Backspace
local function clearLine()
    local cur = cmdText()
    if cur == nil or cur == '' then return true end
    pcall(function() FindBestFocus(GetDisplayByIndex(1).CmdLineSection) end)
    local tries = clearKey and {clearKey} or {'Escape', 'Esc', 'ESCAPE', 'escape', 'Backspace', 'BackSpace', 'Back'}
    for _, k in ipairs(tries) do
        if k:lower():find('back') then
            for _ = 1, #cur do pressKey(k) end
        else
            pressKey(k)
        end
        coroutine.yield(0.05)
        local now = cmdText()
        if now == '' then clearKey = k; return true end
    end
    return false
end
local function setCmdLine(text)
    if mirrorFailed then return end
    if type(Keyboard) ~= 'function' then mirrorFailed = true; say('brak funkcji Keyboard - podglad linii komend wylaczony'); return end
    local cur = cmdText()
    if cur == nil then mirrorFailed = true; say('nie moge odczytac CmdObj().CmdText - podglad linii komend wylaczony'); return end
    if cur == text then return end
    if text:sub(1, #cur) == cur then
        typeChars(text:sub(#cur + 1))
    else
        if not clearLine() then
            say('nie umiem wyczyscic linii komend (sprobowano Escape/Backspace) - przeslij zrzut')
            mirrorFailed = true
            return
        end
        typeChars(text)
    end
    coroutine.yield(0.05)
    local now = cmdText()
    if not mirrorAnnounced and text ~= '' then
        mirrorAnnounced = true
        if now == text then say('podglad linii komend z iPada: OK' .. (clearKey and (' (czyszczenie: ' .. clearKey .. ')') or ''))
        else say('podglad linii komend: wpisalem "' .. text .. '", MA pokazuje "' .. tostring(now) .. '"') end
    end
end
-- Esc z iPada: plik MA3Wing-esc.txt zmienia zawartosc -> naciskamy Esc w MA (zamyka okna / pop-upy)
local lastEsc = nil
local function escTick()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-esc.txt', 'r')
    if not f then return end
    local t = f:read('*a') or ''
    f:close()
    if lastEsc == nil then lastEsc = t; return end      -- stary stan z poprzedniej sesji - ignoruj
    if t ~= lastEsc then
        lastEsc = t
        local k = clearKey or 'Escape'
        pcall(Keyboard, 1, 'press', k); pcall(Keyboard, 1, 'release', k)
    end
end
-- ===== enkodery z iPada (v41): zmiana wartosci w AKTYWNEJ funkcji kanalu, jak enkoder w MA =====
-- iPad przysyla sumy na atrybut: "sesja|Atrybut=suma;Atrybut=suma" (plik MA3Wing-enc.txt albo zmienna MA3W_ENC)
local encLast, encSid = nil, nil
local function encApply(attr, delta)
    if delta == 0 then return end
    local done, any, plain = 0, false, false
    local ok, idx = pcall(SelectionFirst)
    local guard = 0
    while ok and idx ~= nil and guard < 2000 do
        guard = guard + 1
        local okc, chans = pcall(GetUIChannels, idx)
        if okc and type(chans) == 'table' then
            for _, ui in ipairs(chans) do
                local oka, a = pcall(GetAttributeByUIChannel, ui)
                if oka and a and tostring(prop(a, 'name')) == attr then
                    any = true
                    local okp, p = pcall(GetProgPhaser, ui, false)
                    local st = okp and type(p) == 'table' and p[1] or nil
                    -- tylko gdy aktywna jest dalsza funkcja (obrot, strobe...): wartosc w procentach tej funkcji (0..100).
                    -- Pierwsza funkcja kanalu: zwykla komenda jak dotad (te same jednostki co w MA).
                    if type(st) == 'table' and st.absolute ~= nil and (st.channel_function or 0) > 0 then
                        local cf = st.channel_function
                        local v = math.max(0, math.min(100, st.absolute + delta))
                        if pcall(SetProgPhaserValue, ui, 0, { absolute = v, channel_function = cf }) then done = done + 1 end
                    else
                        plain = true
                    end
                    break
                end
            end
        end
        ok, idx = pcall(SelectionNext, idx)
    end
    -- atrybut jeszcze nieaktywny w programatorze: zwykla komenda (pierwszy ruch), potem juz po funkcji
    if (done == 0 and any) or plain then
        pcall(Cmd, string.format('Attribute "%s" At %s %s', attr, delta > 0 and '+' or '-', tostring(math.abs(delta))))
    end
end
local function encParse(t)
    local sid, rest = t:match('^([^|]*)|(.*)$')
    if not sid then return nil, {} end
    local m = {}
    for k, v in rest:gmatch('([^=;]+)=([^;]+)') do m[k] = tonumber(v) end
    return sid, m
end
local function encFeed(t)
    if t == nil or t == '' then return end
    local sid, m = encParse(t)
    if not sid then return end
    if encLast == nil then encLast, encSid = m, sid; return end     -- start wtyczki: stan bazowy
    local base = (sid == encSid) and encLast or {}                   -- nowa sesja iPada: sumy od zera
    for k, v in pairs(m) do
        local d = v - (base[k] or 0)
        if math.abs(d) > 1e-6 then pcall(encApply, k, d) end
    end
    encLast, encSid = m, sid
end
local lastEncFile = nil
local function encTick()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-enc.txt', 'r')
    if f then
        local t = f:read('*a') or ''
        f:close()
        if t ~= lastEncFile then lastEncFile = t; encFeed(t) end
    end
end
-- wybor funkcji kanalu z iPada (karty enkodera): "seq|Atrybut|nr0"
local function fnApply(attr, cf, val)
    local ok, idx = pcall(SelectionFirst)
    local guard, done = 0, 0
    while ok and idx ~= nil and guard < 2000 do
        guard = guard + 1
        local okc, chans = pcall(GetUIChannels, idx)
        if okc and type(chans) == 'table' then
            for _, ui in ipairs(chans) do
                local oka, a = pcall(GetAttributeByUIChannel, ui)
                if oka and a and tostring(prop(a, 'name')) == attr then
                    local lc = logicalChannel(ui)
                    local f = lc and children(lc)[cf + 1]
                    if f then
                        local okp, p = pcall(GetProgPhaser, ui, false)
                        local st = okp and type(p) == 'table' and p[1] or nil
                        if val ~= nil or not (type(st) == 'table' and st.channel_function == cf) then
                            -- wartosci w procentach funkcji (0..100); bez wartosci: srodek (dla obrotu zwykle okolice stop)
                            local v = math.max(0, math.min(100, val or 50))
                            if pcall(SetProgPhaserValue, ui, 0, { absolute = v, channel_function = cf }) then done = done + 1 end
                        end
                    end
                    break
                end
            end
        end
        ok, idx = pcall(SelectionNext, idx)
    end
end
local lastFn = nil
local function fnFeed(t)
    if t == nil or t == '' or t == lastFn then return end
    local first = (lastFn == nil)
    lastFn = t
    if first then return end
    local _, attr, cf, rest = t:match('^([^|]*)|([^|]+)|(%-?%d+)(.*)$')
    local val = rest and tonumber((rest:gsub('^|', '')))
    if attr then pcall(fnApply, attr, tonumber(cf), val) end
end
local function fnTick()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-encfn.txt', 'r')
    if f then local t = f:read('*a') or ''; f:close(); fnFeed(t) end
end
-- ===== okno egzekutora z iPada (v41): Edit + egzekutor -> funkcje przyciskow i cue lista =====
-- iPad prosi: "seq|<nr egzekutora>" (plik MA3Wing-seq.txt albo zmienna MA3W_SEQ); 0 = zamkniete okno
local seqReq, SEQL, seqSig, seqNow, seqDumped = 0, {}, '', false, nil
local function fmtT(v)
    local n = tonumber(v)
    if n then return string.format('%g', n) end
    return tostring(v or ''):gsub('[|;]', ' ')
end
local function seqBuild()
    local L = {}
    if seqReq <= 0 then return L, 'none' end
    local ok, ex = pcall(GetExecutor, seqReq)
    if not ok or ex == nil then L[#L + 1] = {'EXI', seqReq .. '|||||'}; return L, 'noexec' .. seqReq end
    local obj = prop(ex, 'object')
    local otype, ono, oname = '', '', ''
    if obj ~= nil and type(obj) ~= 'string' then
        otype = tostring(prop(obj, 'type') or ''); ono = tostring(prop(obj, 'no') or ''); oname = clean(prop(obj, 'name'))
        if otype == '' then otype = tostring(obj):match('^(%a+)') or '' end
    end
    L[#L + 1] = {'EXI', table.concat({seqReq, clean(prop(ex, 'name')), otype, ono, oname,
        clean(prop(ex, 'keypress')), clean(prop(ex, 'fader')), clean(prop(ex, 'encoder'))}, '|')}
    local n = 0
    if otype == 'Sequence' then
        local cur = prop(obj, 'currentcue')
        local curno = (cur ~= nil and type(cur) ~= 'string') and tonumber(prop(cur, 'no')) or nil
        local dump = {}
        for _, c in ipairs(children(obj)) do
            local no = tonumber(prop(c, 'no'))
            local cname = tostring(prop(c, 'name') or '')
            dump[#dump + 1] = tostring(prop(c, 'no')) .. ' | ' .. cname .. ' | ' .. tostring(prop(c, 'index'))
            local isOff = cname:lower():find('offcue') ~= nil or cname:lower() == 'off cue'
            if (no and no > 0) or isOff then
                local part = children(c)[1]
                n = n + 1
                L[#L + 1] = {'CUE' .. n, table.concat({isOff and 'Off' or string.format('%g', no / 1000), clean(prop(c, 'name')),
                    fmtT(prop(part, 'cueinfade')), fmtT(prop(part, 'cueindelay')), clean(prop(c, 'trigtype') or ''), fmtT(prop(c, 'trigtime'))}, '|')}
            end
        end
        L[#L + 1] = {'CUECUR', curno and string.format('%g', curno / 1000) or ''}
        if seqDumped ~= seqReq then     -- jednorazowo: lista cue tej sekwencji do pliku (diagnostyka OffCue)
            seqDumped = seqReq
            pcall(function()
                local f = io.open([[C:\Users\szafr\OneDrive\Desktop\MA3\MA3Wing-seqdump.txt]], 'w')
                if f then f:write('exec ', seqReq, ' ', tostring(obj), '\n', table.concat(dump, '\n'), '\n'); f:close() end
            end)
        end
    end
    L[#L + 1] = {'CUEN', n}
    local sg = {}
    for _, kv in ipairs(L) do sg[#sg + 1] = kv[1] .. '=' .. kv[2] end
    return L, table.concat(sg, ';')
end
local lastSeqT = nil
local function seqFeed(t)
    if t == nil or t == lastSeqT then return end
    lastSeqT = t
    local n = tonumber(t:match('(%d+)%s*$'))
    seqReq = n or 0
    seqNow = true          -- zbuduj od razu, nie czekaj na kolejny cykl
end
local function seqTick()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-seq.txt', 'r')
    if f then local t = f:read('*a') or ''; f:close(); seqFeed(t) end
end
-- awaryjna kolejka komend z mostu (gdy onPC nie odbiera OSC): "nr<TAB>komenda" w MA3Wing-cmdq.txt
local cmdqLast = nil
local function cmdqTick()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-cmdq.txt', 'r')
    if not f then return end
    local t = f:read('*a') or ''
    f:close()
    local maxSeq = cmdqLast or -1
    for line in t:gmatch('[^\r\n]+') do
        local n, c = line:match('^(%d+)\t(.+)$')
        n = tonumber(n)
        if n and c then
            if cmdqLast ~= nil and n > cmdqLast then pcall(Cmd, c) end
            if n > maxSeq then maxSeq = n end
        end
    end
    cmdqLast = maxSeq      -- przy starcie wtyczki: tylko zapamietaj, nie wykonuj starych
end
-- ===== XYZ (v41): przygotowanie show pod "wszystkie urzadzenia w jeden punkt" =====
-- iPad prosi: "seq|scan" | "seq|on" | "seq|line|x0|x1|y|z|floor" | "seq|undo" (plik MA3Wing-xyz.txt albo zmienna MA3W_XYZ)
-- scan tylko czyta; on / line / undo zmieniaja patch (iPad pyta o potwierdzenie)
local XYZL, xyzSig, xyzNow, xyzCmd, xyzUndo, xyzMsg, xyzDumped = {}, '', false, nil, nil, '', false
local function propNames(h)
    local t = {}
    local okc, n = pcall(function() return h:PropertyCount() end)
    if okc and tonumber(n) then
        for i = 0, n - 1 do
            local ok, nm = pcall(function() return h:PropertyName(i) end)
            if ok and nm then t[#t + 1] = tostring(nm) end
        end
    end
    return t
end
local function findProp(h, pats)
    local names = propNames(h)
    for _, p in ipairs(pats) do
        for _, nm in ipairs(names) do if nm:lower():gsub('[%s_]', '') == p then return nm end end
    end
    return nil
end
local function getP(h, nm)
    local ok, v = pcall(function() return h:Get(nm) end)
    if ok and v ~= nil then return v end
    return prop(h, nm)
end
local function same(now, v)
    if now == nil then return false end
    if tostring(now) == tostring(v) then return true end
    local a, b = tonumber(now), tonumber(v)
    return a ~= nil and b ~= nil and a == b
end
local function setP(h, nm, v, addr)
    if pcall(function() h:Set(nm, v) end) and same(getP(h, nm), v) then return true end
    if addr then pcall(Cmd, string.format('Set %s Property "%s" "%s"', addr, nm, tostring(v))) end
    return same(getP(h, nm), v)
end
local function isYes(v)
    local s = tostring(v or ''):lower()
    return s == 'yes' or s == 'true' or s == '1' or s == 'on'
end
-- XYZ w trybie DMX: MA trzyma to jako true/false, probujemy kilka zapisow i sprawdzamy odczytem
local function setYes(h, nm, addr)
    for _, v in ipairs({true, 'Yes', 'true', 1}) do
        pcall(function() h:Set(nm, v) end)
        if isYes(getP(h, nm)) then return true end
    end
    if addr then
        for _, v in ipairs({'Yes', 'true', '1'}) do
            pcall(Cmd, string.format('Set %s Property "%s" "%s"', addr, nm, v))
            if isYes(getP(h, nm)) then return true end
        end
    end
    return false
end
-- tryb DMX i typ urzadzenia (rodzic kanalu logicznego)
local function modeOf(sf)
    local okc, chans = pcall(GetUIChannels, sf)
    if not okc or type(chans) ~= 'table' or chans[1] == nil then return nil end
    local h = logicalChannel(chans[1])
    local mode = nil
    for _ = 1, 12 do
        if h == nil then break end
        local okp, par = pcall(function() return h:Parent() end)
        if not okp or par == nil then break end
        h = par
        local okk, cls = pcall(function() return h:GetClass() end)
        if okk and cls == 'DMXMode' then mode = h end
        if okk and cls == 'FixtureType' then return mode, h end
    end
    return mode, nil
end
-- zaznaczone urzadzenia (pelne urzadzenia, bez powtorzen)
local function xyzSelection()
    local list, seen = {}, {}
    local ok, idx = pcall(SelectionFirst)
    local guard = 0
    while ok and idx ~= nil and guard < 3000 do
        guard = guard + 1
        local oks, sub = pcall(GetSubfixture, idx)
        local fid = oks and sub and tonumber(prop(sub, 'fid'))
        local fix = sub
        -- komorka urzadzenia wielokomorkowego: pozycja jest w urzadzeniu-rodzicu
        if sub and fid == nil then
            local okp, par = pcall(function() return sub:Parent() end)
            if okp and par and tonumber(prop(par, 'fid')) then fix = par; fid = tonumber(prop(par, 'fid')) end
        end
        if fix and not seen[fix] then
            seen[fix] = true
            local mode, ft = modeOf(idx)
            list[#list + 1] = { idx = idx, fix = fix, fid = fid, mode = mode, ft = ft }
        end
        ok, idx = pcall(SelectionNext, idx)
    end
    return list
end
local POSP = { x = {'posx', 'positionx'}, y = {'posy', 'positiony'}, z = {'posz', 'positionz'},
               rx = {'rotx', 'rotationx'}, ry = {'roty', 'rotationy'}, rz = {'rotz', 'rotationz'} }
local function posNames(fix)
    local r = {}
    for k, pats in pairs(POSP) do r[k] = findProp(fix, pats) end
    return r
end
local function addrOf(h) local ok, a = pcall(function() return h:ToAddr() end); return ok and a or nil end
local function xyzDump(sel)
    if xyzDumped or #sel == 0 then return end
    xyzDumped = true
    pcall(function()
        local f = io.open([[C:\Users\szafr\OneDrive\Desktop\MA3\MA3Wing-xyzdump.txt]], 'w')
        if not f then return end
        local s = sel[1]
        local function dumpObj(title, h)
            f:write('== ', title, ' ', tostring(h and addrOf(h)), '\n')
            if h == nil then return end
            for _, nm in ipairs(propNames(h)) do f:write(nm, ' = ', tostring(getP(h, nm)), '\n') end
        end
        dumpObj('fixture', s.fix); dumpObj('mode', s.mode); dumpObj('type', s.ft)
        f:close()
    end)
end
local function xyzExec(c, sel)
    local verb = c[1]
    if verb == 'on' then
        local done, fail, seenM = 0, 0, {}
        for _, s in ipairs(sel) do
            if s.mode and not seenM[s.mode] then
                seenM[s.mode] = true
                local nm = findProp(s.mode, {'xyz', 'usexyz', 'activatexyz'})
                fail = fail + 1   -- v41: bez zapisu do typu urzadzenia na zywo (podejrzenie crasha onPC 02.12 13:18)
            end
        end
        if fail > 0 then
            xyzMsg = 'MA nie pozwolilo wlaczyc XYZ z wtyczki (' .. fail .. ' tryb.) - wlacz recznie w Patch'
        else
            xyzMsg = string.format('XYZ wlaczone w %d trybach DMX', done)
        end
    elseif verb == 'line' then
        local x0, x1, y, z, floor = tonumber(c[2]) or -4, tonumber(c[3]) or 4, tonumber(c[4]) or 0, tonumber(c[5]) or 5, c[6] == '1'
        table.sort(sel, function(a, b) return (a.fid or 0) < (b.fid or 0) end)
        local undo, n, ok = {}, #sel, 0
        for i, s in ipairs(sel) do
            local pn = posNames(s.fix)
            if pn.x and pn.y and pn.z then
                local u = { fix = s.fix, addr = addrOf(s.fix), v = {} }
                for k, nm in pairs(pn) do u.v[nm] = getP(s.fix, nm) end
                undo[#undo + 1] = u
                local x = n > 1 and (x0 + (x1 - x0) * (i - 1) / (n - 1)) or (x0 + x1) / 2
                local a = u.addr
                local good = setP(s.fix, pn.x, string.format('%.2f', x), a)
                good = setP(s.fix, pn.y, string.format('%.2f', y), a) and good
                good = setP(s.fix, pn.z, string.format('%.2f', z), a) and good
                if pn.rx then setP(s.fix, pn.rx, floor and '180' or '0', a) end
                if good then ok = ok + 1 end
            end
        end
        xyzUndo = undo
        xyzMsg = string.format('rozstawiono %d z %d urzadzen', ok, n)
    elseif verb == 'undo' then
        local n = 0
        for _, u in ipairs(xyzUndo or {}) do
            for nm, v in pairs(u.v) do setP(u.fix, nm, tostring(v), u.addr) end
            n = n + 1
        end
        xyzUndo = nil
        xyzMsg = 'przywrocono pozycje ' .. n .. ' urzadzen'
    end
end
local function xyzBuild()
    local sel = xyzSelection()
    xyzDump(sel)
    if xyzCmd then local c = xyzCmd; xyzCmd = nil; local ok, err = pcall(xyzExec, c, sel); if not ok then xyzMsg = 'blad: ' .. tostring(err) end end
    local modes, on, seenM, zero, pts, xyzName = 0, 0, {}, 0, {}, ''
    for i, s in ipairs(sel) do
        if s.mode and not seenM[s.mode] then
            seenM[s.mode] = true; modes = modes + 1
            local nm = findProp(s.mode, {'xyz', 'usexyz', 'activatexyz'})
            if nm then xyzName = nm; if isYes(getP(s.mode, nm)) then on = on + 1 end end
        end
        local pn = posNames(s.fix)
        local x, y, z = tonumber(pn.x and getP(s.fix, pn.x)) or 0, tonumber(pn.y and getP(s.fix, pn.y)) or 0, tonumber(pn.z and getP(s.fix, pn.z)) or 0
        if x == 0 and y == 0 and z == 0 then zero = zero + 1 end
        if i <= 80 then pts[#pts + 1] = string.format('%s:%.2f:%.2f:%.2f', tostring(s.fid or '?'), x, y, z) end
    end
    local L = {
        {'XYZS', table.concat({#sel, modes, on, zero, xyzName ~= '' and 1 or 0, xyzUndo and 1 or 0, clean(xyzMsg)}, '|')},
        {'XYZP', table.concat(pts, ';')},
    }
    local sg = {}
    for _, kv in ipairs(L) do sg[#sg + 1] = kv[1] .. '=' .. kv[2] end
    return L, table.concat(sg, ';')
end
local lastXyzT = nil
local function xyzFeed(t)
    if t == nil or t == '' or t == lastXyzT then return end
    local first = (lastXyzT == nil)
    lastXyzT = t
    local parts = {}
    for p in (t .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
    table.remove(parts, 1)                     -- numer zadania
    if parts[1] == 'scan' then xyzNow = true
    elseif not first and (parts[1] == 'on' or parts[1] == 'line' or parts[1] == 'undo') then xyzCmd = parts; xyzNow = true end
end
local function xyzTick()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-xyz.txt', 'r')
    if f then local t = f:read('*a') or ''; f:close(); xyzFeed(t) end
end
local lastMirror = nil
-- konsola: linia komend i Esc z iPada przychodza jako zmienne uzytkownika (SetUserVariable przez OSC)
local function userVar(n)
    local ok, v = pcall(function() return GetVar(UserVars(), n) end)
    if ok and v ~= nil then return tostring(v) end
    return nil
end
local function pdec(t) return (t:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end)) end
local lastVarCl, lastVarEsc, lastVarEnc = nil, nil, nil
local function varTick()
    local e = userVar('MA3W_ESC')
    if e ~= nil and e ~= lastVarEsc then
        if lastVarEsc ~= nil then local k = clearKey or 'Escape'; pcall(Keyboard, 1, 'press', k); pcall(Keyboard, 1, 'release', k) end
        lastVarEsc = e
    end
    local xv = userVar('MA3W_XYZ')
    if xv ~= nil then xyzFeed(pdec(xv)) end
    local sv = userVar('MA3W_SEQ')
    if sv ~= nil then seqFeed(pdec(sv)) end
    local fv = userVar('MA3W_ENCFN')
    if fv ~= nil then fnFeed(pdec(fv)) end
    local en = userVar('MA3W_ENC')
    if en ~= nil and en ~= lastVarEnc then lastVarEnc = en; encFeed(pdec(en)) end
    local c = userVar('MA3W_CL')
    if c ~= nil and c ~= lastVarCl then
        local first = (lastVarCl == nil)
        lastVarCl = c
        if not first then
            local ok, err = pcall(setCmdLine, pdec(c))
            if not ok then say('linia komend: ' .. tostring(err)); mirrorFailed = true end
        end
    end
end
local function mirrorTick()
    local f = io.open(cmdlineFile(), 'r')
    if not f then return end
    local t = f:read('*a') or ''
    f:close()
    t = t:gsub('[\r\n]', '')
    if t ~= lastMirror then
        lastMirror = t
        local ok, err = pcall(setCmdLine, t)
        if not ok then say('linia komend: ' .. tostring(err)); mirrorFailed = true end
    end
end

-- wszystkie dane jako lista {klucz, wartosc}
local function stateLines(page, vals, attrs, execs, cmd, pools, poolKeys, lays, layKeys, sel, types)
    local L = {}
    local function put(k, v) L[#L + 1] = {k, tostring(v)} end
    for _, base in ipairs(ROWS) do
        for i = 1, COLUMNS do local n = base + i; put('/Page' .. page .. '/Fader' .. n, vals[n] or 0) end
    end
    for _, n in ipairs(EXECS) do if execs and execs[n] then put('EXEC' .. n, execs[n]) end end
    if cmd ~= nil then put('CMDLINE', clean(cmd)) end
    for _, kv in ipairs(SEQL) do put(kv[1], kv[2]) end
    for _, kv in ipairs(XYZL) do put(kv[1], kv[2]) end
    if pools and poolKeys then for _, k in ipairs(poolKeys) do put(k, pools[k]) end end
    if lays and layKeys then for _, k in ipairs(layKeys) do put(k, lays[k]) end end
    if sel ~= nil then put('SEL', sel) end
    if types ~= nil then
        put('TYPEN', #types)
        for i, t in ipairs(types) do
            put('TYPE' .. i, clean(t.name) .. '|' .. table.concat(t.fids, ','))
            put('TATTRN' .. i, #t.attrs)
            for j, a in ipairs(t.attrs) do
                put('TATTR' .. i .. '.' .. j, a[1] .. '|' .. a[2] .. '|' .. a[3] .. '|' .. (a[4] or '') .. '|' .. (a[5] or '') .. '|' .. (a[6] or ''))
            end
        end
    end
    attrs = attrs or {}
    put('CAP', 'enc')
    put('ATTRN', #attrs)
    for i, a in ipairs(attrs) do
        put('ATTR' .. i, a[1] .. '|' .. a[2] .. '|' .. a[3] .. '|' .. (a[4] or '') .. '|' .. (a[5] or '') .. '|' .. (a[6] or '') .. '|' .. (a[7] or '') .. '|' .. (a[8] or ''))
    end
    return L
end
local function writeState(file, ...)
    local f, err = io.open(file, 'w')
    if not f then return false, err end
    for _, kv in ipairs(stateLines(...)) do f:write(kv[1], '=', kv[2], '\n') end
    f:write('END\n')
    f:close()
    return true
end
-- ===== tryb sieciowy (konsola): tylko zmiany, paczkami przez SendOSC "/ma3wing,s,..." =====
local netLast = {}
local function enc(s) return (s:gsub('[%%,";\r\n\\]', function(c) return string.format('%%%02X', c:byte()) end)) end
local function netSendRaw(payload)
    local ok, r = pcall(Cmd, string.format('SendOSC %d "/ma3wing,s,%s"', OSC_LINE, payload))
    return ok
end
local function netSend(L)
    local chunk, sent = {}, 0
    local size = 0
    local function flush()
        if #chunk == 0 then return end
        netSendRaw(table.concat(chunk, '%0A'))
        chunk, size = {}, 0
        sent = sent + 1
        if sent % 15 == 0 then coroutine.yield(0.02) end   -- nie zatykaj konsoli przy pierwszym wysylaniu
    end
    for _, kv in ipairs(L) do
        local k, v = kv[1], kv[2]
        if k:sub(1, 5) ~= '/Page' and k ~= 'CMDLINE' and netLast[k] ~= v then   -- fadery wysyla sama konsola (OSC Send)
            netLast[k] = v
            local item = enc(k .. '=' .. v)
            if size + #item > 700 then flush() end
            chunk[#chunk + 1] = item; size = size + #item + 3
        end
    end
    flush()
    return sent
end

local function run()
    -- diagnostyka: czego brakuje w tej wersji MA
    if type(GetExecutor) ~= 'function' then say('BLAD: brak funkcji GetExecutor'); return end
    if type(coroutine) ~= 'table' or type(coroutine.yield) ~= 'function' then say('BLAD: brak coroutine.yield'); return end

    -- zatrzymaj wszystkie starsze wersje tej wtyczki (takze te z SendOSC)
    MA3WingSyncRunning = false
    local token = {}
    MA3WingToken = token          -- kazde klikniecie przejmuje sterowanie; starsza petla sama sie konczy

    local file = stateFile()
    local net = FORCE_NET
    if not net then
        local okw, errw = false, 'brak biblioteki io'
        if type(io) == 'table' and type(io.open) == 'function' then okw, errw = writeState(file, pageNumber(), {}) end
        if not okw then net = true; say('nie moge zapisac pliku (' .. tostring(errw) .. ') - przechodze na tryb sieciowy') end
    end
    if net then
        netLast = {}
        netSendRaw(enc('HELLO=1'))
        say('start (v41), TRYB SIECIOWY: SendOSC przez linie OSC ' .. OSC_LINE .. ' (ustaw w niej IP laptopa z mostem, Send=Yes)')
    else
        say('start (v41), plik: ' .. file .. ', fader 201 = ' .. tostring(faderValue(201)))
    end

    local last, lastPage, lastSig, attrs = {}, nil, nil, {}
    local tick = 0
    local execs, lastExecSig = {}, nil
    local cmd, lastCmd = nil, nil
    local pools, poolKeys, lastPoolSig = {}, {}, nil
    local lays, layKeys, lastLaySig = {}, {}, nil
    local sel, types = nil, nil
    while MA3WingToken == token do
        local page = pageNumber()
        local changed = (page ~= lastPage)
        tick = tick + 1
        if tick % 3 == 1 then                       -- zaznaczenie sprawdzamy co ~0.3 s
            local l, sig = attrList()
            if sig ~= lastSig then attrs, lastSig, changed = l, sig, true end
            local s = selectionList()
            if s ~= sel then sel, changed = s, true; types = selectionTypes() end
        end
        if not net then mirrorTick(); escTick(); encTick(); fnTick(); seqTick(); xyzTick(); cmdqTick() end
        varTick()
        cmd = cmdLine()
        if cmd ~= lastCmd then lastCmd, changed = cmd, true end
        if tick % 50 == 3 then                      -- layouty co ~5 s
            local lo, lk, lsig = layoutScan()
            if lastLaySig == nil then say(string.format('layouty: %d, elementow: %d', layoutCount, elementCount)) end
            if lsig ~= lastLaySig then lays, layKeys, lastLaySig, changed = lo, lk, lsig, true end
        end
        if tick % 20 == 2 then                      -- pule grup i presetow co ~2 s
            local pl, pk, psig = poolScan()
            if lastPoolSig == nil then
                say(string.format('pule: grupy=%d, presety Position=%d, Focus=%d',
                    poolCounts['GRP'] or 0, poolCounts['PRE2.'] or 0, poolCounts['PRE6.'] or 0))
            end
            if psig ~= lastPoolSig then pools, poolKeys, lastPoolSig, changed = pl, pk, psig, true end
        end
        if seqNow or (seqReq > 0 and tick % 5 == 0) then   -- okno egzekutora na iPadzie: od razu po otwarciu, potem co 0,5 s
            seqNow = false
            local okq, sl, ssig = pcall(seqBuild)
            if okq and ssig ~= seqSig then SEQL, seqSig, changed = sl, ssig, true end
        end
        if xyzNow then                              -- XYZ: na zadanie z iPada (sprawdz / wlacz / rozstaw)
            xyzNow = false
            local okx, xl, xsig = pcall(xyzBuild)
            if okx and xsig ~= xyzSig then XYZL, xyzSig, changed = xl, xsig, true end
            if not okx then say('XYZ: ' .. tostring(xl)) end
        end
        if tick % 10 == 1 then                      -- nazwy i kolory co ~1 s
            local e, esig = execInfo()
            if esig ~= lastExecSig then execs, lastExecSig, changed = e, esig, true end
        end
        local vals = {}
        for _, base in ipairs(ROWS) do
            for i = 1, COLUMNS do
                local n = base + i
                local v = math.floor(faderValue(n) + 0.5)
                vals[n] = v
                if last[n] ~= v then changed = true end
            end
        end
        if changed then
            local ok, err
            if net then
                ok = true
                netSend(stateLines(page, vals, attrs, execs, cmd, pools, poolKeys, lays, layKeys, sel, types))
            else
                ok, err = writeState(file, page, vals, attrs, execs, cmd, pools, poolKeys, lays, layKeys, sel, types)
            end
            if ok then
                last, lastPage = vals, page
            else
                say('nie moge zapisac pliku: ' .. tostring(err))
                coroutine.yield(2)
            end
        end
        coroutine.yield(PERIOD)
    end
end

return function()
    local ok, err = pcall(run)
    if not ok then
        say('BLAD: ' .. tostring(err))
    end
end
