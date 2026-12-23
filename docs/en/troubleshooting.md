# Troubleshooting

[Русский](../troubleshooting.md) · **English**

The fastest way to get help is the **diagnostic report**: “Status” → “Diagnostic
report” → “Copy” or “Download the file”. It contains no secrets
(see [“Diagnostic report”](manual.md#diagnostic-report)).

## Common problems

| What you see | What to do |
|---|---|
| The page does not open | see [below](#the-panel-does-not-open) |
| “Open the panel at its address” | open it at the LAN address from `panel.conf`, or add the name you use to open it to `PANEL_EXTRA_HOSTS` |
| You forgot the password | `sh /opt/share/xray-panel/scripts/set-password.sh` |
| The panel is in the wrong language | the `EN` / `RU` button at the top. Without the panel, over SSH: `echo en > /opt/etc/xray-panel/lang` (or `ru`), see [“Language”](settings.md#language) |
| “Another operation is in progress” | wait for the current operation to finish (it is shown in the operation window) |
| Sites open, but messenger calls and games do not work through the tunnel | UDP is not turned on for Proxy0: see [“First setup”](setup.md#3-proxy0-in-the-keenetic-web-interface), step 3 |
| Tunnel check: “…traffic does not pass through Proxy0” | Xray works, but Proxy0 does not: check Proxy0 and the policy in the Keenetic web interface |
| “The Xray core is not installed” | the “Updates” tab → “Install the core” (the router itself needs internet access); if it fails, the reason is in the operation log |
| Core installation: “Xray is already started by the script …” | another script starts Xray on your router: set it in `XRAY_INIT` in `panel.conf`, and the panel will not create a second script |
| “Xray keeps crashing” | the watchdog restarted Xray three times within an hour and stopped. The reason is in the Xray log (often a lack of memory or an error in the config). Fix it and click “Restart Xray”: the watchdog starts watching again |
| Watchdog: “not watching: the startup script does not write a PID file” | your `S24xray` starts Xray without a PID file (`/var/run/opt-xray.pid`), so the watchdog cannot tell a crash from a stop. The script the panel creates does write a PID file |
| Watchdog: “not responding” | `/opt/etc/init.d/S85xray-panel restart` |
| “Xray did not start: config.json was damaged” | the watchdog restored the previous config, and Xray works. Check on the “Status” tab that it is the server you want; if not, connect the right one. You can then delete `/opt/etc/xray/config.json.failed` |
| “The Xray core does not start” | the core file is damaged. Over SSH: `opkg update && opkg install --force-reinstall xray-core`, then “Restart Xray”. If the “Updates” tab has a core backup, you can switch back to it |
| “curl does not start…” | its `libcurl` library is older than `curl` itself: `opkg` does not make sure their versions match. The “Updates” tab → “Check for updates” → “Upgrade the packages” (or over SSH: `opkg update && opkg upgrade libcurl`) |
| The panel stopped opening after `opkg upgrade` | most likely `lighttpd` was upgraded separately from its modules. Over SSH: `sh /opt/share/xray-panel/scripts/update.sh --packages` |
| Panel update: “there are no published releases yet” | there is no release at the update address. If you changed `UPDATE_URL` in [`panel.conf`](settings.md#panelconf), check it. You can also install a new version [from a file](install.md#updating-the-panel) |
| Panel update: “the scripts of the new version do not work on this router” or “does not respond to requests” | the previous version is running, there is nothing to do. The details are in the operation log; send it or the diagnostic report |
| “The panel update was interrupted” or “The package upgrade was interrupted” | the power went out during the update (or the router was rebooted); the previous version is already back. Run the update again |
| The panel does not open, and with the previous version neither | install it again: unpack the archive and run `sh install.sh` ([how](install.md#updating-the-panel)); the settings and password are kept |
| “The Entware drive… is read-only” or “…has file system errors” | a power outage damaged the file system, or the drive is worn out. Save a copy of `config.json` and reboot the router. If that does not help, turn the router off, connect the drive to a Linux computer and check its partition: `e2fsck -f /dev/sdX1` (replace `sdX1` with the partition name). If the errors come back, replace the drive |
| Xray does not start after a package upgrade | check `S24xray`: `grep GOMEMLIMIT /opt/etc/init.d/S24xray`; if needed, restore the copy from `/opt/root/S24xray.backup` (see [“Do not upgrade all packages at once”](manual.md#do-not-upgrade-all-packages-at-once)) |
| A warning about extra `*.json` files | the stock `S24xray` starts Xray with `-confdir`: it reads **all** `*.json` files in `/opt/etc/xray`. Remove the extra files from that directory |
| “Memory limit: not set in the startup script” | `S24xray` has no `GOMEMLIMIT`, usually because `opkg upgrade` overwrote it. Restore the copy from `/opt/root/S24xray.backup` |
| Subscription: “The provider returned a web page…”, “…a JSON config” or “…a Clash subscription” | providers serve different content to different apps. Set `SUB_USER_AGENT=v2rayN` in `panel.conf` (or the app the provider recommends) and click “Update the list” |
| Subscription: “…(403)” or “…(404)” | the link has changed or the subscription has ended: copy the new one from the provider’s account page and click “Change the link” |
| Subscription: “Could not download the subscription” | the subscription site is reachable neither through the tunnel nor directly. The panel tries again in 15 minutes; the previous server list stays |
| “The subscription has not been updated for … days” | the reason is at the end of the warning. Click “Update the list” on the “Servers” tab; if the error is the same, check the link on the provider’s account page |
| Subscription: “The subscription has no servers the panel supports” | the panel works only with VLESS servers (REALITY or TLS); ask the provider whether it has such servers |
| Failover: “the current server is not in the list” | connect any server on the “Servers” tab or add the current one to the list by its link |
| “…no other working server has been found yet” | the panel keeps searching by itself, you do not have to do anything. You can help it: check whether the subscription has ended and click “Update the list”; give the “auto-pick” mark back to servers you removed it from; clear “Choose only from favorites”; add your own servers. The operation log shows how many addresses responded |
| “The tunnel responds, but data does not get through the server” | short requests get through, but the connection stalls after the first kilobytes; this happens on some networks with some servers. Click “Find a working server” on the “Servers” tab |
| “The router has not been visible from outside…” | the KeenDNS cloud cannot reach the router either directly or through the VPN. Check whether the VPN works (“Check the tunnel”) and try another server: the cloud does not work through some of them. Meanwhile the panel keeps trying by itself |
| “The router's DNS servers do not respond…” | the end of the warning says why the VPN did not help and what to do. Most often you need to add a DNS server with a public address in KeeneticOS ([“First setup”](setup.md#5-remote-access), step 3) |
| “Remote access”: “no KeenDNS name” | set a name for the router: [“First setup”](setup.md#5-remote-access), step 1. Without it, you can connect to the router only from the home network or by a public address |
| A server from the list connected, but sites do not open | try the other fragmentation setting: click “Reconnect” next to the server and change the checkbox. For XHTTP it is off by default, for the others it is on. The “Find a working server” button tries both by itself |
| “The site certificate failed verification; the date and time on the router may be wrong” | after a power outage the router clock is behind until it learns the exact time from the internet. If the time servers do not respond, the panel takes the time from an ordinary website in a few minutes: wait and try again. If that does not help, check the date and time in the Keenetic web interface |

## The panel does not open

1. Check that the device is on the home network and that you open the address the
   installer showed (usually `http://192.168.1.1:8088/`).
2. Log in to the router over SSH and check the panel web server:
   `/opt/etc/init.d/S85xray-panel status`, and `restart` if needed.
3. Web server errors are in `/tmp/xray-panel-httpd.log`.

## Devices lost internet access

1. “Status” → “Check the tunnel”: the panel tells you where the problem is: in Xray,
   in the server or in Proxy0.
2. If Xray does not start, look at the Xray log on the “Status” tab (or the
   `/tmp/opt-xray.log` file). If the problem appeared after applying a config, use
   “Restore the previous config”.
3. To get internet back while you investigate, assign the devices a policy without
   Proxy0 in the Keenetic web interface, or turn Proxy0 off in “Connection Policies”.
4. If everyone lost internet access right after a change in “Connection Policies”, check
   whether the proxy connection is first in the “Default policy”. It must not be:
   [why, and how to do it right](setup.md#3-proxy0-in-the-keenetic-web-interface).
5. If the panel says that no server responds although there is internet access, check the
   router's DNS: the “Router DNS” row of the “Remote access” card. If its servers are
   unreachable and the panel has not remembered the addresses of the VPN servers yet, the
   router cannot find them. Add a server that is reachable from your network
   ([same section](setup.md#3-proxy0-in-the-keenetic-web-interface), step 5).

## After a power outage

Usually there is nothing to do: the router turns on, and Xray and the panel start by
themselves. If Xray did not start, the [watchdog](manual.md#watchdog) starts it within
1–2 minutes and restores a damaged config or core from the backup. Check:
- “Status”: are there warnings at the top, and is it the right server? The previous
  config may have had a different one;
- “Diagnostic report”: the “Entware drive” line should say “file system errors: 0”.

Right after it turns on, the router clock is behind until it syncs the time over the
network, so the first log entries may have an old date. This is not an error.

If the power goes out often, keep a copy of `config.json` outside the router too.
A UPS also helps: the smallest one is enough for a router.

If the power went out while the panel or its packages were being updated, the previous
version comes back when the router starts; a warning on the “Status” tab tells you about
it.

## Logs

| File | What is in it |
|---|---|
| `/tmp/opt-xray.log` | the Xray log (shown on the “Status” tab) |
| `/tmp/xray-panel-job.log` | the log of the last panel operation |
| `/tmp/xray-panel-watchdog.log` | watchdog events, including failover |
| `/tmp/xray-panel-httpd.log` | panel web server errors |

All of them are kept in RAM and disappear after a router reboot. Panel logs contain
no secrets. The [diagnostic report](manual.md#diagnostic-report) collects all logs at
once, with the server address masked.
