-- redact.lua — маскировка секретов перед показом логов и ошибок.
--
-- Не должны утекать: UUID пользователя, publicKey/privateKey REALITY,
-- shortId, пароли и полные ссылки vless:// (и похожие).

local M = {}

local UUID_PAT = "%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x"
local B64URL_43 = "%f[%w_%-]" .. string.rep("[%w_%-]", 43) .. "%f[^%w_%-]"
-- Длинные ключи (например, ML-DSA-65 pqv — 2603 символа).
local B64URL_LONG = "%f[%w_%-]" .. string.rep("[%w_%-]", 64) .. "[%w_%-]*%f[^%w_%-]"

local SECRET_KEYS = {
  "id", "password", "pass", "publicKey", "privateKey", "shortId", "shortIds",
  "mldsa65Verify", "mldsa65Seed", "seed", "psk", "preSharedKey", "secretKey",
}

local LINK_SCHEMES = {
  "vless", "vmess", "trojan", "ss", "ssr", "hysteria2", "hy2", "hysteria",
  "tuic", "wireguard", "wg", "socks", "socks5",
}

local QUERY_SECRETS = { "pbk", "sid", "pqv", "password", "pass", "key", "psk" }

local function ci(word)
  return (word:gsub("%a", function(c) return "[" .. c:lower() .. c:upper() .. "]" end))
end

local LINK_PATTERNS = {}
for _, s in ipairs(LINK_SCHEMES) do
  LINK_PATTERNS[#LINK_PATTERNS + 1] = { "%f[%w](" .. ci(s) .. ")://[^%s\"'<>]+", s }
end

--- Маска UUID / идентификатора: первые 4 и последние 4 символа.
function M.mask_id(u)
  if type(u) ~= "string" or u == "" then return "" end
  if #u <= 8 then return string.rep("•", 4) end
  return u:sub(1, 4) .. "…" .. u:sub(-4)
end

--- Маска адреса сервера для отчёта, который пересылают в чаты поддержки:
--- 203.0.113.7 -> 203.0.x.x, vpn.example.com -> v***.com, IPv6 -> 2001:…
function M.mask_host(host)
  if type(host) ~= "string" or host == "" then return "" end
  local a, b = host:match("^(%d+)%.(%d+)%.%d+%.%d+$")
  if a then return a .. "." .. b .. ".x.x" end
  if host:find(":", 1, true) then
    return (host:match("^%[?([%x]+):") or "") .. ":…"
  end
  local tld = host:match("%.([%a][%w-]*)%.?$")
  return host:sub(1, 1) .. "***" .. (tld and ("." .. tld) or "")
end

--- Замаскировать секреты в произвольном тексте.
function M.text(s)
  if type(s) ~= "string" or s == "" then return s end
  for _, p in ipairs(LINK_PATTERNS) do
    s = s:gsub(p[1], function(scheme) return scheme .. "://***" end)
  end
  for _, key in ipairs(SECRET_KEYS) do
    s = s:gsub('("' .. key .. '"%s*:%s*")([^"]*)(")', "%1***%3")
    s = s:gsub('("' .. key .. '"%s*:%s*%[)([^%]]*)(%])', "%1***%3")
    -- Ошибки Xray печатают значение без кавычек: invalid "shortId": 6ba8
    s = s:gsub('("' .. key .. '"%s*:%s*)([^%s"%[{][^%s,]*)', "%1***")
  end
  for _, key in ipairs(QUERY_SECRETS) do
    s = s:gsub("([?&]" .. key .. "=)[^&%s#\"']*", "%1***")
  end
  s = s:gsub(UUID_PAT, M.mask_id)
  s = s:gsub(B64URL_LONG, "***")
  s = s:gsub(B64URL_43, "***")
  return s
end

--- Замаскировать список строк.
function M.lines(list)
  local out = {}
  for i, l in ipairs(list or {}) do out[i] = M.text(l) end
  return out
end

return M
