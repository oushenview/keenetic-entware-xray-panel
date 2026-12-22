local T = dofile((arg[0]:match("^(.*)/[^/]+$") or ".") .. "/t.lua")
local sysinfo = require("sysinfo")

local function fake_proc()
  local d = T.tmpdir()
  T.write(d .. "/meminfo", "MemTotal:         124000 kB\nMemFree:           8000 kB\nMemAvailable:      36000 kB\n"
    .. "Buffers:            1000 kB\nCached:            9000 kB\nSwapTotal:       1048572 kB\nSwapFree:        1000000 kB\n")
  T.write(d .. "/uptime", "5000.50 9000.00\n")
  T.write(d .. "/net/tcp",
    "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
    .. "   0: 0101A8C0:1F98 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 111 1\n"
    .. "   1: 0100007F:0438 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 222 1\n"
    .. "   2: 0100007F:0438 0100007F:9C40 01 00000000:00000000 00:00000000 00000000     0        0 333 1\n")
  T.write(d .. "/net/udp",
    "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops\n"
    .. "  10: 0100007F:0438 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 444 2 0 0\n")
  -- 100: проверка конфига (не демон), 200: демон
  T.write(d .. "/100/comm", "xray\n")
  T.write(d .. "/100/cmdline", "/opt/sbin/xray\0run\0-test\0-c\0/tmp/x.json\0")
  T.write(d .. "/200/comm", "xray\n")
  T.write(d .. "/200/cmdline", "/opt/sbin/xray\0run\0-confdir\0/opt/etc/xray\0")
  T.write(d .. "/200/status", "Name:\txray\nState:\tS (sleeping)\nVmHWM:\t   41000 kB\nVmRSS:\t   30500 kB\n")
  -- starttime (поле 22) = 400000 тиков = 4000 с после загрузки
  T.write(d .. "/200/stat", "200 (xray) S 1 200 200 0 -1 4194560 100 0 0 0 10 5 0 0 20 0 9 0 400000 99999 7000")
  T.write(d .. "/300/comm", "sh\n")
  T.write(d .. "/300/cmdline", "sh\0-c\0xray\0")
  return d
end

T.test("hex_ipv4", function()
  T.eq(sysinfo.hex_ipv4("127.0.0.1"), "0100007F")
  T.eq(sysinfo.hex_ipv4("192.168.1.1"), "0101A8C0")
  T.eq(sysinfo.hex_ipv4("127.0.0.1", true), "7F000001", "big-endian")
  T.eq(sysinfo.hex_ipv4("bad"), nil)
end)

T.test("listening: big-endian MIPS печатает адрес в другом порядке байтов", function()
  local d = T.tmpdir()
  T.write(d .. "/net/tcp",
    "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
    .. "   0: 7F000001:0438 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 222 1\n")
  T.eq(sysinfo.listening(d, "127.0.0.1", 1080), true)
  T.eq(sysinfo.listening(d, "127.0.0.1", 1081), false)
end)

T.test("mem_profile: лимиты Xray по объёму памяти", function()
  T.eq(sysinfo.mem_profile(124000), { class = 128, gomemlimit = "24MiB", gogc = "25" }, "128 МБ")
  T.eq(sysinfo.mem_profile(196608).class, 128, "граница 192 МБ")
  T.eq(sysinfo.mem_profile(249000), { class = 256, gomemlimit = "64MiB", gogc = "50" }, "256 МБ")
  T.eq(sysinfo.mem_profile(500000), { class = 512, gomemlimit = "128MiB", gogc = "100" }, "512 МБ")
  T.eq(sysinfo.mem_profile(1000000).class, 512, "1 ГБ")
  T.eq(sysinfo.mem_profile(nil).class, 128, "не удалось прочитать — самые осторожные значения")
end)

T.test("mem_profile совпадает с xp_mem_profile в bin/common.sh", function()
  for _, kb in ipairs({ 0, 124000, 196608, 196609, 249000, 393216, 393217, 1000000 }) do
    local d = T.tmpdir()
    T.write(d .. "/meminfo", ("MemTotal:  %d kB\nMemFree: 1000 kB\n"):format(kb))
    local p = io.popen("cd '" .. T.root .. "' && PROC_DIR='" .. d .. "' sh -c '. bin/common.sh; "
      .. "PROC_DIR=\"$PROC_DIR\" xp_mem_profile; echo \"$XP_MEM_CLASS $XP_AUTO_GOMEMLIMIT $XP_AUTO_GOGC\"'")
    local out = p:read("a")
    p:close()
    local lp = sysinfo.mem_profile(kb)
    T.eq(out, ("%d %s %s\n"):format(lp.class, lp.gomemlimit, lp.gogc), "MemTotal " .. kb)
  end
end)

