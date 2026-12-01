-- MA3WingGobo.lua - eksport obrazkow gobo z show (np. USERGOBO Viperow) do folderu, z ktorego czyta je most MA3 Wing
-- Uruchom raz w onPC. Wynik: folder MA3\gobo  i raport MA3\MA3Wing-goboexp.txt
local function say(t) if Printf then Printf('MA3 Wing Gobo: ' .. t) else print('MA3 Wing Gobo: ' .. t) end end

local function main()
    local dir = 'C:\\Users\\szafr\\OneDrive\\Desktop\\MA3'   -- folder mostu (most przeszukuje go razem z podfolderami)
    local out = dir
    local L = {}
    local function log(t) L[#L + 1] = t end
    local function props(h)
        local t = {}
        local okc, cnt = pcall(function() return h:PropertyCount() end)
        if okc and cnt then
            for i = 0, cnt - 1 do
                local okn, n = pcall(function() return h:PropertyName(i) end)
                if okn and n then
                    local okv, v = pcall(function() return h[n] end)
                    t[#t + 1] = n .. '=' .. tostring(okv and v or '?'):sub(1, 120)
                end
            end
        end
        return table.concat(t, '  ')
    end
    local function name(h) local ok, n = pcall(function() return h.name end); return ok and tostring(n) or '?' end
    local function kids(h)
        local r = {}
        local ok, c = pcall(function() return h:Children() end)
        if ok and type(c) == 'table' then r = c end
        return r
    end

    local okS, sd = pcall(ShowData)
    if not okS or not sd then say('brak ShowData'); return end
    local mp = nil
    for _, c in ipairs(kids(sd)) do if name(c):lower():find('media') then mp = c end end
    if not mp then say('nie znalazlem MediaPools'); return end
    log('MediaPools: ' .. props(mp))
    local exported, seen = 0, 0
    for _, pool in ipairs(kids(mp)) do
        local pn = name(pool)
        log('== pula ' .. pn .. ' (' .. #kids(pool) .. ')')
        local function walk(h, depth)
            for _, it in ipairs(kids(h)) do
                local n = name(it)
                if n:lower():find('viper') or depth > 0 and #kids(it) == 0 and seen < 3 then
                    seen = seen + 1
                    log('-- ' .. pn .. ' / ' .. n)
                    log('   ' .. props(it))
                    if n:lower():find('viper') then
                        local fn = n:gsub('[^%w%._%- ]', '_')
                        local okE, e = pcall(function() return it:Export(out, fn .. '.xml') end)
                        log('   Export -> ' .. tostring(okE) .. ' ' .. tostring(e))
                        if okE then exported = exported + 1 end
                    end
                end
                if depth < 3 then walk(it, depth + 1) end
            end
        end
        walk(pool, 0)
    end
    local f = io.open(dir .. '\\MA3Wing-goboexp.txt', 'w')
    if f then f:write(table.concat(L, '\n'), '\n'); f:close() end
    say('gotowe: obiekty z "viper": ' .. seen .. ', eksport: ' .. exported .. ', raport: ' .. dir .. '\\MA3Wing-goboexp.txt')
end
return main
