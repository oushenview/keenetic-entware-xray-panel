local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local redact = require("redact")

local UUID = "11111111-2222-4333-8444-555555555555"
local PBK = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"

T.test("mask_id", function()
  T.eq(redact.mask_id(UUID), "1111…5555")
  T.eq(redact.mask_id("short"), "••••")
  T.eq(redact.mask_id(""), "")
  T.eq(redact.mask_id(nil), "")
end)

T.test("ссылки скрываются целиком", function()
  local s = redact.text("ошибка в vless://" .. UUID .. "@example.com:443?pbk=" .. PBK .. "#имя и дальше")
  T.eq(s, "ошибка в vless://*** и дальше")
  T.eq(redact.text("VMESS://abc trojan://p@h:1"), "VMESS://*** trojan://***")
end)

T.test("секретные ключи JSON", function()
  local s = redact.text('{"id": "' .. UUID .. '", "publicKey":"' .. PBK .. '", "shortIds": ["ab", "cd"], "password": "p@ss"}')
  T.nomatch(s, UUID, "UUID")
  T.nomatch(s, PBK, "ключ")
  T.nomatch(s, '"ab"', "shortIds")
  T.nomatch(s, "p@ss", "пароль")
  T.match(s, '"id": "%*%*%*"')
end)

T.test("параметры запроса", function()
  T.eq(redact.text("x?security=reality&pbk=SECRETKEY&sid=abcd&sni=a.example"),
    "x?security=reality&pbk=***&sid=***&sni=a.example")
end)

T.test("UUID и 43-символьные ключи в свободном тексте", function()
  T.eq(redact.text("user " .. UUID .. " rejected"), "user 1111…5555 rejected")
  T.eq(redact.text("key " .. PBK .. " bad"), "key *** bad")
end)

T.test("ошибки Xray со значениями без кавычек", function()
  -- Так Xray сообщает о неверных полях REALITY (infra/conf/transport_security.go).
  local pqv = (string.rep("QUJD", 700)):sub(1, 2603)
  local s = redact.text('Failed: invalid "shortId": 6ba8zz > invalid "password": ' .. PBK
    .. ' > invalid "mldsa65Verify": ' .. pqv)
  T.eq(s, 'Failed: invalid "shortId": *** > invalid "password": *** > invalid "mldsa65Verify": ***')
  T.eq(redact.text('"port": 1080, "id": 5'), '"port": 1080, "id": ***')
end)

T.test("длинные ключи base64url в свободном тексте", function()
  T.eq(redact.text("k=" .. string.rep("A", 64) .. " ok"), "k=*** ok")
  local path = "/tmp/xp-sandbox.a1B2c3/opt/etc/xray/config.json"
  T.eq(redact.text(path), path, "пути не трогаются")
end)

T.test("обычный текст не меняется", function()
  local line = "2026/12/03 10:00:00 [Warning] core: Xray 26.10.29 started on 127.0.0.1:1080"
  T.eq(redact.text(line), line)
  T.eq(redact.text(""), "")
  T.eq(redact.text(nil), nil)
end)

T.test("lines", function()
  T.eq(redact.lines({ "a", UUID }), { "a", "1111…5555" })
end)

T.done()
