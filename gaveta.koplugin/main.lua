--[[
Gaveta: instala/atualiza scripts do repositorio Gavinhas/kindle-gaveta.
Menu: Ferramentas (engrenagem) -> Gaveta
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local JSON = require("json")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ltn12 = require("ltn12")
local logger = require("logger")
local socket = require("socket")
local socketutil = require("socketutil")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local BASE_URL = "https://raw.githubusercontent.com/Gavinhas/kindle-gaveta/main/"
local ALLOWED_ROOT = "/mnt/us/"

local SCREENSHOTS_DIR = "/mnt/us/screenshots"

-- preenchimento de disco (contra OTA)
local FILL_DIR = "/mnt/us/fill_disk"
local FILL_PREFIX = "kfill_"
local RESERVE_MB = 100   -- espaco que deve sobrar livre
local CHUNK_MB = 100     -- tamanho de cada arquivo

local Gaveta = WidgetContainer:extend{
    name = "gaveta",
    is_doc_only = false,
}

------------------------------------------------------------ utilitarios

local function sha256(data)
    local ok, sha2 = pcall(require, "ffi/sha2")
    if ok and sha2 and sha2.sha256 then
        return sha2.sha256(data)
    end
    return nil
end

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

-- aceita so caminhos dentro de /mnt/us/, sem "..", sem aspas/espacos estranhos
local function safeDest(path)
    if type(path) ~= "string" then return false end
    if path:sub(1, #ALLOWED_ROOT) ~= ALLOWED_ROOT then return false end
    if path:find("%.%.") or path:find("[^%w%._%-/ ]") then return false end
    return true
end

local function dirname(path)
    return path:match("^(.*)/[^/]*$") or "/"
end

local function fetch(url)
    local chunks = {}
    local request = {
        url = url,
        method = "GET",
        sink = ltn12.sink.table(chunks),
        headers = { ["User-Agent"] = "gaveta.koplugin" },
    }
    local scheme = url:match("^(%a+):")
    local http = (scheme == "https") and require("ssl.https") or require("socket.http")
    socketutil:set_timeout(15, 60)
    local code, _headers, status = socket.skip(1, http.request(request))
    socketutil:reset_timeout()
    if code ~= 200 then
        return nil, tostring(status or code)
    end
    return table.concat(chunks)
end

local function urlEncodePath(path)
    return (path:gsub("[^%w%-%._~/]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

local function bust(url)
    return url .. "?cb=" .. tostring(os.time())
end

------------------------------------------------------------ manifest

function Gaveta:loadManifest()
    local body, err = fetch(bust(BASE_URL .. "manifest.json"))
    if not body then
        return nil, _("Nao consegui baixar o manifest: ") .. tostring(err)
    end
    local ok, data = pcall(JSON.decode, body)
    if not ok or type(data) ~= "table" or type(data.items) ~= "table" then
        return nil, _("Manifest invalido.")
    end
    -- sucesso: items, covers ; falha: nil, mensagem
    return data.items, data.covers or {}
end

-- "novo" | "atualizar" | "ok"
function Gaveta:itemStatus(item)
    local local_data = readFile(item.dest)
    if not local_data then return "novo" end
    local h = sha256(local_data)
    if h and item.sha256 and h:lower() == item.sha256:lower() then
        return "ok"
    end
    return "atualizar"
end

------------------------------------------------------------ acoes

-- retorna "novo" | "atualizado" | "igual" | nil, erro
function Gaveta:installItem(item)
    if not safeDest(item.dest) then
        return nil, _("destino nao permitido")
    end
    local status = self:itemStatus(item)
    if status == "ok" then return "igual" end

    local body, err = fetch(bust(BASE_URL .. urlEncodePath(item.path)))
    if not body then return nil, _("falha no download: ") .. tostring(err) end

    if item.sha256 then
        local h = sha256(body)
        if h and h:lower() ~= item.sha256:lower() then
            return nil, _("SHA256 nao confere")
        end
    end

    os.execute("mkdir -p '" .. dirname(item.dest) .. "'")
    local tmp = item.dest .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return nil, _("nao consegui gravar o arquivo") end
    f:write(body)
    f:close()
    if not os.rename(tmp, item.dest) then
        os.remove(tmp)
        return nil, _("nao consegui mover o arquivo")
    end
    if item.executable then
        os.execute("chmod +x '" .. item.dest .. "'")
    end
    return (status == "novo") and "novo" or "atualizado"
end

function Gaveta:removeItem(item)
    if not safeDest(item.dest) then return nil, _("destino nao permitido") end
    if not readFile(item.dest) then return "ausente" end
    if os.remove(item.dest) then return "removido" end
    return nil, _("nao consegui apagar")
end

------------------------------------------------------------ rede / wifi

function Gaveta:wifiOffAfter()
    return G_reader_settings:nilOrTrue("gaveta_wifi_off")
end

-- executa fn() com a rede ligada; desliga o Wi-Fi depois se fomos nos que ligamos
function Gaveta:withNetwork(fn, keep_on)
    local was_online = NetworkMgr:isOnline()
    NetworkMgr:runWhenOnline(function()
        fn()
        if not keep_on then self:maybeWifiOff(was_online) end
    end)
    return was_online
end

function Gaveta:maybeWifiOff(was_online)
    if not was_online and self:wifiOffAfter() then
        pcall(function() NetworkMgr:turnOffWifi() end)
    end
end

------------------------------------------------------------ sincronizar tudo

function Gaveta:syncAll()
    self:withNetwork(function()
        local working = InfoMessage:new{ text = _("Gaveta: sincronizando..."), timeout = 0 }
        UIManager:show(working)
        UIManager:forceRePaint()

        local items, err = self:loadManifest()
        if not items then
            UIManager:close(working)
            UIManager:show(InfoMessage:new{ text = err })
            return
        end

        local novos, atualizados, iguais, falhas = {}, {}, {}, {}
        local precisa_reiniciar = false
        for _i, item in ipairs(items) do
            local res, e = self:installItem(item)
            if (res == "novo" or res == "atualizado") and item.restart then
                precisa_reiniciar = true
            end
            if res == "novo" then table.insert(novos, item.name)
            elseif res == "atualizado" then table.insert(atualizados, item.name)
            elseif res == "igual" then table.insert(iguais, item.name)
            else table.insert(falhas, item.name .. " (" .. tostring(e) .. ")") end
        end
        UIManager:close(working)

        local lines = {}
        local function add(titulo, lista)
            if #lista > 0 then
                table.insert(lines, titulo .. " (" .. #lista .. "):")
                for _j, n in ipairs(lista) do table.insert(lines, "  - " .. n) end
            end
        end
        add(_("Instalados"), novos)
        add(_("Atualizados"), atualizados)
        add(_("Sem mudanca"), iguais)
        add(_("Falhas"), falhas)
        if #lines == 0 then lines[1] = _("Manifest vazio.") end
        if precisa_reiniciar then
            table.insert(lines, "")
            table.insert(lines, _("Reinicie o KOReader para aplicar a atualizacao do plugin."))
        end
        UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
    end)
end

------------------------------------------------------------ capas

function Gaveta:syncCovers()
    self:withNetwork(function()
        local working = InfoMessage:new{ text = _("Gaveta: buscando capas..."), timeout = 0 }
        UIManager:show(working)
        UIManager:forceRePaint()

        local items, covers = self:loadManifest()
        if not items then
            UIManager:close(working)
            UIManager:show(InfoMessage:new{ text = covers })
            return
        end
        if #covers == 0 then
            UIManager:close(working)
            UIManager:show(InfoMessage:new{ text = _("Nenhuma capa no repositorio (pasta covers/).") })
            return
        end

        local stats, order = {}, {}
        for i, cover in ipairs(covers) do
            local st = stats[cover.style]
            if not st then
                st = { novo = 0, atualizado = 0, igual = 0, falha = 0, erros = {} }
                stats[cover.style] = st
                table.insert(order, cover.style)
            end
            if i == 1 or i % 5 == 0 then
                UIManager:close(working)
                working = InfoMessage:new{
                    text = _("Gaveta: capas ") .. i .. "/" .. #covers .. "\n" .. cover.style,
                    timeout = 0,
                }
                UIManager:show(working)
                UIManager:forceRePaint()
            end
            local res, e = self:installItem(cover)
            if res == "novo" then st.novo = st.novo + 1
            elseif res == "atualizado" then st.atualizado = st.atualizado + 1
            elseif res == "igual" then st.igual = st.igual + 1
            else
                st.falha = st.falha + 1
                table.insert(st.erros, cover.name .. " (" .. tostring(e) .. ")")
            end
        end
        UIManager:close(working)

        local lines = { _("Capas em ") .. SCREENSHOTS_DIR .. ":" }
        for _i, style in ipairs(order) do
            local st = stats[style]
            table.insert(lines, string.format("%s: %d novas, %d atualizadas, %d iguais%s",
                style, st.novo, st.atualizado, st.igual,
                st.falha > 0 and (", " .. st.falha .. " falhas") or ""))
            for _j, msg in ipairs(st.erros) do
                table.insert(lines, "   ! " .. msg)
            end
        end
        table.insert(lines, "")
        table.insert(lines, _("Escolha a pasta do estilo nas configuracoes de protetor de tela."))
        UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
    end)
end

------------------------------------------------------------ lista de itens

local STATUS_LABEL = {
    novo = "nao instalado",
    atualizar = "atualizar",
    ok = "instalado",
}

function Gaveta:buildMenuItems(items, menu)
    local t = {}
    for _i, item in ipairs(items) do
        local status = self:itemStatus(item)
        table.insert(t, {
            text = item.name,
            mandatory = STATUS_LABEL[status],
            callback = function() self:itemDialog(item, status, items, menu) end,
        })
    end
    return t
end

function Gaveta:itemDialog(item, status, items, menu)
    local dialog
    local function refresh()
        menu:switchItemTable(_("Gaveta"), self:buildMenuItems(items, menu))
    end
    local function run(action)
        UIManager:close(dialog)
        self:withNetwork(function()
            local res, e
            if action == "install" then
                res, e = self:installItem(item)
            else
                res, e = self:removeItem(item)
            end
            local text
            if not res then
                text = item.name .. ": " .. _("erro - ") .. tostring(e)
            elseif res == "novo" then text = item.name .. ": " .. _("instalado em ") .. item.dest
            elseif res == "atualizado" then text = item.name .. ": " .. _("atualizado")
            elseif res == "igual" then text = item.name .. ": " .. _("ja esta na versao mais recente")
            elseif res == "removido" then text = item.name .. ": " .. _("removido")
            else text = item.name .. ": " .. _("nao estava instalado") end
            if item.restart and (res == "novo" or res == "atualizado") then
                text = text .. "\n" .. _("Reinicie o KOReader para aplicar.")
            end
            UIManager:show(InfoMessage:new{ text = text })
            refresh()
        end, true)
    end
    local install_label = (status == "novo") and _("Instalar") or _("Atualizar")
    dialog = ButtonDialog:new{
        title = item.name .. "\n" .. (item.description or "") .. "\n" .. item.dest,
        buttons = {
            { { text = install_label, callback = function() run("install") end } },
            { { text = _("Remover"), callback = function()
                UIManager:close(dialog)
                UIManager:show(ConfirmBox:new{
                    text = _("Remover ") .. item.dest .. "?",
                    ok_callback = function() run("remove") end,
                })
            end } },
            { { text = _("Fechar"), callback = function() UIManager:close(dialog) end } },
        },
    }
    UIManager:show(dialog)
end

function Gaveta:showList()
    local was_online = NetworkMgr:isOnline()
    NetworkMgr:runWhenOnline(function()
        local working = InfoMessage:new{ text = _("Gaveta: carregando lista..."), timeout = 0 }
        UIManager:show(working)
        UIManager:forceRePaint()
        local items, err = self:loadManifest()
        UIManager:close(working)
        if not items then
            UIManager:show(InfoMessage:new{ text = err })
            self:maybeWifiOff(was_online)
            return
        end
        local menu
        menu = Menu:new{
            title = _("Gaveta"),
            item_table = {},
            is_borderless = true,
            is_popout = false,
            covers_fullscreen = true,
            close_callback = function() self:maybeWifiOff(was_online) end,
        }
        menu:switchItemTable(_("Gaveta"), self:buildMenuItems(items, menu))
        UIManager:show(menu)
    end)
end

------------------------------------------------------------ disco (filler)

local function freeMB()
    local p = io.popen("df -k /mnt/us 2>/dev/null | awk 'END{print int($(NF-2)/1024)}'")
    if not p then return nil end
    local out = p:read("*a")
    p:close()
    return tonumber(out)
end

-- lista os arquivos de preenchimento, em ordem crescente de nome
local function fillFiles()
    local list = {}
    if lfs.attributes(FILL_DIR, "mode") == "directory" then
        for name in lfs.dir(FILL_DIR) do
            if name:match("^" .. FILL_PREFIX .. "%d+%.bin$") then
                table.insert(list, name)
            end
        end
    end
    table.sort(list)
    return list
end

local function shellOk(r)
    return r == 0 or r == true
end

function Gaveta:diskStatus()
    local free = freeMB()
    local files = fillFiles()
    UIManager:show(InfoMessage:new{
        text = _("Espaco livre: ") .. (free and (free .. " MB") or "?")
            .. "\n" .. _("Arquivos de preenchimento: ") .. #files
            .. "\n" .. _("Pasta: ") .. FILL_DIR,
    })
end

function Gaveta:fillDisk()
    UIManager:show(ConfirmBox:new{
        text = _("Encher o disco com arquivos de ") .. CHUNK_MB .. _(" MB, deixando ")
            .. RESERVE_MB .. _(" MB livres?\nPode levar alguns minutos."),
        ok_text = _("Encher"),
        ok_callback = function() self:doFillDisk() end,
    })
end

function Gaveta:doFillDisk()
    lfs.mkdir(FILL_DIR)
    local progress
    local function show(text)
        if progress then UIManager:close(progress) end
        progress = InfoMessage:new{ text = text, timeout = 0 }
        UIManager:show(progress)
        UIManager:forceRePaint()
    end

    local created, total_mb, n, err = 0, 0, 0, nil
    for _guard = 1, 500 do
        local free = freeMB()
        if not free then err = _("nao consegui ler o espaco livre"); break end
        local falta = free - RESERVE_MB
        if falta <= 0 then break end
        local size = math.min(falta, CHUNK_MB)
        local path
        repeat
            n = n + 1
            path = string.format("%s/%s%04d.bin", FILL_DIR, FILL_PREFIX, n)
        until not lfs.attributes(path)
        show(_("Preenchendo disco...\nLivre: ") .. free .. " MB\n"
            .. _("Criando arquivo ") .. (created + 1) .. " (" .. size .. " MB)")
        local r = os.execute(string.format(
            "dd if=/dev/zero of='%s' bs=1048576 count=%d 2>/dev/null && sync", path, size))
        if not shellOk(r) then
            os.remove(path)
            err = _("falha ao gravar (disco cheio?)")
            break
        end
        created = created + 1
        total_mb = total_mb + size
    end
    if progress then UIManager:close(progress) end

    local text = _("Criados: ") .. created .. " (" .. total_mb .. " MB)\n"
        .. _("Livre agora: ") .. tostring(freeMB() or "?") .. " MB"
    if err then text = _("Erro: ") .. err .. "\n" .. text end
    UIManager:show(InfoMessage:new{ text = text })
end

function Gaveta:freeOne()
    local files = fillFiles()
    if #files == 0 then
        UIManager:show(InfoMessage:new{ text = _("Nenhum arquivo de preenchimento para apagar.") })
        return
    end
    local name = files[#files]
    local ok = os.remove(FILL_DIR .. "/" .. name)
    local text
    if ok then
        text = _("Apagado: ") .. name .. "\n" .. _("Restam: ") .. (#files - 1)
    else
        text = _("Erro ao apagar ") .. name
    end
    UIManager:show(InfoMessage:new{
        text = text .. "\n" .. _("Livre agora: ") .. tostring(freeMB() or "?") .. " MB",
    })
end

------------------------------------------------------------ menu

function Gaveta:init()
    self.ui.menu:registerToMainMenu(self)
end

function Gaveta:addToMainMenu(menu_items)
    menu_items.gaveta = {
        text = _("Gaveta"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Sincronizar tudo (instalar/atualizar)"),
                callback = function() self:syncAll() end,
            },
            {
                text = _("Atualizar capas"),
                callback = function() self:syncCovers() end,
            },
            {
                text = _("Escolher itens..."),
                callback = function() self:showList() end,
            },
            {
                text = _("Disco (anti-OTA)"),
                sub_item_table = {
                    {
                        text = _("Encher disco (deixa 100 MB livres)"),
                        callback = function() self:fillDisk() end,
                    },
                    {
                        text = _("Liberar 100 MB (apagar 1 arquivo)"),
                        callback = function() self:freeOne() end,
                    },
                    {
                        text = _("Estado do disco"),
                        callback = function() self:diskStatus() end,
                    },
                },
            },
            {
                text = _("Desligar Wi-Fi ao terminar"),
                checked_func = function() return self:wifiOffAfter() end,
                callback = function()
                    G_reader_settings:saveSetting("gaveta_wifi_off", not self:wifiOffAfter())
                end,
            },
            {
                text = _("Sobre"),
                callback = function()
                    UIManager:show(InfoMessage:new{
                        text = _("Gaveta\nRepositorio: github.com/Gavinhas/kindle-gaveta\nDestinos permitidos: somente dentro de ") .. ALLOWED_ROOT,
                    })
                end,
            },
        },
    }
end

return Gaveta
