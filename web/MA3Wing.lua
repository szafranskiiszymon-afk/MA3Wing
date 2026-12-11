-- MA3 Wing sync: zapisuje pozycje faderow (2xx) i galek (3xx, 4xx) z aktualnej strony
-- do pliku tymczasowego, ktory czyta most MA3 Wing na tym samym laptopie.
-- Uruchom raz (klik na plugin w puli). Ponowne klikniecie = restart i zapis wszystkiego od nowa.

local COLUMNS = 15        -- ile kolumn executorow sprawdzac (x01..x15)
local PERIOD  = 0.1       -- co ile sekund sprawdzac zmiany
local ROWS = {200, 300, 400}
-- Konsola grandMA3 (albo gdy nie da sie zapisac pliku): dane ida przez siec komenda SendOSC.
local OSC_LINE  = 1       -- numer linii w Menu - In & Out - OSC, ktora wysyla (Send=Yes) do laptopa z mostem
local FORCE_NET = false   -- true = zawsze przez siec, nawet na onPC (do testu)
local ASK_MODE  = true    -- true = przy starcie okienko: Konsola / onPC
local AUTO_OSC  = true    -- true = w trybie sieciowym wtyczka sama dodaje/ustawia linie OSC "MA3Wing" (In & Out - OSC)
local LAPTOP_IP = '192.168.200.50'  -- adres laptopa z mostem, np. '192.168.200.50' (puste = broadcast albo IP juz wpisane w linii)
local OSC_PORT  = 9000    -- port linii OSC (taki sam jak PORT_OSC w MA3Wing-ustawienia.txt)
local ONPC_PORT = 8000    -- port, na ktory most wysyla do onPC (PORT_OSC w MA3Wing-ustawienia.txt)
local OSC_IFACE = ''  -- interfejs sieciowy konsoli, do ktorego wpiety jest laptop ('' = nie zmieniaj)

local function say(t) if Printf then Printf('MA3 Wing: ' .. t) else print('MA3 Wing: ' .. t) end end

