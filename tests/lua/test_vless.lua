local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local vless = require("vless")

-- Только синтетические данные: UUID и ключи ниже не принадлежат никакому серверу.
local UUID = "11111111-2222-4333-8444-555555555555"
local PBK = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"

local function link(query, host, frag)
  return ("vless://%s@%s?%s%s"):format(UUID, host or "example.com:443", query, frag or "")
end

local REALITY = "type=tcp&security=reality&sni=www.example.org&fp=firefox&pbk=" .. PBK
  .. "&sid=6ba85179e30d4fc2&spx=%2Fpath&flow=xtls-rprx-vision"

T.test("REALITY + Vision: все поля", function()
  local l = assert(vless.parse(link(REALITY, nil, "#%D0%9C%D0%BE%D0%B9%20%D1%81%D0%B5%D1%80%D0%B2%D0%B5%D1%80")))
  T.eq(l.remark, "Мой сервер")
  T.eq(l.uuid, UUID)
  T.eq(l.address, "example.com")
  T.eq(l.port, 443)
  T.eq(l.network, "tcp")
  T.eq(l.security, "reality")
  T.eq(l.flow, "xtls-rprx-vision")
  T.eq(l.encryption, "none")
  T.eq(l.reality.serverName, "www.example.org")
  T.eq(l.reality.fingerprint, "firefox")
  T.eq(l.reality.publicKey, PBK)
  T.eq(l.reality.shortId, "6ba85179e30d4fc2")
  T.eq(l.reality.spiderX, "/path")
  T.eq(#l.warnings, 0)
end)

T.test("UUID приводится к нижнему регистру, схема без учёта регистра", function()
  local l = assert(vless.parse(("VLESS://%s@example.com:443?%s"):format(UUID:upper(), REALITY)))
  T.eq(l.uuid, UUID)
end)

T.test("REALITY: fingerprint по умолчанию chrome, spiderX по умолчанию /", function()
  local l = assert(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK)))
  T.eq(l.reality.fingerprint, "chrome")
  T.eq(l.reality.spiderX, "/")
  T.eq(l.reality.shortId, "")
  T.eq(l.network, "tcp")
  T.eq(l.flow, "")
end)

T.test("REALITY: обязательные sni и pbk, корректный sid", function()
  T.eq(vless.parse(link("security=reality&pbk=" .. PBK)), nil)
  T.eq(vless.parse(link("security=reality&sni=a.example")), nil)
  T.eq(vless.parse(link("security=reality&sni=a.example&pbk=short")), nil)
  T.eq(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "&sid=abc")), nil, "нечётная длина")
  T.eq(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "&sid=zz")), nil, "не hex")
  T.eq(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "&sid=00112233445566778899")), nil, "длиннее 16")
end)

-- Синтетический ключ нужной длины (1952 байта в base64url без '=').
local PQV = (string.rep("QUJD", 700)):sub(1, vless.PQV_LEN)

T.test("REALITY: pqv превращается в mldsa65Verify, длина как требует Xray", function()
  local l = assert(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "&pqv=" .. PQV)))
  T.eq(l.reality.mldsa65Verify, PQV)
  l = assert(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "&pqv=" .. PQV .. "%3D")))
  T.eq(l.reality.mldsa65Verify, PQV, "'=' в конце убирается")
  local _, e = vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "&pqv=QUJDRA"))
  T.match(e, "ML%-DSA%-65")
  T.eq(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "&pqv=" .. PQV .. "A")), nil)
end)

T.test("REALITY: pbk с '=' в конце приводится к виду, который принимает Xray", function()
  local l = assert(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "%3D")))
  T.eq(l.reality.publicKey, PBK)
  T.eq(vless.parse(link("security=reality&sni=a.example&pbk=" .. PBK .. "A")), nil, "44 символа без '='")
end)

T.test("TLS + WebSocket: путь, host, alpn", function()
  local l = assert(vless.parse(link("type=ws&security=tls&sni=cdn.example&host=cdn.example&path=%2Fws%3Fed%3D2048&alpn=h2%2Chttp%2F1.1&fp=chrome")))
  T.eq(l.network, "ws")
  T.eq(l.ws.path, "/ws?ed=2048")
  T.eq(l.ws.host, "cdn.example")
  T.eq(l.tls.serverName, "cdn.example")
  T.eq(l.tls.alpn, { "h2", "http/1.1" })
end)

