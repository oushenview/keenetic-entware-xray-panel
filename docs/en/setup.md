# First setup

[Русский](../setup.md) · **English**

After installing the panel, three steps remain: the Xray core (if it is not there
yet), the link to your server and the Proxy0 connection in Keenetic. If Xray was
already working before the panel, you can skip steps 1 and 2: the panel picks up your
config. [Remote access](#5-remote-access) is optional.

## 1. The Xray core and the startup script

When the installer asks “The Xray core is not installed. Install the xray-core
package and the startup script?”, answer “yes” (or run `sh install.sh --with-xray`
right away). If you skipped this step, use the “Updates” tab → the “Install the core”
button. The router itself needs internet access.

What the panel does:
- installs **only** the `xray-core` package (about 11 MB; temporary files go to the
  USB drive, into `/opt/tmp`). The `xray` meta-package is not installed: its startup
  script has no memory limits;
- checks that the core runs on this router (`xray version`). If it does not, the
  panel removes the package, and everything stays as it was;
- creates the `/opt/etc/init.d/S24xray` startup script with memory limits for this
  router (on 128 MB, `GOMEMLIMIT="24MiB"` and `GOGC="25"`; more in
  [“Settings”](settings.md#router-memory-128-256-and-512-mb)). The Xray log goes to
  `/tmp`, the configs are all `*.json` files from `/opt/etc/xray`. The panel does not
  change an existing script;
- installs nothing if Xray is already started some other way (another script in
  `/opt/etc/init.d`), so that you do not end up with two Xray instances. In that case,
  set your paths in `XRAY_BIN` and `XRAY_INIT` in `/opt/etc/xray-panel/panel.conf`.

## 2. The server link

The “Config” tab → paste the `vless://…` link of your server → “Parse the link” →
“Apply”. The panel builds a config with all the settings the router requires (SOCKS
`127.0.0.1:1080` with UDP, blocking of local addresses, fragmentation) and starts
Xray. If something goes wrong, it restores the previous config by itself.

If you have a VPN provider subscription rather than your own link: the “Servers”
tab → paste the subscription link → “Connect”, then “Connect” next to the server you
want. You can also add several `vless://` links of your own there: if the current server
stops responding, the panel switches to another one from the list by itself. More in the
[“User guide”](manual.md#servers).

## 3. Proxy0 in the Keenetic web interface

The panel does not change Keenetic settings itself: you do this once, by hand. Menu
names may differ slightly between KeeneticOS versions (see the Keenetic help article
on the “Proxy client”).

1. **The “Proxy client” component.** “Management” → “System Settings” → “KeeneticOS
   Update and Component Options” → “Component options” → select “Proxy client” and install
   it (the router may reboot).
2. **The proxy connection.** “Other Connections” → “Proxy Connections” → “Add
   connection”: protocol **SOCKS5**, address **`127.0.0.1`**, port **`1080`**, no login
   or password. Turn the connection on. KeeneticOS names the first such connection
   `Proxy0`, and that is the name the panel looks for (the `PROXY_IFACE` setting).
3. **UDP**, for messenger calls and games. It cannot be turned on in the web
   interface (checked on KeeneticOS 5.1.10: there is no such setting there), only
   with commands. Log in to the router over SSH and run:

   ```sh
   ndmc -c 'interface Proxy0 proxy socks5-udp'
   ndmc -c 'system configuration save'
   ```

   To check: `ndmc -c 'show running-config' | grep -A8 '^interface Proxy0'` should
   print the line `proxy socks5-udp`. Without UDP, sites and video work as usual, but
   calls and games through the tunnel may fail to connect. QUIC (UDP to port 443) is
   not let into the tunnel by Xray with the `xtls-rprx-vision` flow even with UDP on:
   browsers fall back to TCP by themselves, and that is intended.

4. **Who goes through Xray.** “Connection Policies”: create a separate policy and
   enable only the proxy connection in it. Then assign it to the devices you want on the
   “Policy Bindings” tab. To send all devices through Xray, assign it to the “Home
   network” segment (shown with “Show all objects” on), and leave the segment policy on
   registered devices.

   **Do not put the proxy connection first in the “Default policy”.** The router itself
   uses that policy to reach the internet, and Xray runs on the router: its connection to
   the VPN server would go into the same proxy, round in a circle, and everyone would lose
   internet access.
5. **DNS.** The Keenetic help recommends using encrypted DNS (DNS-over-TLS or
   DNS-over-HTTPS) together with a proxy. Once it is set up, the router no longer uses
   ordinary DNS servers. So at least one of the encrypted servers must be reachable from
   your network without the tunnel: the router uses it to find the address of the VPN
   server itself if the link has a name rather than an IP address. If DNS stops responding
   later, the panel uses the addresses it has remembered
   ([more](manual.md#remote-access)).

## 4. Check

Panel → “Status” → “Check the tunnel”. You should get “The tunnel works” and the
external IP of your server. If not, the panel tells you where the problem is: in Xray,
in the server or in Proxy0 (more in the [“User guide”](manual.md#check-the-tunnel)).

If the router will run unattended or you need to reach it remotely, prepare
[remote access](#5-remote-access). The [User guide](manual.md) describes what each tab can
do.

## 5. Remote access

This is optional, and better done in advance, while you are near the router. The panel
does not set remote access up; it [makes sure it does not disappear](manual.md#remote-access).

1. **Router name.** “Network Rules” → “Domain Name”: register a KeenDNS name (CrazeDNS on
   Netcraze). Without a public address, and modems usually do not have one, you need the
   “Cloud access” mode.
2. **SSTP VPN server.** “Management” → “Applications” → “SSTP VPN Server”: turn it on. If
   it is not there, add the component in the same place as “Proxy client” (step 3). In
   “Users and Access”, tick “SSTP VPN server” for your user. To connect from several
   devices at once, turn on “Multiple sign-in” in the server settings.
3. **DNS.** You need at least one DNS server with a public address: the panel can send
   requests to it through the VPN when needed. That does not work with an internal address
   (for example, `192.168.8.1` on a modem).
4. **Spare VPN servers.** Add a subscription or several servers of your own on the
   [“Servers”](manual.md#servers) tab and keep failover on: remote access relies on the
   VPN.
5. **Modem.** If “Check the Availability of the Internet (Ping Check)” with a modem reboot
   is on, the addresses it checks must open without the VPN. Otherwise the router will
   reboot the modem again and again.
6. **Test.** Click “Check readiness” on the “Status” tab: the panel checks all of this by
   itself and tells you what to fix ([details](manual.md#unattended-operation)). Then
   connect to the router over SSTP from your phone, using mobile internet rather than the
   home Wi-Fi, and open the panel at its usual address.