T.test("memory", function()
  local d = fake_proc()
  T.eq(sysinfo.memory(d), { ram_total_kb = 124000, ram_available_kb = 36000, swap_total_kb = 1048572, swap_used_kb = 48572 })
  T.write(d .. "/meminfo", "MemTotal: 1000 kB\nMemFree: 100 kB\nBuffers: 10 kB\nCached: 20 kB\n")
  T.eq(sysinfo.memory(d).ram_available_kb, 130, "старое ядро без MemAvailable")
end)

T.test("listening: только TCP LISTEN", function()
  local d = fake_proc()
  T.eq(sysinfo.listening(d, "127.0.0.1", 1080), true)
  T.eq(sysinfo.listening(d, "127.0.0.1", 1081), false)
  T.write(d .. "/net/tcp", "header\n   2: 0100007F:0438 0100007F:9C40 01 00000000:00000000 00:00000000 00000000 0 0 333 1\n")
  T.eq(sysinfo.listening(d, "127.0.0.1", 1080), false, "ESTABLISHED — не LISTEN")
  -- Сокет в /proc/net/udp без TCP LISTEN — не «слушает» (у Xray 26+ его и нет).
  T.write(d .. "/net/tcp", "header\n")
  T.eq(sysinfo.listening(d, "127.0.0.1", 1080), false, "одного UDP-сокета мало")
end)

T.test("find_xray_pid пропускает xray run -test", function()
  local d = fake_proc()
  T.eq(sysinfo.find_xray_pid(d, d .. "/nope.pid"), 200)
  T.write(d .. "/x.pid", "100\n")
  T.eq(sysinfo.find_xray_pid(d, d .. "/x.pid"), 200, "PID-файл указывает на проверку конфига")
  T.write(d .. "/x.pid", "200")
  T.eq(sysinfo.find_xray_pid(d, d .. "/x.pid"), 200)
  T.ok(sysinfo.is_xray_daemon(d, 200))
  T.no(sysinfo.is_xray_daemon(d, 100))
  T.no(sysinfo.is_xray_daemon(d, 300))
end)

T.test("status и uptime процесса", function()
  local d = fake_proc()
  local st = sysinfo.parse_status(T.read(d .. "/200/status"))
  T.eq(st.vmrss_kb, 30500)
  T.eq(st.vmhwm_kb, 41000)
  T.eq(sysinfo.process_uptime(d, 200), 1000)
  T.eq(sysinfo.parse_stat("12 (my proc) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 777").comm, "my proc")
end)

T.test("нет xray", function()
  local d = T.tmpdir()
  T.eq(sysinfo.find_xray_pid(d, nil), nil)
  T.eq(sysinfo.memory(d), nil)
end)

T.test("storage: накопитель с Entware — ошибки ext4 и «только чтение»", function()
  local d = T.tmpdir()
  local proc = d .. "/proc"
  T.write(proc .. "/mounts", "/dev/root / squashfs ro,relatime 0 0\n"
    .. "/dev/sda2 /tmp/mnt/f750df38 ext4 rw,noatime,data=ordered 0 0\n"
    .. "/dev/sda2 /opt ext4 rw,noatime,data=ordered 0 0\n")
  T.write(d .. "/sys/fs/ext4/sda2/errors_count", "0\n")
  T.eq(sysinfo.storage(proc, "/opt"), { fs = "ext4", readonly = false, errors = 0 })
  T.write(d .. "/sys/fs/ext4/sda2/errors_count", "12\n")
  T.eq(sysinfo.storage(proc, "/opt").errors, 12)
  T.write(proc .. "/mounts", "/dev/sda2 /opt ext4 ro,noatime 0 0\n")
  T.eq(sysinfo.storage(proc, "/opt").readonly, true)
  -- Внутренняя память роутера: не ext4, числа ошибок нет.
  T.write(proc .. "/mounts", "ubi0:opt /opt ubifs rw,relatime 0 0\n")
  T.eq(sysinfo.storage(proc, "/opt"), { fs = "ubifs", readonly = false })
  T.eq(sysinfo.storage(proc, "/other"), nil)
  T.eq(sysinfo.storage(d .. "/none", "/opt"), nil)
end)

T.done()