T.test("псевдонимы транспортов", function()
  T.eq(assert(vless.parse(link("type=raw&security=tls&sni=a.example"))).network, "tcp")
  T.eq(assert(vless.parse(link("type=websocket&security=tls&sni=a.example"))).network, "ws")
  T.eq(assert(vless.parse(link("type=gun&security=tls&sni=a.example"))).network, "grpc")
  T.eq(assert(vless.parse(link("type=splithttp&security=tls&sni=a.example"))).network, "xhttp")
end)

T.test("gRPC: serviceName, multiMode, authority", function()
  local l = assert(vless.parse(link("type=grpc&security=tls&sni=a.example&serviceName=svc&mode=multi&authority=a.example")))
  T.eq(l.grpc.serviceName, "svc")
  T.eq(l.grpc.multiMode, true)
  T.eq(l.grpc.authority, "a.example")
  T.eq(assert(vless.parse(link("type=grpc&security=tls&sni=a.example&serviceName=svc"))).grpc.multiMode, false)
end)

T.test("XHTTP: mode и extra", function()
  local l = assert(vless.parse(link("type=xhttp&security=reality&sni=a.example&pbk=" .. PBK
    .. "&path=%2Fx&mode=packet-up&extra=%7B%22xPaddingBytes%22%3A%22100-1000%22%7D")))
  T.eq(l.xhttp.mode, "packet-up")
  T.eq(l.xhttp.path, "/x")
  T.eq(l.xhttp.extra.xPaddingBytes, "100-1000")
  T.eq(assert(vless.parse(link("type=xhttp&security=tls&sni=a.example"))).xhttp.mode, "auto")
  T.eq(vless.parse(link("type=xhttp&security=tls&sni=a.example&mode=bad")), nil)
  T.eq(vless.parse(link("type=xhttp&security=tls&sni=a.example&extra=%5B1%5D")), nil, "extra — не объект")
end)

T.test("IPv6 и IPv4 адреса", function()
  local l = assert(vless.parse(link(REALITY, "[2001:db8::1]:8443")))
  T.eq(l.address, "2001:db8::1")
  T.eq(l.port, 8443)
  T.eq(assert(vless.parse(link(REALITY, "203.0.113.10:443"))).address, "203.0.113.10")
  T.eq(vless.parse(link(REALITY, "[2001:db8::1]")), nil, "нет порта")
  T.eq(vless.parse(link(REALITY, "bad_host!:443")), nil)
end)

T.test("порт вне диапазона", function()
  T.eq(vless.parse(link(REALITY, "example.com:0")), nil)
  T.eq(vless.parse(link(REALITY, "example.com:65536")), nil)
  T.eq(vless.parse(link(REALITY, "example.com")), nil)
end)

T.test("неподдерживаемые транспорты и режимы", function()
  local _, e1 = vless.parse(link("type=kcp&security=none"))
  T.match(e1, "не поддерживается")
  T.eq(vless.parse(link("type=quic&security=none")), nil)
  T.eq(vless.parse(link("type=h2&security=tls&sni=a.example")), nil)
  T.eq(vless.parse(link("type=tcp&headerType=http&security=none")), nil)
  local _, e2 = vless.parse(link("security=xtls&sni=a.example"))
  T.match(e2, "xtls")
  T.eq(vless.parse(link("type=tcp&security=foo")), nil)
end)

T.test("flow: Vision только с tcp и tls/reality, udp443 заменяется", function()
  T.eq(vless.parse(link("type=ws&security=tls&sni=a.example&flow=xtls-rprx-vision")), nil)
  T.eq(vless.parse(link("type=tcp&security=none&flow=xtls-rprx-vision")), nil)
  T.eq(vless.parse(link("type=tcp&security=tls&sni=a.example&flow=xtls-rprx-direct")), nil)
  local l = assert(vless.parse(link("type=tcp&security=tls&sni=a.example&flow=xtls-rprx-vision-udp443")))
  T.eq(l.flow, "xtls-rprx-vision")
  T.any_match(l.warnings, "udp443")
end)