local function stateFile()
    local dir = nil
    if os and os.getenv then dir = os.getenv('TEMP') or os.getenv('TMP') end
    return (dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-faders.txt'
end

-- v73: zafiksowane egzekutory (Fix) - na kazdej stronie pokazujemy ten z jego wlasnej strony
FIXMAP = {}   -- numer egzekutora -> strona, z ktorej jest zafiksowany
local fixHandles = {}
function fixHandlesReset() fixHandles = {} end
local function execHandle(n)
    local pg = FIXMAP[n]
    if pg then
        local key = pg .. '.' .. n
        local h = fixHandles[key]
        if h == nil then
            local ok, l = pcall(ObjectList, 'Page ' .. key)
            h = (ok and type(l) == 'table' and l[1]) or false
            fixHandles[key] = h
        end
        if h then return h end
    end
    local ok, ex = pcall(GetExecutor, n)
    if ok then return ex end
    return nil
end
local function faderValue(n)
    local ex = execHandle(n)
    if ex == nil then return 0 end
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
local selDumpN = 0
local function selectionList()
    local ids, seen = {}, {}
    local subs = {}                                -- v55: dokladne komorki (np. 4001.1.5) dla pikseli w layoutach
    local ok, idx = pcall(SelectionFirst)
    local guard = 0
    while ok and idx ~= nil and guard < 3000 do
        guard = guard + 1
        local oks, sub = pcall(GetSubfixture, idx)
        if oks and sub ~= nil then
            if #subs < 4000 then
                local oka, a0 = pcall(function() return sub:ToAddr() end)
                local a = (oka and type(a0) == 'string' and a0 or ''):gsub('^%a+%s+', '')
                local okf, f0 = pcall(function() return sub:Get('FID', Enums.Roles.Edit) end)   -- v64: pelny numer (4001.1.5)
                f0 = okf and tostring(f0 or '') or ''
                if f0:match('^%d+%.[%d%.]+$') and not a:match('%.') then a = f0 end
                if a ~= '' then subs[#subs + 1] = a end
                if selDumpN < 4 then
                    selDumpN = selDumpN + 1
                    pcall(function()
                        local fh = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-seldump.txt]], selDumpN == 1 and 'w' or 'a')
                        if not fh then return end
                        fh:write('idx=', tostring(idx), ' ToAddr=', tostring(a0), ' FID(Edit)=', f0, ' -> ', a, '\n')
                        for _, pn in ipairs({'FID', 'CID', 'Name', 'SubFixtureIndex', 'Index', 'No'}) do
                            local okr, rr = pcall(function() return sub:Get(pn, Enums.Roles.Edit) end)
                            fh:write('   ', pn, ' = ', tostring(okr), ' ', tostring(rr), '\n')
                        end
                        local okp, par = pcall(function() return sub:Parent():ToAddr() end); fh:write('   parent = ', tostring(par), '\n')
                        fh:close()
                    end)
                end
            end
            local fid = tonumber(prop(sub, 'fid'))
            if fid == nil then
                local fx = prop(sub, 'fixture')
                if fx ~= nil and type(fx) ~= 'string' then fid = tonumber(prop(fx, 'fid')) end
            end
            if fid and not seen[fid] then seen[fid] = true; ids[#ids + 1] = fid end
        end
        ok, idx = pcall(SelectionNext, idx)
    end
    if #subs == 0 then selDumpN = 0 end   -- po Clear kolejne zaznaczenie znow trafia do MA3Wing-seldump.txt
    return table.concat(ids, ',') .. '#' .. table.concat(subs, ',')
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
-- v100: gdzie urzadzenie trzyma pryzmat i jak go wylaczyc -> "atrybut~nrSetu~nazwaSetu~skad;..." (pusto = brak pryzmatu)
-- Szukamy po nazwach: atrybut / ladna nazwa / feature / funkcje kanalu / channel sety zawierajace "prism".
-- Wylaczenie = channel set "open/out/off/no prism/none" w tym kanale (nie z funkcji pryzmatu), a dla
-- osobnego kanalu pryzmatu bez takiego setu - set o najnizszej wartosci DMX.
local prismCache = {}
PRISMDBG = {}
local function prismEntry(name, pretty, fname, sets, fns)
    sets = tostring(sets or '')
    local nl = (tostring(name) .. ' ' .. tostring(pretty) .. ' ' .. tostring(fname)):lower()
    -- v104: Quantum i podobne nie maja kanalu "Prism" - pryzmat siedzi na kole efektow (EFFECTWHEEL, set "open" = bez)
    local own = nl:find('prism') ~= nil or nl:find('effect%s*wheel') ~= nil or nl:find('fx%s*wheel') ~= nil or nl:find('effectswheel') ~= nil
    local inFns = tostring(fns or ''):lower():find('prism') ~= nil
    local inSets = sets:lower():find('prism') ~= nil
    if not (own or inFns or inSets) then return nil end
    local best, bestDmx, low, lowDmx = nil, nil, nil, nil
    for st in sets:gmatch('[^;]+') do
        local q = {}; for y in (st .. '~'):gmatch('([^~]*)~') do q[#q + 1] = y end
        local fa, nm, dmx, idx = (q[1] or ''):lower(), (q[2] or ''):lower(), tonumber(q[3]), tonumber(q[6])
        if idx then
            local offName = nm:match('^%s*open%s*$') or nm:match('^%s*out%s*$') or nm:match('^%s*off%s*$') or nm:match('no%s*prism') or nm:match('prism%s*out') or nm:match('prism%s*off') or nm:match('^%s*none%s*$') or nm:match('^%s*empty%s*$')
            if offName and (own or not fa:find('prism') or nm:find('prism')) then
                if best == nil or (dmx or 0) < (bestDmx or 1e12) then best, bestDmx = {idx, q[2] or ''}, dmx end
            end
            if dmx and (lowDmx == nil or dmx < lowDmx) then low, lowDmx = {idx, q[2] or ''}, dmx end
        end
    end
    -- v105: kanaly obrotu / indeksu pryzmatu (Prism1Pos, PrismRot...) zostawiamy w spokoju, chyba ze maja set "off/open"
    local rotOnly = tostring(name):lower():find('pos') or tostring(name):lower():find('rot') or tostring(name):lower():find('index') or tostring(name):lower():find('speed')
    local pick = best or ((own and not rotOnly) and low) or nil
    if not pick then return nil end
    return name .. '~' .. pick[1] .. '~' .. clean(pick[2]):gsub('[~;]', ' ') .. '~' .. (own and 'kanal' or (inFns and 'funkcja' or 'set'))
end
-- attrs: lista z attrsOf (grupa, nazwa, ladna, min, max, sety, feature, funkcje) - ta sama, z ktorej apka ma kola gobo
local function prismOf(sf, key, attrs)
    if key and prismCache[key] ~= nil and prismCache[key] ~= '' then return prismCache[key] end
    local out, seen = {}, {}
    for _, a in ipairs(attrs or {}) do
        if a[2] and not seen[a[2]] then seen[a[2]] = true; local e = prismEntry(a[2], a[3], a[7], a[6], a[8]); if e then out[#out + 1] = e end end
    end
    local nch = 0
    local parts = {}
    for _, x in ipairs(type(sf) == 'table' and sf or {sf}) do
        parts[#parts + 1] = x
        if #parts < 40 then   -- tez podczesci (np. osobna czesc z pryzmatem), gdy nie ma ich w zaznaczeniu
            local oks, sub = pcall(GetSubfixture, x)
            if oks and sub then for _, c in ipairs(children(sub)) do if #parts < 40 then parts[#parts + 1] = c end end end
        end
    end
    for _, sfx in ipairs(parts) do
    local okc, chans = pcall(GetUIChannels, sfx)   -- wszystkie kanaly wszystkich czesci urzadzenia z zaznaczenia
    if okc and type(chans) == 'table' then
        nch = nch + #chans
        for _, ui in ipairs(chans) do
            local ok3, a = pcall(GetAttributeByUIChannel, ui)
            if ok3 and a ~= nil then
                local name = tostring(prop(a, 'name') or '')
                if name ~= '' and not seen[name] then
                    seen[name] = true
                    local feat, fname = prop(a, 'feature'), ''
                    if type(feat) ~= 'string' and feat ~= nil then fname = tostring(prop(feat, 'name') or '') end
                    local okc2, mn, mx, sets, fns = pcall(channelInfo, ui)
                    local e = prismEntry(name, tostring(prop(a, 'pretty') or ''), fname, okc2 and sets or '', okc2 and fns or '')
                    if e then out[#out + 1] = e end
                end
            end
        end
    end
    end
    local r = table.concat(out, ';')
    if key then prismCache[key] = r end
    if #PRISMDBG < 6 then PRISMDBG[#PRISMDBG + 1] = tostring(key) .. ': attrs=' .. #(attrs or {}) .. ' czesci=' .. #parts .. ' kanaly=' .. nch .. ' => ' .. r; PRISMDIRTY = true end
    return r
end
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
                t = { name = name, fids = {}, sf = idx, key = key, sfs = {} }
                byKey[key] = t; types[#types + 1] = t
            end
            if #t.sfs < 16 then t.sfs[#t.sfs + 1] = idx end   -- v103: czesci urzadzenia (pryzmat bywa w innej niz pierwsza)
            local oks, sub = pcall(GetSubfixture, idx)
            local fid = oks and sub and tonumber(prop(sub, 'fid'))
            if fid then t.fids[#t.fids + 1] = fid end
        end
        ok, idx = pcall(SelectionNext, idx)
    end
    for _, t in ipairs(types) do
        if not typeCache[t.key] then typeCache[t.key] = attrsOf(t.sf, GOBO_GROUPS) end
        t.attrs = typeCache[t.key]
        local okp, pr = pcall(prismOf, t.sfs, t.key, t.attrs); t.prism = okp and pr or ''
        if not okp and #PRISMDBG < 6 then PRISMDBG[#PRISMDBG + 1] = 'BLAD ' .. tostring(t.key) .. ': ' .. clean(tostring(pr)); PRISMDIRTY = true end
    end
    return types
end

-- nazwy i kolory (Appearance) obiektow pod executorami
local EXECS = {}
for _, base in ipairs({100, 200, 300, 400}) do for i = 1, COLUMNS do EXECS[#EXECS + 1] = base + i end end
for i = 1, 8 do EXECS[#EXECS + 1] = 190 + i; EXECS[#EXECS + 1] = 290 + i end   -- Xkeys
XFAD = {}   -- v86: wartosci faderow 191-198 / 291-298 (pasek egzekutorow w panelu "Ekran MA")
for i = 1, 8 do XFAD[#XFAD + 1] = 190 + i; XFAD[#XFAD + 1] = 290 + i end

local dumped = false
local function firstNum(h, names)
    for _, n in ipairs(names) do
        local v = tonumber(prop(h, n))
        if v ~= nil then return v end
    end
    return nil
end
local function apColor(ap)   -- v107: kolor samego obiektu Appearance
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
local function appearanceColor(obj) return apColor(prop(obj, 'appearance')) end
local function execInfo()
    local out, sig = {}, {}
    for _, n in ipairs(EXECS) do
        local name, col, fad, kp, kind, cueTxt = '', '', '', '', '', '|'
        local ex = execHandle(n)
        if ex ~= nil then
            local obj = prop(ex, 'object')
            if obj ~= nil and type(obj) ~= 'string' then
                name = clean(prop(obj, 'name'))
                col = appearanceColor(obj)
                -- v83: funkcja fadera / klawisza i rodzaj obiektu (wyglad MA3 w apce)
                local okf, f0 = pcall(function() return ex:Get('Fader', Enums.Roles.Display) end); fad = okf and clean(f0 or '') or ''
                local okk, k0 = pcall(function() return ex:Get('KeyPress', Enums.Roles.Display) end); kp = okk and clean(k0 or '') or ''
                local okc, c0 = pcall(function() return obj:GetClass() end); c0 = okc and tostring(c0) or ''
                kind = c0 == 'Group' and 'G' or (c0 == 'Sequence' and 'S' or '')
                -- v84: uruchomiona sekwencja -> biezace cue (numer i nazwa)
                if kind == 'S' then
                    local okr, run = pcall(function() return obj:HasActivePlayback() end)
                    if not okr then run = true end
                    if run then
                        local cur = prop(obj, 'currentcue')
                        local cno = (cur ~= nil and type(cur) ~= 'string') and tonumber(prop(cur, 'no')) or nil
                        if cno and cno > 0 then cueTxt = string.format('%g', cno / 1000) .. '|' .. clean(prop(cur, 'name')) end
                    end
                end
            end
            if name == '' then name = clean(prop(ex, 'name')) end
        end
        out[n] = name .. '|' .. col .. '|' .. fad .. '|' .. kp .. '|' .. kind .. '|' .. cueTxt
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
    if kind == 'SEQ' then return children(prop(dp, 'sequences')) end
    if kind == 'PLG' then return children(prop(dp, 'plugins')) end
    if kind == 'APP' then local oks, sd = pcall(ShowData); return oks and children(prop(sd, 'appearances')) or {} end
    if kind ~= 'PRE' then return {} end
    local pp = prop(dp, 'presetpools')
    for _, pool in ipairs(children(pp)) do
        if tonumber(prop(pool, 'no')) == t then return children(pool) end
    end
    local ok, pool = pcall(function() return pp[t] end)
    if ok and pool ~= nil then return children(pool) end
    return {}
end
local poolCounts = {}
local seqHandles = {}   -- v85: pula sekwencji (panel "Ekran MA" na iPadzie)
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
-- v88: rozpoznanie, co jest na ekranach MA (okna, pule, przewiniecie) -> SCRDBG (ląduje w MA3Wing-show.txt na laptopie)
SCRD = nil
local function propsOf(h, maxN)
    local out = {}
    local okc, n = pcall(function() return h:PropertyCount() end)
    if not okc or type(n) ~= 'number' then return '' end
    for i = 0, math.min(n - 1, maxN or 60) do
        local okn, nm = pcall(function() return h:PropertyName(i) end)
        if okn and nm and nm ~= '' then
            local okv, v = pcall(function() return h:Get(nm, Enums.Roles.Display) end)
            if not okv or v == nil then okv, v = pcall(function() return h[nm] end) end
            local sv = tostring(v)
            if sv ~= '' and sv ~= 'nil' and #sv < 60 then out[#out + 1] = nm .. ':' .. clean(sv):gsub(',', ' ') end
        end
    end
    return table.concat(out, ',')
end
local function clsOf(h) local ok, c = pcall(function() return h:GetClass() end); return ok and tostring(c) or '?' end
-- v90: zawartosc malego ekranu (display 7) na zywo: okna (pula, przewiniecie, akcja) + przyciski paska widokow
SMALL_DISPLAY = 7
SCR7 = {}
local function gd(h, k) local ok, v = pcall(function() return h:Get(k, Enums.Roles.Display) end); if ok and v ~= nil then return tostring(v) end; local v2 = prop(h, k:lower()); return v2 ~= nil and tostring(v2) or '' end
local function widgetInfo(w)
    local cls = tostring(prop(w, 'name') or clsOf(w))
    local info = {cls, gd(w, 'X'), gd(w, 'Y'), gd(w, 'W'), gd(w, 'H'), '', '', '', '', ''}
    for _, c in ipairs(children(w)) do
        local nm = tostring(prop(c, 'name') or '')
        if nm:find('PoolSettings') or nm:find('Settings') and gd(c, 'POOLTYPE') ~= '' then
            info[6] = gd(c, 'POOLTYPE'); info[7] = gd(c, 'ACTION'); info[8] = gd(c, 'OBJECTACTIONENABLED'); info[9] = gd(c, 'POOLCOLOR'); info[10] = gd(c, 'POOLCOLUMNSCOUNT')
        elseif nm:find('Scroll') then
            info[11] = gd(c, 'SCROLLV')
        end
    end
    for k = 1, 11 do info[k] = clean(info[k] or ''):gsub(',', ' ') end
    return table.concat(info, ',')
end
local scrDbgDone = false
local function scr7Scan()
    local okp, prof = pcall(CurrentProfile)
    if not okp or not prof then return false end
    local sc = nil
    for _, c in ipairs(children(prof)) do if tostring(prop(c, 'name') or '') == 'ScreenConfigurations' then sc = c end end
    local wins, btns, dbg, cand = {}, {}, {}, {}
    local function isSmall(h) return gd(h, 'DISPLAY') == tostring(SMALL_DISPLAY) end
    local function walk(h, path, depth)
        if depth > 7 then return end
        for i, c in ipairs(children(h)) do
            local nm, cls = tostring(prop(c, 'name') or i), clsOf(c)
            if not scrDbgDone and #dbg < 400 then
                local pp = {}
                for _, k in ipairs({'DISPLAY','X','Y','W','H','VIEW','OBJECT','TARGET','INDEX','SCREEN','ACTIVE','SELECTED','CURRENT'}) do local v = gd(c, k); if v ~= '' and #v < 50 then pp[#pp + 1] = k .. ':' .. clean(v):gsub(',', ' ') end end
                dbg[#dbg + 1] = path .. '/' .. nm .. '[' .. cls .. ']{' .. table.concat(pp, ',') .. '}'
            end
            if cls == 'ViewWidget' or nm:match('^Window') then
                if isSmall(c) then cand[#cand + 1] = {path, c} end
            elseif not nm:find('Settings') then
                walk(c, path .. '/' .. nm, depth + 1)
            end
            if (cls:find('ViewButton') or nm:find('ViewButton')) then btns[#btns + 1] = path .. '/' .. nm end
        end
    end
    if sc then walk(sc, 'SC', 1) end
    -- pierwsza konfiguracja ekranow z oknami na malym ekranie
    local first = cand[1] and cand[1][1] or nil
    for _, e in ipairs(cand) do if e[1] == first then wins[#wins + 1] = widgetInfo(e[2]) end end
    if not scrDbgDone then
        scrDbgDone = true
        local cp = {}
        for _, e in ipairs(cand) do cp[#cp + 1] = e[1] .. ' -> ' .. widgetInfo(e[2]) end
        SCRD = nil; local _ = 'CAND ' .. table.concat(cp, ' | ') .. ' ## BTN ' .. table.concat(btns, ' | ') .. ' ## ' .. table.concat(dbg, ' ## ')
        say('maly ekran (display ' .. SMALL_DISPLAY .. '): ' .. #wins .. ' okien, konfiguracja ' .. tostring(first))
    end
    -- przyciski paska widokow: widoki z pul przypisane do malego ekranu (maska), w kolejnosci numerow
    local views = {}
    for _, c in ipairs(children(prof)) do
        if tostring(prop(c, 'name') or '') == 'Views' then
            for _, v in ipairs(children(c)) do
                local m = tonumber(gd(v, 'SCREENCONTENTMASK')) or 0
                if math.floor(m / (2 ^ (SMALL_DISPLAY - 1))) % 2 == 1 then
                    local vw = {}
                    for _, w in ipairs(children(v)) do vw[#vw + 1] = widgetInfo(w) end
                    views[#views + 1] = tostring(prop(v, 'no')) .. '~' .. clean(prop(v, 'name')) .. '~' .. table.concat(vw, '^')
                end
            end
        end
    end
    local a, b = table.concat(wins, '^'), table.concat(views, ';')
    if SCR7[1] ~= a or SCR7[2] ~= b then SCR7 = {a, b}; return true end
    return false
end
local function scrDiscover() end
-- v107: paleta kolorow dla iPada (Appearance 901-916), tworzona tylko w pustych miejscach puli
local PALETTE = {{'Czerwony',255,0,0},{'Pomaranczowy',255,128,0},{'Zolty',255,220,0},{'Limonka',160,255,0},{'Zielony',0,200,0},{'Mietowy',0,255,160},
    {'Cyjan',0,220,255},{'Niebieski',0,90,255},{'Indygo',80,0,255},{'Fioletowy',160,0,255},{'Magenta',255,0,200},{'Rozowy',255,120,170},
    {'Bialy',255,255,255},{'Szary',128,128,128},{'Grafit',60,60,60},{'Brazowy',140,80,30}}
local paletteDone = false
local function paletteEnsure()
    if paletteDone then return end
    paletteDone = true
    for i, c in ipairs(PALETTE) do
        local no = 900 + i
        local ok, l = pcall(ObjectList, 'Appearance ' .. no)
        if not ok or type(l) ~= 'table' or #l == 0 then
            pcall(Cmd, string.format('Store Appearance %d "iPad %s"', no, c[1]))
            ok, l = pcall(ObjectList, 'Appearance ' .. no)
            local h = ok and type(l) == 'table' and l[1] or nil
            if h then
                for k, v in pairs({backr = c[2], backg = c[3], backb = c[4], backalpha = 255}) do
                    if not pcall(function() h:Set(k, v) end) then pcall(function() h[k] = v end) end
                end
                -- jesli MA trzyma kolory jako 0..1, przeskaluj
                local rr = tonumber(prop(h, 'backr'))
                if rr and rr > 0 and rr <= 1 and c[2] > 1 then
                    for k, v in pairs({backr = c[2] / 255, backg = c[3] / 255, backb = c[4] / 255, backalpha = 1}) do pcall(function() h:Set(k, v) end) end
                end
            end
        end
    end
    say('paleta kolorow dla iPada: Appearance 901-916')
end
local seqActProp = nil   -- v91: nazwa wlasciwosci akcji szukana po wszystkich wlasciwosciach sekwencji
SEQPROPS = nil
local function seqAction(h)
    if seqActProp == nil then
        seqActProp = false
        local okc, n = pcall(function() return h:PropertyCount() end)
        local all = {}
        if okc and type(n) == 'number' then
            for i = 0, n - 1 do
                local okn, nm = pcall(function() return h:PropertyName(i) end)
                if okn and nm then
                    local okv, v = pcall(function() return h:Get(nm, Enums.Roles.Display) end)
                    all[#all + 1] = tostring(nm) .. ':' .. clean(tostring(v)):gsub(',', ' ')
                    local u = tostring(nm):upper()
                    if not seqActProp and u:find('ACTION') then seqActProp = nm end
                end
            end
        end
        SEQPROPS = table.concat(all, ',')
        say('akcja sekwencji: wlasciwosc ' .. tostring(seqActProp))
    end
    if not seqActProp then return '' end
    local ok, v = pcall(function() return h:Get(seqActProp, Enums.Roles.Display) end)
    return (ok and v ~= nil) and clean(tostring(v)) or ''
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
                    if prefix == 'SEQ' then seqHandles[#seqHandles + 1] = {no, h} end
                    out[prefix .. no] = clean(prop(h, 'name')) .. '|' .. (prefix == 'APP' and apColor(h) or appearanceColor(h))
                    if prefix == 'SEQ' then out[prefix .. no] = out[prefix .. no] .. '|' .. seqAction(h) end   -- v87: Object Action sekwencji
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
    scan('APP', 'Appearance 1 Thru 999', 'APP')   -- v107: kolory do Label z iPada
    seqHandles = {}
    scan('SEQ', 'Sequence 1 Thru ' .. POOL_MAX, 'SEQ')   -- v85
    scan('PLG', 'Plugin 1 Thru 100', 'PLG')               -- v86: pula pluginow (panel "Ekran MA", widok 2)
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
-- v58: czy urzadzenie ma adres DMX (wlasny albo lampy-rodzica dla instancji); nil = nie wiadomo
local layHandle = {}
-- v59: obiekt elementu layoutu; gdy MA go jeszcze nie podpielo - szukamy po ASSIGNTYPE + ID
local function layObj(e)
    local obj = prop(e, 'object')
    if obj ~= nil and type(obj) ~= 'string' and type(obj) ~= 'number' then return obj end
    local at, id = tostring(prop(e, 'assigntype') or ''), tostring(prop(e, 'id') or '')
    local okx, idx2 = pcall(function() return e:Get('ID', Enums.Roles.Edit) end)
    if okx and tostring(idx2 or ''):match('^%d[%d%.]*$') then id = tostring(idx2) end
    if at == '' or at == 'None' or not id:match('^%d[%d%.]*$') then return nil end
    local addr = at .. ' ' .. id
    local h = layHandle[addr]
    if h == nil then
        local ok, l = pcall(ObjectList, addr)
        h = (ok and type(l) == 'table' and l[1] ~= nil) and l[1] or false
        layHandle[addr] = h
    end
    return h or nil
end
local function layPatched(h, addr)
    if h == nil and addr ~= '' then
        h = layHandle[addr]
        if h == nil then
            local ok, l = pcall(ObjectList, addr)
            if ok and type(l) == 'table' and l[1] ~= nil then h = l[1]; layHandle[addr] = h else layHandle[addr] = false end
        end
        if h == false then return nil end
    end
    if h == nil then return nil end
    local seen = false
    for _ = 1, 4 do
        if h == nil then break end
        local okp, p = pcall(function() return h:Get('Patch') end)
        if not okp or p == nil then okp, p = pcall(function() return h.patch end) end
        if okp and p ~= nil then seen = true; if tostring(p):match('%d+%.%d+') then return true end end
        local ok, par = pcall(function() return h:Parent() end)
        h = ok and par or nil
    end
    if seen then return false end
    return nil
end
local layDumpN = 0
local layDumpL = {}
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
                    if addr == '' and obj ~= nil then   -- v56: zapas, gdy ToAddr nic nie da
                        local fid = prop(obj, 'fid')
                        if fid ~= nil and tostring(fid) ~= '' and tostring(fid) ~= 'None' then addr = 'Fixture ' .. tostring(fid) end
                    end
                    if addr == '' then   -- v57: MA jeszcze nie podpielo obiektu (OBJECT=nil) - adres z ASSIGNTYPE + ID elementu
                        local at, id = tostring(prop(e, 'assigntype') or ''), tostring(prop(e, 'id') or '')
                        local okx, idx2 = pcall(function() return e:Get('ID', Enums.Roles.Edit) end)   -- v64: pelny numer instancji, np. 551.1
                        if okx and tostring(idx2 or ''):match('^%d[%d%.]*$') then id = tostring(idx2) end
                        if at ~= '' and at ~= 'None' and id:match('^%d[%d%.]*$') then addr = at .. ' ' .. id end
                    end
                    if obj == nil and layDumpN < 40 and (layDumpL[no] or 0) < 2 and tostring(prop(e, 'name') or ''):match('^Element') == nil then
                        layDumpL[no] = (layDumpL[no] or 0) + 1
                        layDumpN = layDumpN + 1
                        pcall(function()
                            local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-laydump.txt]], layDumpN == 1 and 'w' or 'a')
                            if not f then return end
                            f:write('=== Layout ', tostring(no), ' element ', tostring(prop(e, 'name')), '  obj=', tostring(obj), '  addr=', addr, '\n')
                            local okn, cnt = pcall(function() return e:PropertyCount() end)
                            if okn and cnt then for i = 0, cnt - 1 do pcall(function() local nm = e:PropertyName(i); local okg, gv = pcall(function() return e:Get(nm) end); f:write('  ', tostring(nm), ' = ', tostring(okg and gv or '?'), '\n') end) end end
                            for _, pn in ipairs({'Object', 'ID', 'Name'}) do
                                for rn, rv in pairs((Enums and Enums.Roles) or {}) do
                                    local okr, rr = pcall(function() return e:Get(pn, rv) end)
                                    f:write('  Get(', pn, ', Roles.', tostring(rn), ') -> ', tostring(okr), ' ', tostring(rr), '\n')
                                end
                            end
                            local okd, dd = pcall(function() return e:GetDisplayText() end); f:write('  GetDisplayText -> ', tostring(okd), ' ', tostring(dd), '\n')
                            local oke, ee = pcall(function() return e:Addr() end); f:write('  Addr -> ', tostring(oke), ' ', tostring(ee), '\n')
                            if obj ~= nil then
                                local oka, a1 = pcall(function() return obj:ToAddr() end); f:write('  obj:ToAddr -> ', tostring(oka), ' ', tostring(a1), '\n')
                                local okb, a2 = pcall(ToAddr, obj); f:write('  ToAddr(obj) -> ', tostring(okb), ' ', tostring(a2), '\n')
                                local okc, cl = pcall(function() return obj:GetClass() end); f:write('  class -> ', tostring(cl), '\n')
                                f:write('  name=', tostring(prop(obj, 'name')), ' fid=', tostring(prop(obj, 'fid')), ' cid=', tostring(prop(obj, 'cid')), '\n')
                            end
                            f:close()
                        end)
                    end
                    local label = prop(e, 'name')
                    if (label == nil or label == '') and obj ~= nil then label = prop(obj, 'name') end
                    local col = appearanceColor(e)
                    if col == '' and obj ~= nil then col = appearanceColor(obj) end
                    en = en + 1
                    local np = ''
                    if addr:match('^Fixture ') then local okp, pt = pcall(layPatched, obj, addr); if okp and pt == false then np = '|np' end end
                    put('LAYEL' .. no .. '.' .. en, string.format('%g|%g|%g|%g|%s|%s|%s', x, y, w, hh, clean(label), clean(addr), col) .. np)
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
-- ===== enkodery z iPada (v84): zmiana wartosci w AKTYWNEJ funkcji kanalu, jak enkoder w MA =====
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
-- ===== okno egzekutora z iPada (v84): Edit + egzekutor -> funkcje przyciskow i cue lista =====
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
                local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-seqdump.txt]], 'w')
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
-- ===== v49: LIVE - jak swieca urzadzenia w layoucie (jasnosc + kolor z wyjscia DMX) =====
-- iPad prosi: "seq|nrLayoutu" (0 = wylacz) przez MA3Wing-live.txt albo zmienna MA3W_LIVE
local LIVEL, liveLay, liveMap, liveMsg, liveDump = {}, 0, nil, '', false
local liveLastE, liveFullLay, liveFullTick, liveDSeq = {}, -1, -999, 0   -- v106: roznice LIVE
local LIVE_ATTR = {Dimmer = 'dim', ColorRGB_R = 'r', ColorRGB_G = 'g', ColorRGB_B = 'b', ColorAdd_R = 'r', ColorAdd_G = 'g', ColorAdd_B = 'b',
    ColorRGB_C = 'c', ColorRGB_M = 'm', ColorRGB_Y = 'y', ColorSub_C = 'c', ColorSub_M = 'm', ColorSub_Y = 'y', ColorAdd_W = 'w', ColorRGB_W = 'w', Color1 = 'wheel'}
local function livePropNum(h, names)
    for _, n in ipairs(names) do
        local v = prop(h, n)
        if v ~= nil and type(v) ~= 'userdata' then local x = tonumber(tostring(v):match('%d+')); if x then return x end end
    end
    return nil
end
local function livePatch(h)
    for _ = 1, 4 do
        if h == nil then return nil end
        local p = prop(h, 'patch')
        local u, a = tostring(p or ''):match('^(%d+)%.(%d+)$')
        if u then return (tonumber(u) - 1) * 512 + tonumber(a) end
        local ok, par = pcall(function() return h:Parent() end)
        h = ok and par or nil
    end
    return nil
end
local function liveBuild(no)
    local map, n = {}, 0
    local cE, cO, cF, cU = 0, 0, 0, 0
    local missInfo = nil
    local unkAttr, unkSeen = {}, {}
    local ok, l = pcall(ObjectList, 'Layout ' .. no)
    local lay = ok and type(l) == 'table' and l[1] or nil
    if not lay then liveMsg = 'brak layoutu ' .. no; return map end
    for _, e in ipairs(children(lay)) do
        cE = cE + 1
        local obj = layObj(e)
        if obj ~= nil and n < 1500 then
            cO = cO + 1
            local fid = tonumber(prop(obj, 'fid'))
            if fid == nil then   -- v60: FID z adresu obiektu albo z ID elementu (np. Quantum)
                fid = tonumber((addrOf(obj):match('^Fixture%s+(%d+)$')))
                if fid == nil and tostring(prop(e, 'assigntype') or '') == 'Fixture' then fid = tonumber(tostring(prop(e, 'id') or '')) end
            end
            if fid then cF = cF + 1 end
            local sf = tonumber(prop(obj, 'subfixtureindex')) or (fid and sfOfFid(fid))
            local base = livePatch(obj)
            if (not fid or not sf) and missInfo == nil then
                local okc, cl = pcall(function() return obj:GetClass() end)
                missInfo = string.format('pierwszy pominiety: el=%s klasa=%s addr=%s name=%s fid=%s sfi=%s patch=%s -> fid=%s sf=%s base=%s',
                    tostring(prop(e, 'name')), tostring(okc and cl), addrOf(obj), tostring(prop(obj, 'name')), tostring(prop(obj, 'fid')),
                    tostring(prop(obj, 'subfixtureindex')), tostring(prop(obj, 'patch')), tostring(fid), tostring(sf), tostring(base))
            end
            -- v65: osobny wpis dla kazdej instancji/piksela (4001.1.5), nie tylko dla calej lampy
            local skey = addrOf(obj):match('^Fixture%s+(%d+%.[%d%.]+)$')
            if not skey then
                local okx, i2 = pcall(function() return e:Get('ID', Enums.Roles.Edit) end)
                i2 = tostring(i2 or ''); if okx and i2:match('^%d+%.[%d%.]+$') then skey = i2 end
            end
            local mkey = skey or (fid and tostring(fid))
            if fid and sf and base and not map[mkey] then
                local m = {sf = sf, fid = fid}
                local okc, chans = pcall(GetUIChannels, sf)
                if okc and type(chans) == 'table' then
                    cU = cU + 1
                    for _, ui in ipairs(chans) do
                        local oka, a = pcall(GetAttributeByUIChannel, ui)
                        local an = oka and a and tostring(prop(a, 'name')) or ''
                        local key = LIVE_ATTR[an]
                        if key == nil and (an:match('^Color%a*_[WC]?W%d*$') or an:lower():find('white')) then key = 'w' end   -- v66: biale diody (WH, WW, CW...)
                        if key == nil and an ~= '' and #unkAttr < 12 and not unkSeen[an] then unkSeen[an] = true; unkAttr[#unkAttr + 1] = an end
                        if key and not m[key] then
                            local lc = logicalChannel(ui)
                            local okp, dc = pcall(function() return lc:Parent() end)
                            local off = okp and dc and livePropNum(dc, {'offset', 'dmxoffset', 'coarse'}) or nil
                            if not liveDump and okp and dc then
                                liveDump = true
                                pcall(function()
                                    local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-livedump.txt]], 'w')
                                    if not f then return end
                                    local fclose = f.close; local ok0, e0 = pcall(function()
                                    f:write('fixture ', tostring(fid), ' patch ', tostring(prop(obj, 'patch')), ' sf ', tostring(sf), ' attr ', tostring(prop(a, 'name')), '\n')
                                    local okn, cnt = pcall(function() return dc:PropertyCount() end)
                                    for i = 0, (okn and cnt or 0) - 1 do
                                        pcall(function() local nm = dc:PropertyName(i); local okg, gv = pcall(function() return dc:Get(nm) end); f:write(tostring(nm), ' = ', tostring(okg and gv or '?'), '\n') end)
                                    end
                                    f:flush()
                                    f:write('== pola GetUIChannel\n')
                                    local oku, uc = pcall(GetUIChannel, ui)
                                    if oku and type(uc) == 'table' then for k2, v2 in pairs(uc) do f:write(tostring(k2), ' = ', tostring(v2), '\n') end end
                                    local u = GetDMXUniverse and GetDMXUniverse(1) or nil
                                    f:write('GetDMXUniverse(1): ', type(u), ' ', tostring(u and #u), '\n')
                                    end)
                                    if not ok0 then f:write('BLAD zrzutu: ', tostring(e0), '\n') end
                                    f:close()
                                end)
                            end
                            if off then
                                m[key] = base + off - 1
                                -- odwrocony kanal (np. CMY widziany w MA jako ColorRGB_R/G/B): fizycznie 1 -> 0
                                for _, cf in ipairs(children(lc)) do
                                    local pf, pt = tonumber(prop(cf, 'physicalfrom')), tonumber(prop(cf, 'physicalto'))
                                    if pf and pt and pf ~= pt then if pf > pt then m[key .. 'i'] = true end; break end
                                end
                                for _, cf in ipairs(children(lc)) do
                                    local cn = (tostring(prop(cf, 'name') or '') .. ' ' .. tostring(prop(cf, 'attribute') or '')):lower()
                                    if cn:find('cyan') or cn:find('magenta') or cn:find('yellow') or cn:find('colorsub') then m[key .. 'i'] = true end
                                    if cn:find('coloradd') then m[key .. 'add'] = true end   -- v76: funkcja addytywna (LED RGB) - nigdy nie odwracamy
                                end
                                local dn = tostring(prop(dc, 'name') or ''):lower()
                                if key == 'r' then   -- v61: opis kanalu do diagnostyki
                                    local fns = {}
                                    for _, cf in ipairs(children(lc)) do fns[#fns + 1] = tostring(prop(cf, 'name')) .. '[' .. tostring(prop(cf, 'physicalfrom')) .. '..' .. tostring(prop(cf, 'physicalto')) .. ']' end
                                    m.rinfo = 'kanal ' .. tostring(prop(dc, 'name')) .. ' default ' .. tostring(prop(dc, 'default')) .. ' funkcje ' .. table.concat(fns, ', ')
                                end
                                if (key == 'r' and dn:find('cyan')) or (key == 'g' and dn:find('magenta')) or (key == 'b' and dn:find('yellow')) then m[key .. 'i'] = true end
                            end
                        end
                    end
                end
                -- v61: RGB + kolo kolorow = lampa z mieszaniem CMY (Viper, Quantum...), MA pokazuje je jako ColorRGB
                if m.r and m.g and m.b and m.wheel and not (m.ri or m.gi or m.bi) and not (m.radd or m.gadd or m.badd) then m.ri, m.gi, m.bi, m.cmyGuess = true, true, true, true end
                for _, k2 in ipairs({'r', 'g', 'b'}) do if m[k2 .. 'add'] then m[k2 .. 'i'] = nil end end   -- ColorAdd = prawdziwe RGB
                if m.dim or m.r or m.c or m.wheel or m.w then map[mkey] = m; n = n + 1 end
            end
        end
    end
    for k, m in pairs(map) do   -- piksel bez wlasnego dimmera: jasnosc z dimmera calej lampy (jesli jest w layoucie)
        if not m.dim and tostring(k):find('%.') then local p = map[tostring(m.fid)]; if p and p.dim then m.pdim, m.pdimi = p.dim, p.dimi end end
    end
    liveMsg = n .. ' urzadzen'
    say(string.format('LIVE layout %d: elementow %d, obiektow %d, urzadzen %d, z kanalami %d, gotowych %d', no, cE, cO, cF, cU, n))
    pcall(function()
        local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-livedump.txt]], 'a')
        if not f then return end
        f:write(string.format('== LIVE layout %d: elementow %d, obiektow %d, urzadzen %d, z kanalami %d, gotowych %d\n', no, cE, cO, cF, cU, n))
        if missInfo then f:write('   ', missInfo, '\n') end
        if #unkAttr > 0 then f:write('   nieuzyte atrybuty: ', table.concat(unkAttr, ', '), '\n') end
        local ids = {}
        for fid in pairs(map) do ids[#ids + 1] = fid end
        table.sort(ids)
        if #ids > 40 then local t = {}; for i = 1, 40 do t[i] = ids[i] end; ids = t end
        f:write('gotowe: ', table.concat(ids, ','), '\n')
        local function ua(x) if not x then return '-' end return (math.floor((x - 1) / 512) + 1) .. '.' .. ((x - 1) % 512 + 1) end
        for _, fid in ipairs(ids) do
            local m = map[fid]
            local function rd(x) if not x then return '' end local okv, v = pcall(GetDMXValue, (x - 1) % 512 + 1, math.floor((x - 1) / 512) + 1, false); return '=' .. tostring(okv and v or '?') end
            f:write(string.format('  %s: dim %s%s%s r %s%s%s g %s%s b %s%s c %s%s m %s y %s wheel %s%s%s\n', fid, ua(m.dim), rd(m.dim), m.dimi and '(odwr)' or '', ua(m.r), rd(m.r), m.ri and '(odwr)' or '', ua(m.g), rd(m.g), ua(m.b), rd(m.b), ua(m.c), rd(m.c), ua(m.m), ua(m.y), ua(m.wheel), rd(m.wheel), (m.cmyGuess and ' (CMY z kola)' or '') .. (m.rinfo and ('\n     ' .. m.rinfo) or '')))
        end
        f:close()
    end)
    return map
end
local liveN = 0
liveSep = false   -- (globalna) true w trybie plikowym: LIVE w osobnym pliku MA3Wing-live-out.txt
local liveOutLast = nil
local function liveOutWrite(data, msg)
    local key = data .. '\n' .. msg
    if key == liveOutLast then return end
    liveOutLast = key
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-live-out.txt', 'w')
    if f then f:write('LIVE=', data, '\nLIVEMSG=', msg, '\nEND\n'); f:close() end
end
local function liveCompute()
    if liveLay == 0 then return nil end
    if liveMap == nil then liveMap = liveBuild(liveLay) end
    local uni, out = {}, {}
    local function dmx(abs)
        if not abs then return nil end
        local u, a = math.floor((abs - 1) / 512) + 1, (abs - 1) % 512 + 1
        if uni[u] == nil then
            local ok, t = pcall(GetDMXUniverse, u)
            uni[u] = (ok and type(t) == 'table') and t or false
        end
        return uni[u] and tonumber(uni[u][a]) or nil
    end
    local fids = {}
    for fid in pairs(liveMap) do fids[#fids + 1] = fid end
    table.sort(fids)
    local anyDmx = false
    for _, fid in ipairs(fids) do
        local m = liveMap[fid]
        local function val(k) local v = dmx(m[k]); if v and m[k .. 'i'] then v = 255 - v end; return v end
        local d = val('dim')
        if d == nil and m.pdim then d = dmx(m.pdim); if d and m.pdimi then d = 255 - d end end
        if d then anyDmx = true end
        local r, g, b = val('r'), val('g'), val('b')
        if not (r or g or b) and (m.c or m.m or m.y) then
            local c, mm, y = dmx(m.c) or 0, dmx(m.m) or 0, dmx(m.y) or 0
            r, g, b = 255 - c, 255 - mm, 255 - y
        end
        local col = ''
        if not (r or g or b) and m.w then   -- sama biala dioda
            local w = dmx(m.w)
            if w then r, g, b = w, w, math.floor(w * 0.92); m = setmetatable({w = false}, {__index = m}) end
        end
        if r or g or b then
            local w = dmx(m.w) or 0
            r, g, b = math.min(255, (r or 0) + w * 0.6), math.min(255, (g or 0) + w * 0.6), math.min(255, (b or 0) + w * 0.6)
            col = string.format('%02x%02x%02x', math.floor(r), math.floor(g), math.floor(b))
        elseif m.wheel then
            local v = dmx(m.wheel)
            if v then local _, _, rgb = slotFor(m.sf, 'Color1', math.floor(v * 65793)); col = rgb or '' end
        end
        local inten = d and math.floor(d / 255 * 50 + 0.5) * 2 or ((r or g or b) and math.floor(math.max(r or 0, g or 0, b or 0) / 255 * 50 + 0.5) * 2 or 0)
        out[#out + 1] = fid .. ':' .. inten .. ':' .. col
    end
    if not anyDmx and #fids > 0 and next(uni) ~= nil then
        local allFalse = true
        for _, t in pairs(uni) do if t then allFalse = false end end
        if allFalse then liveMsg = 'MA nie daje dostepu do wyjscia DMX (onPC bez parametrow?)' end
    end
    liveN = #out
    return table.concat(out, ';')
end
local lastLiveT = nil
local function liveFeed(t)
    if t == nil or t == '' or t == lastLiveT then return end
    lastLiveT = t
    local no = tonumber(t:match('|(%d+)')) or 0
    if no ~= liveLay then liveLay, liveMap = no, nil end
end
local function liveTick()
    local dir = (os and os.getenv) and (os.getenv('TEMP') or os.getenv('TMP')) or nil
    local f = io.open((dir or 'C:\\Windows\\Temp') .. '\\MA3Wing-live.txt', 'r')
    if f then local t = f:read('*a') or ''; f:close(); liveFeed(t) end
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
-- v94: Align z iPada (pad / enkodery): "sesja|tryb|Atrybut=suma;Atrybut=suma" w zmiennej MA3W_ALIGN.
-- Zmiana rozkladana na zaznaczenie w kolejnosci zaznaczenia (wagi jak tryby Align w MA), osobna komenda na urzadzenie,
-- potem przywrocenie tego samego zaznaczenia (w tej samej kolejnosci).
local alLast, alSid, alVar = nil, nil, nil
ALDBG = {}
local function alCmd(c)   -- v95: wynik kazdej komendy (pierwsze 12) do ALDBG -> MA3Wing-show.txt na laptopie
    local ok, r = pcall(Cmd, c)
    if false then ALDBG[#ALDBG + 1] = clean(c):gsub(',', ' ') .. ' => ' .. tostring(ok) .. ' ' .. clean(tostring(r)) ; ALDIRTY = true end
end
local function alWeight(mode, t)
    if mode == '/' then return 2 * t - 1
    elseif mode == '<' then return t
    elseif mode == '>' then return 1 - t
    elseif mode == '><' then return math.abs(2 * t - 1)
    elseif mode == '<>' then return 1 - math.abs(2 * t - 1) end
    return 1
end
local function alignApply(mode, deltas)
    local sel = selectionList()
    local subs = {}
    for a in (sel:match('#(.*)$') or ''):gmatch('[^,]+') do subs[#subs + 1] = a end
    local n = #subs
    if n < 2 then
        for attr, d in pairs(deltas) do alCmd(string.format('Attribute "%s" At %s %g', attr, d < 0 and '-' or '+', math.abs(d))) end
        return
    end
    -- v96: przed kazdym urzadzeniem ClearSelection - inaczej pierwsze "Fixture X" DOKLADA X do istniejacego zaznaczenia
    -- i zmiana idzie na wszystkie, a nastepne ja znosza (efekt: nic sie nie rusza)
    for i, addr in ipairs(subs) do
        local w = alWeight(mode, (i - 1) / (n - 1))
        local first = true
        for attr, d in pairs(deltas) do
            local v = math.floor(w * d * 100 + 0.5) / 100
            if v ~= 0 then
                if first then alCmd('ClearSelection'); alCmd('Fixture ' .. addr); first = false end
                alCmd(string.format('Attribute "%s" At %s %g', attr, v < 0 and '-' or '+', math.abs(v)))
            end
        end
    end
    alCmd('ClearSelection')
    alCmd('Fixture ' .. table.concat(subs, ' + '))
end
local function alignFeed(t)
    local sid, mode, rest = t:match('^([^|]*)|([^|]*)|(.*)$')
    if false then ALDBG[#ALDBG + 1] = 'FEED ' .. clean(t):gsub(',', ' ') .. ' sel=' .. clean(selectionList()):gsub(',', ' '); ALDIRTY = true end
    if not sid then return end
    local m = {}
    for k, v in rest:gmatch('([^=;]+)=([^;]+)') do m[k] = tonumber(v) end
    if alLast == 'base' then alLast, alSid = m, sid; return end   -- start wtyczki: stara wartosc zmiennej = stan bazowy
    if alLast == nil or sid ~= alSid then alLast, alSid = {}, sid end
    local d = {}
    local any = false
    for k, v in pairs(m) do local dd = v - (alLast[k] or 0); if math.abs(dd) > 1e-6 then d[k] = dd; any = true end end
    alLast = m
    if any then local ok, err = pcall(alignApply, mode, d); if not ok then say('align: ' .. tostring(err)) end end
end
local function varTick()
    local e = userVar('MA3W_ESC')
    if e ~= nil and e ~= lastVarEsc then
        if lastVarEsc ~= nil then local k = clearKey or 'Escape'; pcall(Keyboard, 1, 'press', k); pcall(Keyboard, 1, 'release', k) end
        lastVarEsc = e
    end
    local lv = userVar('MA3W_LIVE')
    if lv ~= nil then liveFeed(pdec(lv)) end
    local sv = userVar('MA3W_SEQ')
    if sv ~= nil then seqFeed(pdec(sv)) end
    local fv = userVar('MA3W_ENCFN')
    if fv ~= nil then fnFeed(pdec(fv)) end
    local av = userVar('MA3W_ALIGN')
    if alVar == nil then alVar = av or ''; if av ~= nil then alLast = 'base'; alignFeed(pdec(av)) end
    elseif av ~= nil and av ~= alVar then alVar = av; alignFeed(pdec(av)) end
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
    for _, n in ipairs(XFAD) do if vals[n] then put('/Page' .. page .. '/Fader' .. n, vals[n]) end end
    for _, n in ipairs(EXECS) do if execs and execs[n] then put('EXEC' .. n, execs[n]) end end
    if cmd ~= nil then put('CMDLINE', clean(cmd)) end
    for _, kv in ipairs(SEQL) do put(kv[1], kv[2]) end
    for _, kv in ipairs(MSL) do put(kv[1], kv[2]) end
    for _, kv in ipairs(PFXL) do put(kv[1], kv[2]) end
    for _, kv in ipairs(PBL) do put(kv[1], kv[2]) end
    for _, kv in ipairs(SQL) do put(kv[1], kv[2]) end
    put('SCRDBG', ''); put('SEQPROPS', '')
    put('ALDBG', '')
    if PFXDBG then put('PFXDBG', table.concat(PFXDBG, ' ## ')) end
    put('PRISMDBG', table.concat(PRISMDBG, ' ## '))   -- v93: diagnostyka wylaczona (czysci ~60 kB w pamieci mostu i na iPadzie)
    if SCR7[1] then put('SCR7', SCR7[1]); put('SCR7V', SCR7[2] or '') end
    do local fl = {}; for ex, pg in pairs(FIXMAP) do fl[#fl + 1] = ex .. ':' .. pg end; table.sort(fl); put('FIX', table.concat(fl, ',')) end
    if not liveSep then for _, kv in ipairs(LIVEL) do put(kv[1], kv[2]) end end   -- v68: onPC - LIVE idzie osobnym malym plikiem
    if pools and poolKeys then for _, k in ipairs(poolKeys) do put(k, pools[k]) end end
    if lays and layKeys then for _, k in ipairs(layKeys) do put(k, lays[k]) end end
    if sel ~= nil then local a, b = sel:match('^([^#]*)#?(.*)$'); put('SEL', a or ''); put('SELX', b or '') end
    if types ~= nil then
        put('TYPEN', #types)
        for i, t in ipairs(types) do
            put('TYPE' .. i, clean(t.name) .. '|' .. table.concat(t.fids, ','))
            put('TATTRN' .. i, #t.attrs)
            put('TPRISM' .. i, t.prism or '')   -- v100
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
-- ===== v39: automatyczna linia OSC (Menu - In & Out - OSC) w trybie sieciowym =====
local oscPN = function(h)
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
local function oscProp(h, want)            -- nazwa wlasciwosci bez spacji/podkreslen, np. 'destinationip'
    for _, nm in ipairs(oscPN(h)) do
        local k = nm:lower():gsub('[%s_]', '')
        if k == want then return nm end
    end
    return nil
end
local function oscGet(h, nm) local ok, v = pcall(function() return h:Get(nm) end); if ok then return v end; return prop(h, nm) end
local function oscYes(v) local s = tostring(v or ''):lower(); return s == 'yes' or s == 'true' or s == '1' or s == 'on' end
local function oscSet(h, want, v, isBool)
    local nm = oscProp(h, want)
    if not nm then return false, want .. '?' end
    local tries = isBool and {true, 'Yes', 'true', 1} or {v}
    for _, t in ipairs(tries) do
        pcall(function() h:Set(nm, t) end)
        local now = oscGet(h, nm)
        if isBool then if oscYes(now) then return true end
        elseif tostring(now):lower() == tostring(v):lower() or tonumber(now) ~= nil and tonumber(now) == tonumber(v) then return true end
    end
    return false, nm
end
local function oscClass(h) local ok, c = pcall(function() return h:GetClass() end); return ok and c or '' end
local function oscKids(h)
    local t = {}
    local ok, n = pcall(function() return h:Count() end)
    if ok and tonumber(n) then for i = 1, n do local okc, c = pcall(function() return h:Ptr(i) end); if okc and c then t[#t + 1] = c end end end
    return t
end
-- szukamy obiektu z liniami OSC (klasa OSCBase albo rodzic obiektow OSCData)
local function oscBase()
    local roots = {}
    pcall(function() roots[#roots + 1] = ShowData() end)
    pcall(function() roots[#roots + 1] = Root() end)
    local queue = {}
    for _, r in ipairs(roots) do queue[#queue + 1] = {r, 0} end
    local seen, n = {}, 0
    while #queue > 0 and n < 4000 do
        local it = table.remove(queue, 1); local h, d = it[1], it[2]; n = n + 1
        if not seen[h] then
            seen[h] = true
            local cls = oscClass(h)
            if cls == 'OSCBase' then return h end
            local kids = oscKids(h)
            if kids[1] and oscClass(kids[1]) == 'OSCData' then return h end
            if d < 3 then for _, c in ipairs(kids) do queue[#queue + 1] = {c, d + 1} end end
        end
    end
    return nil
end
local function oscAuto(onpc)
    local base = oscBase()
    if not base then say('AUTO OSC: nie znalazlem ustawien OSC w show - ustaw linie recznie'); return end
    local lines = oscKids(base)
    local port = onpc and ONPC_PORT or OSC_PORT
    -- 1) nasza linia: nazwa MA3Wing albo prefix gma3 + nasz port
    local mine, idx = nil, nil
    for i, l in ipairs(lines) do
        local nmP, pfP, ptP = oscProp(l, 'name'), oscProp(l, 'prefix'), oscProp(l, 'port')
        local nm = nmP and tostring(oscGet(l, nmP)) or ''
        if nm == 'MA3Wing' then mine, idx = l, i; break end
        if not mine and pfP and ptP and tostring(oscGet(l, pfP)) == 'gma3' and tonumber(oscGet(l, ptP)) == port then mine, idx = l, i end
    end
    local created = false
    if not mine then
        local ok, l = pcall(function() return base:Acquire() end)
        if not ok or not l then say('AUTO OSC: nie moge dodac linii (' .. tostring(l) .. ') - ustaw recznie'); return end
        mine, created = l, true
        lines = oscKids(base)
        for i, x in ipairs(lines) do if x == l then idx = i end end
        idx = idx or #lines
    end
    -- 2) ustawienia linii (jak w instrukcji: jedna linia na porcie OSC_PORT)
    local bad = {}
    local function chk(ok, what) if not ok then bad[#bad + 1] = what end end
    pcall(function() mine:Set('Name', 'MA3Wing') end)
    local ipP = oscProp(mine, 'destinationip')
    local curIp = ipP and tostring(oscGet(mine, ipP)) or ''
    local ip = LAPTOP_IP ~= '' and LAPTOP_IP or ((curIp ~= '' and not curIp:find('^127%.')) and curIp or '255.255.255.255')
    if onpc then ip = '127.0.0.1' end
    chk(oscSet(mine, 'destinationip', ip), 'Destination IP')
    do local okm = oscSet(mine, 'mode', 'UDP'); local mp = oscProp(mine, 'mode')
       if not okm and mp and not tostring(oscGet(mine, mp)):lower():find('udp', 1, true) and tostring(oscGet(mine, mp)) ~= '0' then chk(false, 'Mode') end end
    chk(oscSet(mine, 'port', port), 'Port')
    chk(oscSet(mine, 'prefix', 'gma3'), 'Prefix')
    chk(oscSet(mine, 'receive', nil, true), 'Receive')
    chk(oscSet(mine, 'receivecommand', nil, true), 'Receive Command')
    if onpc then                           -- onPC: wtyczka oddaje dane plikiem, wysylanie niepotrzebne (port 9000 = most)
        local sp = oscProp(mine, 'send')
        if sp then for _, v in ipairs({false, 'No', 'false', 0}) do pcall(function() mine:Set(sp, v) end); if not oscYes(oscGet(mine, sp)) then break end end end
    else
        chk(oscSet(mine, 'send', nil, true), 'Send')
        -- v46: bez Send Command = Yes konsola odrzuca SendOSC ("SendOSC failed for OSCData")
        chk(oscSet(mine, 'sendcommand', nil, true), 'Send Command')
    end
    -- 3) wlaczenie wejscia/wyjscia OSC i interfejs (loopback blokuje siec)
    chk(oscSet(base, 'enableinput', nil, true), 'Enable Input')
    chk(oscSet(base, 'enableoutput', nil, true), 'Enable Output')
    local ifP = oscProp(base, 'interface')
    local ifNow = ifP and tostring(oscGet(base, ifP)) or ''
    local wantIf = OSC_IFACE   -- v47: Interface ustawiasz recznie (In & Out - OSC); '' = wtyczka go nie rusza
    if wantIf ~= '' and ifP and not ifNow:lower():find(wantIf:lower(), 1, true) then
        pcall(function() base:Set(ifP, wantIf) end)
        ifNow = tostring(oscGet(base, ifP))
        if not ifNow:lower():find(wantIf:lower(), 1, true) then
            -- interfejs to zwykle odnosnik do obiektu: szukamy obiektu o tej nazwie i podajemy jego uchwyt / adres
            local found = nil
            local q, seen, n = {}, {}, 0
            pcall(function() q[#q + 1] = {Root(), 0} end)
            while #q > 0 and n < 6000 and not found do
                local it = table.remove(q, 1); local h, d = it[1], it[2]; n = n + 1
                if not seen[h] then
                    seen[h] = true
                    local okn, nm = pcall(function() return h.name end)
                    local cls = oscClass(h)
                    if okn and nm and tostring(nm):lower():find(wantIf:lower(), 1, true) and cls:lower():find('interface', 1, true) then found = h end
                    if d < 4 then for _, c in ipairs(oscKids(h)) do q[#q + 1] = {c, d + 1} end end
                end
            end
            local ifOk = false
            if found then
                -- MA trzyma tu adres obiektu z Root.Interfaces (np. "3.1"); '0.0' = brak
                local before = tostring(oscGet(base, ifP))
                local okr0, ad0 = pcall(function() return found:ToAddr() end)
                if okr0 and ad0 and before == tostring(ad0):gsub('^%a+%s+', '') then ifOk = true end   -- juz ustawiony
                local oka, ad = pcall(function() return found:ToAddr() end)
                ad = oka and ad and tostring(ad) or ''
                local rel = ad:gsub('^%a+%s+', '')
                local cands = {found, rel, ad}
                local okI, ix = pcall(function() return found:Index() end)
                if okI and ix then cands[#cands + 1] = tonumber(ix); cands[#cands + 1] = '3.' .. tostring(ix) end
                for _, c in ipairs(ifOk and {} or cands) do
                    if c ~= nil and c ~= '' then
                        pcall(function() base:Set(ifP, c) end)
                        local now = tostring(oscGet(base, ifP))
                        if (now ~= before or now == rel) and now ~= '0.0' and now ~= '' and now ~= 'nil' then ifOk = true; break end
                    end
                end
                local okn, fnm = pcall(function() return found.name end)
                ifNow = tostring(oscGet(base, ifP)) .. ' (' .. tostring(okn and fnm or '?') .. ')'
            end
            if not ifOk then
                bad[#bad + 1] = 'Interface (' .. wantIf .. ')'
                -- zapis diagnostyki (tylko gdy da sie pisac pliki, np. onPC)
                pcall(function()
                    local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-oscdump.txt]], 'w')
                    if not f then return end
                    local okb, bad2 = pcall(function() return base:ToAddr() end)
                    f:write('== OSC base ', tostring(okb and bad2 or ''), ' class ', oscClass(base), '\n')
                    for _, nm in ipairs(oscPN(base)) do
                        local okt, ty = pcall(function() return base:PropertyType(nm) end)
                        f:write(nm, ' = ', tostring(oscGet(base, nm)), '  [', tostring(okt and ty or '?'), ']\n')
                    end
                    f:write('== obiekty z "interface"/"net" w klasie (glebokosc 4)\n')
                    local q2, seen2, c2 = {{Root(), 0, 'Root'}}, {}, 0
                    while #q2 > 0 and c2 < 6000 do
                        local it = table.remove(q2, 1); local h, d, path = it[1], it[2], it[3]; c2 = c2 + 1
                        if not seen2[h] then
                            seen2[h] = true
                            local cls = oscClass(h)
                            local okn, nm = pcall(function() return h.name end)
                            if d <= 2 or cls:lower():find('interface', 1, true) or cls:lower():find('net', 1, true) then
                                local okad, ad = pcall(function() return h:ToAddr() end)
                                f:write(string.rep('  ', d), tostring(okn and nm or '?'), '  {', cls, '}  ', tostring(okad and ad or ''), '\n')
                            end
                            if d < 4 then for _, c in ipairs(oscKids(h)) do q2[#q2 + 1] = {c, d + 1, path} end end
                        end
                    end
                    f:close()
                end)
            end
        end
    end
    OSC_LINE = idx
    say(string.format('AUTO OSC: linia %d "MA3Wing" %s -> %s:%d prefix gma3, interfejs: %s', idx, created and 'dodana' or 'zaktualizowana', ip, port, ifNow ~= '' and ifNow or '?'))
    if ip == '255.255.255.255' then say('AUTO OSC: brak LAPTOP_IP - wysylam broadcastem; wpisz na gorze wtyczki LAPTOP_IP = adres laptopa') end
    if #bad > 0 then say('AUTO OSC: sprawdz recznie w Menu - In & Out - OSC: ' .. table.concat(bad, ', ')) end
end
-- ===== tryb sieciowy (konsola): tylko zmiany, paczkami przez SendOSC "/ma3wing,s,..." =====
local netLast = {}
-- v45: MA czyta '=' (i inne znaki) w SendOSC jako skladnie komendy ("Illegal property") - kodujemy wszystko poza bezpiecznymi znakami
local function enc(s) return (s:gsub('[^%w%.%-_/: ]', function(c) return string.format('%%%02X', c:byte()) end)) end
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
        if k ~= 'CMDLINE' and netLast[k] ~= v then   -- v46: fadery tez (konsola wysyla je w innym formacie niz /PageX/FaderY)
            netLast[k] = v
            local item = enc(k .. '=' .. v)
            if #item <= 600 then
                if size + #item > 700 then flush() end
                chunk[#chunk + 1] = item; size = size + #item + 3
            else
                -- v79: dluga wartosc (LIVE, SELX, PFX...) - MA odrzuca za dlugi SendOSC; dzielimy na czesci "k#i/n=..." (most je sklada)
                local parts, pos = {}, 1
                while pos <= #v do
                    local len = 480
                    local piece = v:sub(pos, pos + len - 1)
                    while #enc(piece) > 560 and len > 20 do len = math.floor(len / 2); piece = v:sub(pos, pos + len - 1) end
                    parts[#parts + 1] = piece; pos = pos + len
                end
                for i, piece in ipairs(parts) do
                    flush()
                    chunk[1] = enc(k .. '#' .. i .. '/' .. #parts .. '=' .. piece); size = #chunk[1]
                    flush()
                end
            end
        end
    end
    flush()
    return sent
end

-- v73: lista zafiksowanych egzekutorow z profilu (UserProfile -> ExecutorFixation)
local function fixScan()
    -- MA trzyma Fix jako wlasciwosc egzekutora (FIX = Yes); szukamy na wszystkich stronach
    local okl, pages = pcall(ObjectList, 'Page 1 Thru 200')
    if not okl or type(pages) ~= 'table' then return false end
    local map = {}
    for _, pg in ipairs(pages) do
        local pno = tonumber(prop(pg, 'no'))
        if pno then
            for _, ex in ipairs(children(pg)) do
                local okf, fx = pcall(function() return ex:Get('Fix') end)
                local fv = okf and fx
                if fv == true or fv == 1 or tostring(fv) == 'Yes' or tostring(fv) == 'true' then
                    local n = tonumber(prop(ex, 'no'))
                    if n and map[n] == nil then map[n] = pno end
                end
            end
        end
    end
    local a, b = {}, {}
    for k, v in pairs(map) do a[#a + 1] = k .. ':' .. v end
    for k, v in pairs(FIXMAP) do b[#b + 1] = k .. ':' .. v end
    table.sort(a); table.sort(b)
    local ch = table.concat(a, ',') ~= table.concat(b, ',')
    FIXMAP = map
    if ch then fixHandlesReset() end
    return ch
end
-- v77: jakich urzadzen dotyczy preset (Position/Gobo/Color/Focus) -> PFXt.n = lista FID; apka dopasowuje presety do layoutu
PFXL = {}
local pfxQueue, pfxCache, pfxDumped, pfxSig = {}, {}, false, nil
local function fidRanges(ids)
    table.sort(ids)
    local out, i = {}, 1
    while i <= #ids do
        local j = i
        while j < #ids and ids[j + 1] == ids[j] + 1 do j = j + 1 end
        out[#out + 1] = (j > i) and (ids[i] .. '-' .. ids[j]) or tostring(ids[i])
        i = j + 1
    end
    return table.concat(out, ',')
end
PFXDBG = nil   -- v97: diagnostyka dopasowania presetow (pierwsze presety) -> MA3Wing-show.txt
local pfxDbgN = 0
local function pdbg(t) PFXDBG = PFXDBG or {}; if #PFXDBG < 40 then PFXDBG[#PFXDBG + 1] = clean(t):gsub(',', ' '); PFXDIRTY = true end end
local uiFid = {}
local uiKeysSaid = false
local function fidOfSub(sub)
    if sub == nil or type(sub) == 'string' or type(sub) == 'number' then return nil end
    local f = tonumber(prop(sub, 'fid'))
    if not f then local okf, f0 = pcall(function() return sub:Get('FID', Enums.Roles.Edit) end); f = okf and tonumber((tostring(f0 or ''):match('^(%d+)'))) end
    if not f then local a = addrOf(sub):match('^Fixture%s+(%d+)'); f = tonumber(a) end
    if not f then local okp, par = pcall(function() return sub:Parent() end); if okp and par then f = tonumber(prop(par, 'fid')) end end
    return f
end
function fidOfUi(ui)   -- UI kanal -> numer urzadzenia (FID), z pamiecia
    if uiFid[ui] ~= nil then return uiFid[ui] or nil end
    local f = nil
    local ok, u = pcall(GetUIChannel, ui)
    if ok and type(u) == 'table' then
        for _, k in ipairs({'sub_fixture_index', 'subfixture_index', 'subfixtureindex', 'sf_index'}) do
            local n = tonumber(u[k]); if n then local oks, sub = pcall(GetSubfixture, n); if oks then f = fidOfSub(sub) end; if f then break end end
        end
        if not f then for _, k in ipairs({'sub_fixture', 'subfixture', 'fixture'}) do f = fidOfSub(u[k]); if f then break end end end
        if not f and not uiKeysSaid then
            uiKeysSaid = true
            local keys = {}; for kk, vv in pairs(u) do keys[#keys + 1] = tostring(kk) .. ':' .. type(vv) end
            pdbg('UICHANNEL pola: ' .. table.concat(keys, ' '))
        end
    elseif not uiKeysSaid then uiKeysSaid = true; pdbg('GetUIChannel(' .. tostring(ui) .. ') -> ' .. tostring(ok) .. ' ' .. type(u)) end
    uiFid[ui] = f or false
    return f
end
local function presetFids(h)
    local ok, d = pcall(GetPresetData, h, false, true)
    local ok2, d2 = ok, d
    if not ok or type(d) ~= 'table' then ok, d = pcall(GetPresetData, h) end
    if pfxDbgN < 4 then
        pfxDbgN = pfxDbgN + 1
        pdbg('PRESET ' .. tostring(prop(h, 'name')) .. ' no=' .. tostring(prop(h, 'no')) .. ' gpd(h false true)=' .. tostring(ok2) .. ' ' .. type(d2) .. ' gpd(h)=' .. tostring(ok) .. ' ' .. type(d))
        if type(d) == 'table' then
            local n = 0
            for k, v in pairs(d) do
                n = n + 1; if n > 8 then break end
                local sub = ''
                if type(v) == 'table' then local m = 0; for k2, v2 in pairs(v) do m = m + 1; if m > 8 then break end; sub = sub .. ' ' .. tostring(k2) .. '=' .. (type(v2) == 'table' and '{t}' or tostring(v2)) end end
                pdbg('  k=' .. tostring(k) .. '(' .. type(k) .. ') v=' .. type(v) .. sub)
            end
        else pdbg('  data=' .. tostring(d)) end
    end
    if not ok or type(d) ~= 'table' then return nil end
    if not pfxDumped then
        pfxDumped = true
        pcall(function()
            local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-presetdump.txt]], 'w')
            if not f then return end
            local cnt = 0
            local function dmp(t, ind, depth)
                for k, v in pairs(t) do
                    cnt = cnt + 1; if cnt > 200 then return end
                    f:write(ind, tostring(k), ' (', type(k), ') = ', type(v) == 'table' and '{table}' or tostring(v), '\n')
                    if type(v) == 'table' and depth < 3 then dmp(v, ind .. '  ', depth + 1) end
                end
            end
            f:write('preset ', addrOf(h), '\n'); dmp(d, '', 0); f:close()
        end)
    end
    local seen, ids = {}, {}
    local function addFid(f) f = tonumber(f); if f and f > 0 and not seen[f] then seen[f] = true; ids[#ids + 1] = f end end
    for k, v in pairs(d) do
        if type(v) == 'table' then
            local f = v.fid or v.FID or v.fixture_id
            if f then addFid(f) end
        end
        if type(k) == 'number' and k >= 1 then
            -- v99: klucz to numer UI kanalu (ui_channel_index), NIE numer subfixture - stad bledne dopasowania
            local ui = (type(v) == 'table' and tonumber(v.ui_channel_index)) or k
            addFid(fidOfUi(ui))
        end
    end
    return ids
end
local pfxNext = 0
local function pfxTick()
    if #pfxQueue == 0 then
        if os.clock() < pfxNext then return false end
        pfxNext = os.clock() + 300   -- v78: pelny przeglad presetow co ~5 min (GetPresetData bywa ciezkie)
        for _, t in ipairs({2, 3, 4, 6}) do
            local ok, l = pcall(ObjectList, 'Preset ' .. t .. '.1 Thru ' .. t .. '.' .. POOL_MAX)
            if not ok or type(l) ~= 'table' or #l == 0 then l = viaDataPool('PRE', t) end   -- v97: jak w puli presetow - ObjectList bywa puste
            for _, h in ipairs(l or {}) do pfxQueue[#pfxQueue + 1] = {t, h} end
        end
        if pfxDbgN == 0 then pdbg('QUEUE ' .. #pfxQueue) end
        if #pfxQueue == 0 then pfxNext = os.clock() + 20; return false end   -- nic nie znaleziono: sprobuj znowu niedlugo
    end
    local changed = false
    local t0 = os.clock()
    for _ = 1, 3 do   -- v78: maks. 3 presety i ~15 ms na raz, zeby nie spowalniac LIVE i zaznaczenia
        if os.clock() - t0 > 0.015 then break end
        local it = table.remove(pfxQueue, 1)
        if not it then break end
        local t, h = it[1], it[2]
        local no = tonumber(prop(h, 'no'))
        if no then
            local ids = presetFids(h)
            local v = ids and fidRanges(ids) or ''
            if pfxDbgN <= 4 and #(PFXDBG or {}) < 40 then pdbg('  -> PFX' .. t .. '.' .. no .. '=' .. v) end
            local key = 'PFX' .. t .. '.' .. no
            if pfxCache[key] ~= v then pfxCache[key] = v; changed = true end
        end
    end
    if changed then
        local nl = {}
        for k, v in pairs(pfxCache) do nl[#nl + 1] = {k, v} end
        table.sort(nl, function(a, b) return a[1] < b[1] end)
        PFXL = nl
    end
    return changed
end
-- v80: zakladka "Playbacks" w apce = strona egzekutorow z "playback" w nazwie
-- PB = "nrStrony|nazwa#nr~nazwa~kolor~wartosc;..." (wszystkie egzekutory z przypisanym obiektem)
PBL = {}
-- strona i kolumny zakladki Playbacks: Page 1, Wing 6 = kolumny 76-90 (egzekutory 176-190, 276-290, 376-390, 476-490)
local PB_PAGE, PB_COL_FROM, PB_COL_TO, PB_NAME = 1, 76, 90, 'Wing 6'
local pbPage, pbNo, pbName, pbFind, pbEx = nil, nil, '', 0, {}
local function pbUpdate()
    pbFind = pbFind - 1
    if pbFind <= 0 then
        pbFind = 15
        pbPage, pbNo, pbName = nil, nil, ''
        local ok, pages = pcall(ObjectList, 'Page 1 Thru 200')
        if ok and type(pages) == 'table' then
            for _, pg in ipairs(pages) do
                if tonumber(prop(pg, 'no')) == PB_PAGE then pbPage = pg; pbNo = PB_PAGE; pbName = PB_NAME; break end
            end
        end
        pbEx = {}   -- egzekutory z obiektem (lista odswiezana co ~5 s, wartosci co 0.3 s)
        if pbPage then
            for _, ex in ipairs(children(pbPage)) do
                local no = tonumber(prop(ex, 'no'))
                local obj = prop(ex, 'object')
                local col = no and no % 100 or 0
                if no and col >= PB_COL_FROM and col <= PB_COL_TO and obj ~= nil and type(obj) ~= 'string' then
                    -- v82: funkcja fadera (Master/Temp...), funkcja klawisza (Toggle/Go+/SelectFixtures...), rodzaj obiektu (G grupa / S sekwencja)
                    local function disp(k) local okd, d = pcall(function() return ex:Get(k, Enums.Roles.Display) end); return okd and clean(d or '') or '' end
                    local cls = oscClass(obj)
                    pbEx[#pbEx + 1] = {no, ex, clean(prop(obj, 'name')), appearanceColor(obj), disp('Fader'), disp('KeyPress'), cls == 'Group' and 'G' or (cls == 'Sequence' and 'S' or '')}
                end
            end
        end
    end
    local v = ''
    if pbPage and pbNo then
        local items = {}
        for _, e in ipairs(pbEx) do
            local okv, fv = pcall(function() return e[2]:GetFader({}) end)
            items[#items + 1] = e[1] .. '~' .. e[3] .. '~' .. e[4] .. '~' .. ((okv and type(fv) == 'number') and string.format('%.0f', fv) or '') .. '~' .. (e[5] or '') .. '~' .. (e[6] or '') .. '~' .. (e[7] or '')
        end
        v = pbNo .. '|' .. clean(pbName) .. '#' .. table.concat(items, ';')
    end
    if (PBL[1] and PBL[1][2]) ~= v then PBL = {{'PB', v}}; return true end
    return false
end
-- v85: ktore sekwencje graja (+ biezace cue) i ktora jest zaznaczona -> SQRUN = "nr:cue;..." , SQSEL = nr
SQL = {}
local function sqUpdate()
    local run = {}
    for _, e in ipairs(seqHandles) do
        local okr, r = pcall(function() return e[2]:HasActivePlayback() end)
        if okr and r then
            local cur = prop(e[2], 'currentcue')
            local cno = (cur ~= nil and type(cur) ~= 'string') and tonumber(prop(cur, 'no')) or nil
            local cnm = (cur ~= nil and type(cur) ~= 'string') and clean(prop(cur, 'name') or ''):gsub('[:,]', ' ') or ''
            run[#run + 1] = e[1] .. ':' .. ((cno and cno > 0) and string.format('%g', cno / 1000) or '') .. ':' .. cnm   -- v92: + nazwa cue
        end
    end
    local sel = ''
    local oks, sq = pcall(SelectedSequence)
    if oks and sq ~= nil and type(sq) ~= 'string' then sel = tostring(tonumber(prop(sq, 'no')) or '') end
    local a, b = table.concat(run, ';'), sel
    if (SQL[1] and SQL[1][2]) ~= a or (SQL[2] and SQL[2][2]) ~= b then SQL = {{'SQRUN', a}, {'SQSEL', b}}; return true end
    return false
end
-- v71: fadery sekcji Master = specjalne egzekutory profilu (SpecialExecutorPages -> strona 1);
-- dwa pierwsze z ustawionym FADER to "Master" i "X-Fade" konsoli. Wysylamy: MSF1/MSF2 = nazwa|adres|wartosc
MSL = {}
local MS_POOL = {MasterSelected = 1, MasterGrand = 2, MasterSpeed = 3, MasterPlayback = 4, MasterTiming = 5}
local msHandles = {}
local function msScan()
    local okp, prof = pcall(CurrentProfile)
    if not okp or not prof then return {} end
    local okq, pages = pcall(function() return prof:Ptr(Enums.UserProfileChildIndex.SpecialExecutorPages + 1) end)
    if not okq or not pages then okq, pages = pcall(function() return prof:Ptr(7) end) end
    if not okq or not pages then return {} end
    local okg, page = pcall(function() return pages:Ptr(1) end)
    if not okg or not page then return {} end
    local out, k = {}, 0
    local okc, cnt = pcall(function() return page:Count() end)
    for i = 1, math.min(tonumber(okc and cnt) or 0, 40) do
        local oki, se = pcall(function() return page:Ptr(i) end)
        if oki and se then
            local okf, fd = pcall(function() return se:Get('Fader', Enums.Roles.Display) end)
            fd = okf and tostring(fd or '') or ''
            if fd ~= '' and fd ~= 'None' then
                local okd, dn = pcall(function() return se:Get('Name', Enums.Roles.Display) end)
                dn = okd and tostring(dn or '') or ''
                local cls, no, nm = dn:match(':%s*(%a+)%s+(%d+)%s+\'(.*)\'')
                local pool = cls and MS_POOL[cls]
                if pool then
                    k = k + 1
                    out[k] = {name = nm, addr = 'Master ' .. pool .. '.' .. no}
                    if k >= 2 then break end
                end
            end
        end
    end
    return out
end
local msList, msTick = {}, 0
local function msUpdate()
    msTick = msTick + 1
    if msTick % 4 == 1 then local ok, l = pcall(msScan); if ok then msList = l end end
    local nl = {}
    for i, m in ipairs(msList) do
        local h = msHandles[m.addr]
        if h == nil then local ok, l = pcall(ObjectList, m.addr); h = (ok and type(l) == 'table' and l[1]) or false; msHandles[m.addr] = h end
        local v = h and tonumber((tostring(prop(h, 'normedvalue') or ''):match('[%d%.]+'))) or nil
        local col = h and appearanceColor(h) or ''
        nl[#nl + 1] = {'MSF' .. i, clean(m.name) .. '|' .. m.addr .. '|' .. (v and string.format('%.0f', v) or '') .. '|' .. col}
    end
    local a, b = {}, {}
    for _, kv in ipairs(nl) do a[#a + 1] = kv[2] end
    for _, kv in ipairs(MSL) do b[#b + 1] = kv[2] end
    if table.concat(a, ';') ~= table.concat(b, ';') then MSL = nl; return true end
    return false
end
-- v69: diagnostyka - gdzie MA trzyma przypisanie faderow sekcji Master (Master / X-Fade)
local function masterDump()
    local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-masterdump.txt]], 'w')
    if not f then return end
    local function addr(h) local ok, a = pcall(function() return h:ToAddr() end); return ok and tostring(a) or '?' end
    local function props(h, ind)
        local okc, cnt = pcall(function() return h:PropertyCount() end)
        if not okc or not tonumber(cnt) then return end
        for i = 0, math.min(cnt, 60) - 1 do
            pcall(function()
                local nm = h:PropertyName(i)
                local okg, v = pcall(function() return h:Get(nm, Enums.Roles.Display) end)
                if not okg or v == nil then okg, v = pcall(function() return h:Get(nm) end) end
                local sv = tostring(okg and v or '?')
                if sv ~= '' and sv ~= '?' and sv ~= 'nil' then f:write(ind, tostring(nm), ' = ', sv, '\n') end
            end)
        end
    end
    local queue, seen, n, hits = {}, {}, 0, 0
    pcall(function() queue[#queue + 1] = {Root(), 0, 'Root'} end)
    while #queue > 0 and n < 20000 and hits < 80 do
        local it = table.remove(queue, 1); local h, d, path = it[1], it[2], it[3]; n = n + 1
        if n % 400 == 0 then coroutine.yield(0.01) end
        if h ~= nil and not seen[h] then
            seen[h] = true
            local cls = oscClass(h)
            local nm = tostring(prop(h, 'name') or '')
            local low = (cls .. ' ' .. nm):lower()
            if low:find('master') or low:find('xfade') or low:find('crossfade') then
                hits = hits + 1
                f:write('=== ', path, '  [', cls, '] "', nm, '"  ', addr(h), '\n')
                props(h, '    ')
                for i, k in ipairs(oscKids(h)) do
                    if i > 24 then f:write('    ...\n'); break end
                    f:write('  - [', oscClass(k), '] "', tostring(prop(k, 'name') or ''), '"  ', addr(k), '\n')
                    props(k, '      ')
                end
            end
            if d < 6 and cls ~= 'Fixture' and cls ~= 'SubFixture' and cls ~= 'Cue' and cls ~= 'Part' then
                for i, c in ipairs(oscKids(h)) do
                    if i > 300 then break end
                    queue[#queue + 1] = {c, d + 1, path .. '/' .. tostring(prop(c, 'name') or oscClass(c))}
                end
            end
        end
    end
    f:write('--- przejrzano ', n, ' obiektow\n')
    -- v70: profil uzytkownika (sekcja Master = specjalne egzekutory / custom master section)
    local okp, prof = pcall(CurrentProfile)
    if okp and prof then
        local q, m = {{prof, 0, 'Profile'}}, 0
        while #q > 0 and m < 3000 do
            local it = table.remove(q, 1); local h, d, path = it[1], it[2], it[3]; m = m + 1
            if m % 300 == 0 then coroutine.yield(0.01) end
            local cls = oscClass(h)
            local nm = tostring(prop(h, 'name') or '')
            f:write(string.rep('  ', d), '[', cls, '] "', nm, '" ', addr(h), '\n')
            local low = (cls .. ' ' .. nm .. ' ' .. path):lower()
            if low:find('special') or low:find('master') or low:find('custom') then props(h, string.rep('  ', d) .. '    ') end
            if d < 4 then
                for i, c in ipairs(oscKids(h)) do
                    if i > 60 then break end
                    q[#q + 1] = {c, d + 1, path .. '/' .. nm}
                end
            end
        end
    end
    f:close()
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
    -- v40: wybor pracy - Konsola albo onPC (ustawia tryb i adres w linii OSC)
    local mode = nil
    if ASK_MODE then
        local okm, r = pcall(MessageBox, {title = 'MA3 Wing', message = 'Z czego teraz korzystasz?',
            commands = {{value = 1, name = 'Konsola'}, {value = 2, name = 'onPC'}, {value = 0, name = 'Anuluj'}}})
        if okm and type(r) == 'table' then mode = tonumber(r.result) end
        if mode == 0 then say('anulowano - wtyczka nie wystartowala'); return end
        if mode == nil then say('okienko Konsola/onPC niedostepne (' .. tostring(r) .. ') - wybieram tryb automatycznie, bez zmian w OSC') end
    end
    local net = FORCE_NET or mode == 1
    if mode == 2 and AUTO_OSC then
        local oka, ea = pcall(oscAuto, true)
        if not oka then say('AUTO OSC (onPC): ' .. tostring(ea)) end
    end
    if not net then
        local okw, errw = false, 'brak biblioteki io'
        if type(io) == 'table' and type(io.open) == 'function' then okw, errw = writeState(file, pageNumber(), {}) end
        if not okw then net = true; say('nie moge zapisac pliku (' .. tostring(errw) .. ') - przechodze na tryb sieciowy') end
    end
    if net then
        netLast = {}
        if AUTO_OSC then local oka, ea = pcall(oscAuto, false); if not oka then say('AUTO OSC: blad ' .. tostring(ea) .. ' - ustaw linie recznie') end end
        netSendRaw(enc('HELLO=1'))
        say('start (v107), TRYB SIECIOWY: SendOSC przez linie OSC ' .. OSC_LINE .. ' (ustaw w niej IP laptopa z mostem, Send=Yes)')
    else
        say('start (v107), plik: ' .. file .. ', fader 201 = ' .. tostring(faderValue(201)))
    end
    -- (v69/v70 diagnostyka sekcji Master wylaczona - przypisanie czyta msScan)

    local last, lastPage, lastSig, attrs = {}, nil, nil, {}
    local lastResync, resyncInit = nil, false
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
        if not net then mirrorTick(); escTick(); encTick(); fnTick(); seqTick(); liveTick(); cmdqTick() end
        varTick()
        cmd = cmdLine()
        if cmd ~= lastCmd then lastCmd, changed = cmd, true end
        if tick % 50 == 3 then                      -- layouty co ~5 s
            local t0 = os.clock()
            local lo, lk, lsig = layoutScan()
            if lastLaySig == nil then say(string.format('layouty: %d, elementow: %d (skan %.1f s)', layoutCount, elementCount, os.clock() - t0)) end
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
        liveSep = not net
        if liveLay ~= 0 and (net and tick % (((liveN or 0) > 200) and 2 or 1) == 0 or (not net and ((liveN or 0) <= 200 or tick % 2 == 0))) then   -- v106: konsola co tik (~10/s), wysylane tylko zmiany   -- konsola: ~5x/s, duze layouty ~2x/s   -- v68: LIVE ~10x/s (duze layouty ~5x/s), tylko gdy iPad patrzy na layout
            local okl, lv = pcall(liveCompute)
            if okl and lv and net then
                -- v106: przy efektach caly LIVE (kilka kB, kilka SendOSC) co probke dlawil lacze -> skoki na iPadzie.
                -- Teraz: pelny stan przy zmianie layoutu i co ~3 s, a pomiedzy tylko zmienione kafle (LIVED).
                local cur, diff = {}, {}
                for e in lv:gmatch('[^;]+') do local k = e:match('^([^:]+):'); if k then cur[k] = e; if liveLastE[k] ~= e then diff[#diff + 1] = e end end end
                for k, _ in pairs(liveLastE) do if not cur[k] then diff[#diff + 1] = k .. ':0:' end end
                liveLastE = cur
                local full = (liveLay ~= liveFullLay) or (tick - liveFullTick >= 30)
                local L1 = LIVEL[1] and LIVEL[1][2] or nil
                if full then liveFullLay, liveFullTick = liveLay, tick; L1 = liveLay .. '#' .. lv end
                local L3 = LIVEL[3] and LIVEL[3][2] or ''
                if not full and #diff > 0 then liveDSeq = liveDSeq + 1; L3 = liveDSeq .. '|' .. liveLay .. '#' .. table.concat(diff, ';') end
                local nl = {{'LIVE', L1 or (liveLay .. '#' .. lv)}, {'LIVEMSG', clean(liveMsg)}, {'LIVED', L3}}
                if nl[1][2] ~= (LIVEL[1] and LIVEL[1][2]) or nl[2][2] ~= (LIVEL[2] and LIVEL[2][2]) or nl[3][2] ~= (LIVEL[3] and LIVEL[3][2]) then
                    LIVEL = nl; changed = true
                end
            elseif okl and lv then
                local nl = {{'LIVE', liveLay .. '#' .. lv}, {'LIVEMSG', clean(liveMsg)}}
                if nl[1][2] ~= (LIVEL[1] and LIVEL[1][2]) or nl[2][2] ~= (LIVEL[2] and LIVEL[2][2]) then
                    LIVEL = nl
                    if liveSep then liveOutWrite(nl[1][2], nl[2][2]) else changed = true end
                end
            elseif not okl then
                say('LIVE: ' .. tostring(lv))
                LIVEL = {{'LIVE', liveLay .. '#'}, {'LIVEMSG', clean('blad: ' .. tostring(lv)):sub(1, 120)}}
                if liveSep then liveOutWrite(LIVEL[1][2], LIVEL[2][2]) else changed = true end
                liveLay = 0
                pcall(function() local f = io.open([[C:\Users\szafr\OneDrive\Desktop\SLT_MA3WING\MA3Wing-livedump.txt]], 'a'); if f then f:write('BLAD LIVE: ', tostring(lv), '\n'); f:close() end end)
            end
        elseif liveLay == 0 and #LIVEL > 0 then
            LIVEL = {}; liveLastE = {}; liveFullLay = -1
            if liveSep then liveOutWrite('0#', '') else changed = true end
        end
        if tick % 3 == 2 then local okm, ch = pcall(msUpdate); if okm and ch then changed = true end end   -- v71: fadery sekcji Master
        if tick % 3 == 1 then local okb, chb = pcall(pbUpdate); if okb and chb then changed = true end end   -- v80: strona Playbacks
        if tick % 4 == 0 then local okq, chq = pcall(sqUpdate); if okq and chq then changed = true end end   -- v85: graja/zaznaczona sekwencja
        if ALDIRTY then ALDIRTY = false; changed = true end   -- v95: diagnostyka Align
        if PFXDIRTY then PFXDIRTY = false; changed = true end   -- v97
        if PRISMDIRTY then PRISMDIRTY = false; changed = true end   -- v101
        if tick == 120 then local okp, ep = pcall(paletteEnsure); if not okp then say('paleta: ' .. tostring(ep)) end end   -- v107
        if tick % 20 == 5 then local oks, ch = pcall(scr7Scan); if not oks then if tick < 100 then say('maly ekran: blad ' .. tostring(ch)) end elseif ch then changed = true end end   -- v90: maly ekran na zywo
        if tick % 10 == 4 then local okx, chx = pcall(pfxTick); if okx and chx then changed = true end end   -- v77: urzadzenia w presetach
        if tick % 50 == 5 then local okf, chf = pcall(fixScan); if okf and chf then changed = true; lastExecSig = nil end end   -- v73: zafiksowane egzekutory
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
        if tick % 3 == 0 then for _, n in ipairs(XFAD) do vals[n] = math.floor(faderValue(n) + 0.5) end end   -- v86
        for _, n in ipairs(XFAD) do if vals[n] == nil then vals[n] = last[n] end; if vals[n] ~= nil and last[n] ~= vals[n] then changed = true end end
        if net and tick % 5 == 4 then               -- v48: most prosi o ponowne wyslanie (restart mostu: A=wszystko, nowy iPad: F=fadery)
            local rv = userVar('MA3W_RESYNC')
            if not resyncInit then resyncInit, lastResync = true, rv
            elseif rv ~= lastResync then
                if rv then
                    if rv:sub(1, 1) == 'F' then
                        for k in pairs(netLast) do if k:sub(1, 5) == '/Page' then netLast[k] = nil end end
                    else netLast = {} end
                    changed = true
                end
                lastResync = rv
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
