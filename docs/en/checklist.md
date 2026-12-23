# Checking on the router

[Русский](../checklist.md) · **English**

What to check after installing or updating the panel. Steps 6–8, 13 and 16 briefly
interrupt internet access for the devices that go through Proxy0.

1. Make copies: `cp /opt/etc/init.d/S24xray /opt/root/S24xray.backup` and
   `cp /opt/etc/xray/config.json /opt/root/config.json.backup`.
2. Note the free memory: `free`.
3. Install the panel, open `http://192.168.1.1:8088/`, sign in.
4. **Status**: Xray is “running”, Proxy0 is “connected”, the server is yours, the UUID
   is masked.
5. “Check the tunnel” should show the external IP of the server and “The tunnel works”.
6. **Config**: paste your link → “Parse the link” → “Check” → “Apply”. The steps should
   get to “Done”, and the devices’ internet should work.
7. “Restore the previous config”, also to “Done”.
8. “Restart Xray”: it works, the tunnel is alive.
9. **Updates**: “Check for updates” (only a check, it changes nothing).
10. `free` again: the panel should take a few megabytes.
11. Reboot the router: the panel should start by itself. After 5 minutes the “Status”
    tab has no warnings, and the “Automatically” card on the “Servers” tab (if the list
    has more than one server) says “the server responds”.
12. Open the panel from a phone and from a computer.
13. **Watchdog**: `kill $(cat /var/run/opt-xray.pid)`; within 1–2 minutes Xray should
    be running again, and the watchdog on the “Status” tab should show the restart time.
14. “Diagnostic report”: the text has no UUID, keys or server address.
15. **Servers** (if you have a subscription): paste the link → “Connect”; the server
    list, term and traffic appear. “Update the list” also works without errors. The
    diagnostic report has neither the subscription link nor the addresses of its
    servers.
16. “Connect” next to another server: the steps get to “Done”, then “The tunnel works”.
    This briefly interrupts internet access. “Find a working server” also gets to “Done”:
    if the current server is fine, it stays, and internet access is not interrupted.
17. **Language**: the `EN` button at the top switches the interface to English, and after
    “Restart Xray” the operation log is in English too. The panel open on another
    device switches to English by itself. The `RU` button switches back.
18. **Going back** (after a panel update): “Updates” → “Go back to version …”; the page
    reloads, and the footer shows the previous number. Then the same way back again.
    The devices’ internet access is not interrupted.
19. **Remote access** (if the router has a KeenDNS name): the “Status” tab says “visible
    from outside”, and “Check from outside” says the same.
20. **Unattended operation**: “Check readiness” shows a list in a few seconds; what it asks
    to fix and its notes match the router settings.

If something goes wrong, send the diagnostic report (the button on the “Status” tab)
or `/tmp/xray-panel-httpd.log` and `/tmp/xray-panel-job.log` (they contain no
secrets).