T.test("fingerprint из белого списка", function()
  T.eq(vless.parse(link("security=tls&sni=a.example&fp=evil")), nil)
  T.eq(assert(vless.parse(link("security=tls&sni=a.example&fp=random"))).tls.fingerprint, "random")
end)

T.test("allowInsecure — только предупреждение; pcs и vcn принимаются", function()
  local l = assert(vless.parse(link("security=tls&sni=a.example&allowInsecure=1&pcs=ab%3Acd&vcn=b.example")))
  T.any_match(l.warnings, "allowInsecure")
  T.eq(l.tls.pinnedPeerCertSha256, "ab:cd")
  T.eq(l.tls.verifyPeerCertByName, "b.example")
  T.eq(vless.parse(link("security=tls&sni=a.example&pcs=zz")), nil)
end)

T.test("security=none: к серверу в интернете — ошибка, как в Xray", function()
  local _, e = vless.parse(link("type=tcp&security=none"))
  T.match(e, "запрещает")
  T.eq(vless.parse(link("type=tcp&security=none", "203.0.113.10:8080")), nil, "публичный IP")
  T.eq(vless.parse(link("type=tcp&security=none", "[2001:db8::1]:8080")), nil, "публичный IPv6")
  for _, host in ipairs({ "192.168.1.10:8080", "10.0.0.5:80", "172.16.0.1:80", "127.0.0.1:1",
                          "[fd00::1]:80", "[fe80::1]:80", "nas.lan:80", "srv.home.arpa:80", "myserver:80" }) do
    local l = assert(vless.parse(link("type=tcp&security=none", host)), host)
    T.any_match(l.warnings, "security=none")
  end
  -- С VLESS-шифрованием Xray разрешает и публичный адрес.
  assert(vless.parse(link("type=tcp&security=none&encryption=mlkem768x25519plus.native.0rtt.abc")))
end)

T.test("is_private_address повторяет правило Xray", function()
  local yes = { "10.1.2.3", "172.31.255.1", "192.168.0.1", "127.0.0.1", "169.254.1.1", "::1",
                "fc00::1", "fdff::1", "fe80::1", "febf::1", "a.lan", "lan", "x.localdomain",
                "box.local", "a.b.internal", "home.arpa", "srv.test", "localhost", "router", "nas-1" }
  local no = { "8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "100.64.0.1", "203.0.113.10",
               "2001:db8::1", "fec0::1", "example.com", "lan.example.com", "1abc", "my-", "" }
  for _, a in ipairs(yes) do T.ok(vless.is_private_address(a), a) end
  for _, a in ipairs(no) do T.no(vless.is_private_address(a), a) end
end)

T.test("мусор на входе", function()
  T.eq(vless.parse(nil), nil)
  T.eq(vless.parse(""), nil)
  T.eq(vless.parse("просто текст"), nil)
  local _, e = vless.parse("vmess://abc")
  T.match(e, "vless")
  T.eq(vless.parse("vless://example.com:443"), nil, "нет UUID")
  T.eq(vless.parse(link(REALITY) .. "\n" .. link(REALITY)), nil, "две ссылки")
  T.eq(vless.parse("vless://" .. UUID .. "@example.com:443?sni=%FF%FE&security=tls"), nil, "битый UTF-8")
  T.eq(vless.parse("vless://" .. string.rep("a", 20000)), nil)
end)

T.test("нестандартный UUID — с предупреждением", function()
  local l = assert(vless.parse("vless://my-secret-id@example.com:443?security=tls&sni=a.example"))
  T.eq(l.uuid, "my-secret-id")
  T.ok(#l.warnings >= 1)
end)

T.test("display маскирует UUID", function()
  local d = vless.display(assert(vless.parse(link(REALITY))))
  T.eq(d.uuid_masked, "1111…5555")
  T.eq(d.sni, "www.example.org")
  T.eq(d.fingerprint, "firefox")
  T.no(d.uuid)
end)

T.done()
