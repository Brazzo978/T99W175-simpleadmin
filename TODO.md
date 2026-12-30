# TODO

Item-by-item pass started on 2026-10-19: one commit per item on `Beta`,
pushed at the end. The Next.js front-end is a port of QManager-RM520N
(`7a7007c`) onto the bridges and the SimpleAdmin CGIs; the classic pages
stay in `deploy/www-alpine` and are not extended (decided 2026-10-17).

## Deploy and verify the merged work
Installed on 2026-10-19 at 18:55 with a full `./install.sh`.
- [x] `npm ci` (next 16.4.2), `frontend/build.sh`, full `./install.sh`
- [x] `BUILD` stamp without `-dirty` (`1.0.5-82-g4ef0a20`)
- [x] Every page loads on the modem without console errors or 4xx
- [x] Change password: a wrong current password is refused (403,
      `wrong_current_password`)
- [ ] Change password: the right one accepted, as admin and as a read-only
      user (changes the real password: to do with the owner)
- [ ] Decide: change password open to every role (each user changes their
      own after typing the current one), as implemented
- [x] GUI toggle key moved to `/data/simpleadmin/gui_toggle.key`:
      `config/simpleadmin.conf` served without it
- [x] GUI lock/unlock with a temporary key (2026-10-20): lock, wrong key
      refused (403), unlock; without the key file the toggle is off (500)
- [x] Next.js navigation and prefetches (`__next.*.txt`, the `HEAD` that
      16.4 sends) answer 200 with the gzip-only web root
- [x] Antenna Statistics: `rx_diversity` matches the chains that report
      (LTE PCell 1 → one chain, 5G 15 → four chains)
- [ ] NR per-chain SNR (`snr_rx`): never sent by this firmware so far
- [ ] Antenna Alignment: a recording, also under QMI fallback (2 s polls)
- [x] Frequency Calculator against the serving carriers (2026-10-20): B1
      100, B3 1650 (1850/1755 MHz), B7 3350, B20 6200 (796/837 MHz), n78
      638016 (3570.24 MHz) match TS 36.101/38.104
- [ ] Recent Activities: hold times and the dashboard filter stay readable
      over RRC idle/connected cycles and SCell churn

## system_bridge: dashboard data, histories, captive portal
- [x] Hostname, kernel, `/data` usage, data session age (dashboard, About)
- [x] 24 h latency and 30 min signal kept without clients, sent on connect
      (24 h chart in Connection Monitoring)
- [x] Captive-portal probe (`SIMPLEADMIN_HTTP_PROBE`, "Carrier Limited")
- [x] Merged on `Beta`
- [x] Background check interval `SIMPLEADMIN_BG_CHECK_INTERVAL` (default
      60 s, 10 to 600 in steps of 10, Connection Monitoring check settings):
      one ping round per interval without clients (about 0.5 MB a day
      instead of 3 MB), every 10 s with a page open; the 24 h history keeps
      one slot per interval (average of its rounds, restarted when the
      interval changes); the dashboard's live latency stays per 10 s round
- [x] Installed: `bgCheckInterval` 60 in the config; with no page open
      system_bridge sent 6 pings in 3 minutes (one round a minute, two
      targets), checked on `/proc/net/snmp` OutEchos
- [x] The 24 h history at 1-minute slots (786 after 13 h) and a new
      interval restarting it at the new step (30 s, then back to 60 s)
- [ ] Decide: the watchdog pings on its own every 10 s (`WD_CHECK_INTERVAL`,
      18 of the 24 echoes in those 3 minutes, about 1.7 MB a day); align it
      with the background interval, or keep its faster detection
- [x] Live: hostname, kernel, data session age (reset to 0 by the data
      reconnect at 18:59 and growing since), history sent first on connect,
      probe answering `ok` (204)
- [x] Probe with `http://google.com/`: "portal" (301 to www.google.com),
      overall status `warning`; back to the default afterwards
- [ ] LTE UE category: not in QMI NAS/DMS nor `AT^DEBUG?`; only in the RRC
      UE capability information at attach (0xB0C0, diag_bridge)

## Persistent data counter that includes IPA-offloaded traffic
system_bridge counted `rmnet_ipa0`, which equals the `rmnet_dataN` counters
plus the 8-byte QMAP header per packet: LAN flows the IPA forwards in
hardware (eth0 offload is on) were missing. diag_bridge now counts the
radio bytes.
- [x] Counter kept across reboots, saved every 10 min and on stop, reset
      through `cgi-bin/reset_data_usage`
- [x] Confirm the gap: 5 minutes of real LAN traffic, radio DL 0.89 MB /
      UL 1.09 MB against `rmnet_ipa0` rx 0.32 MB / tx 0.01 MB. The old file
      was also corrupted: rx=100014384041 after 6 days with
      raw_rx_bytes=1230298011, about 23 x 4 GiB added (counter drops taken
      as 32-bit wraps)
- [x] IPA-inclusive source: diag_bridge counts the radio transport blocks
      all the time (LTE DL 0xB063, LTE UL 0xB139 first transmissions, NR
      DL/UL growth of the 0xB888/0xB881 cumulative counters) into
      `/data/simpleadmin/radio_usage`, published as `usage` and shown as
      Data Used; the reset CGI leaves `radio_usage.reset` for it.
      system_bridge's `rmnet_ipa0` counter is gone, the installer deletes
      `/data/simpleadmin/data_usage`
- [x] Verified on the modem (2026-10-25): over 5 minutes of real LAN
      traffic the counter grew DL 215.95 MB / UL 105.08 MB against radio
      rates of 216.30 / 121.07 MB (UL retransmissions excluded) and
      `rmnet_ipa0` 190.8 / 0.004 MB; saved on stop and reloaded; LTE UL
      retransmissions 4 % of first transmissions (Re-tx Index bit plausible),
      no refused steps; reset through the CGI zeroes it and sets `since`
- [x] diag_bridge exited with status 0 after a poll error and stayed down
      (systemd restarted only on failure): it now exits with an error and
      the unit uses `Restart=always`

## 4-tier watchdog
COPS → CFUN=4/1 → SIM switch → reboot, with rate limits, replacing
`connection_watchdog` (decided 2026-10-19). Never CFUN=0 on this modem.
- [x] Implementation: tiers, rate limits kept across reboots, JSON activity
      log, Connection Monitoring cards (tiers, limits, status, activity)
- [x] Merged on `Beta`
- [ ] Deploy, then trigger tiers 1, 2 and 4 on the modem (README,
      "Connection watchdog": unreachable ping target, one tier at a time)
      and check the Recovery Activity card
- [ ] Tier 3 (SIM switch), with a second SIM and with an empty slot: needs
      your OK, SIM switch was not among the authorized live tests

## Per-SIM profiles (APN + TTL)
Applied automatically when the ICCID changes (decided 2026-10-19).
- [x] Implementation: profiles in /data/simpleadmin/sim-profiles,
      `sim-profiles.timer` (30 s) and the watchdog's SIM switch apply them,
      SIM Profiles page with create/edit/delete/apply
- [x] Merged on `Beta`
- [x] Installed; create, apply unchanged (both steps "Unchanged"), TTL
      apply to 64 and back to off, delete: all verified on the modem
- [x] APN/PDP apply (CFUN=4/1) and restore: on 2026-11-26, profiles for
      a Wind SIM (slot 1) and a Very eSIM (slot 2), `internet.wind`; the
      slot switch left profile 1 empty both ways and the profile put
      `internet.wind` back with one radio restart (online in ~20 s)
- [x] Automatic apply on a SIM change: `check --now` right after
      `AT^SWITCH_SLOT`, both directions (2026-11-26)
- [x] Fallback profile (`fallback.conf`) for a SIM without its own: script
      (`resolve_profile`, `apply fallback`, `current` reports `PROFILE`),
      CGI (`fallback` as the profile id, `fallback` and `active.profile` in
      GET), SIM Profiles page (Fallback Profile card, badge on the active
      SIM, form without ICCID), en/it. Checked against a fake modem
      (stubbed `atcli_smd8`): no fallback, fallback after a slot switch,
      `--now`, own profile first, manual apply, bad references; CGI save,
      delete, apply and GET with a fake session
- [x] Fallback profile installed on the modem (2026-11-26, full
      `./install.sh`: only sim-profiles, the CGI and the front-end changed;
      both bridges identical): `sim-profiles current` reports
      `PROFILE=sim` for the Wind SIM, `fallback.conf` with `internet.wind`,
      the CGI serves it and the SIM Profiles page shows the Fallback
      Profile card, no console errors
- [ ] The fallback path live: a SIM without a profile of its own after a
      slot switch (both SIMs in the modem have one today)
- [x] One place for what depends on the SIM (2026-11-26): the page is now
      "SIM & APN" (URL unchanged), with the slot switch (it restores
      `^SLMODE` as before, then the CGI runs `sim-profiles check --now`) and
      the APN reset; Cellular Settings is radio only with a link card; the
      TTL on Local Network is read only with a link. CGI `check` action
      tested with a fake session
- [x] Slot switch from the SIM & APN page checked live (2026-11-26): to
      SIM 2 and back, both ways the CGI's `check --now` applied the profile
      at once (trigger `slot_switch`, ~20 s with one radio restart), the
      watchdog paused meanwhile and came back online, the page showed the
      new slot and the apply
- [ ] Check that the operator profile (MBN) does not rewrite profile 1
      after an apply

## diag_bridge fixes (bridge repository)
- [x] A former PCell stayed in `lte[]` next to the serving one: the PCell
      is now the serving cell named by RRC message headers and CA metrics
      (bridge `34534b4`, installed)
- [x] NR timing advance SCS taken from the SCG configuration in 0xB0C0 (and
      any 0xB825 that carries one): `ta_scs_estimated` gone on 2026-10-20
      (bridge `ea7cc88`, installed)
- [x] Merged to the bridge's `main` (`bc5f297`), installed: one PCell
      published, `diag_logs` carries each log's version
- [ ] Watch a real handover/reselection with the new build; capture a
      0xB825 body (`-d -c B825` across an attach)

## Core: stale SLAAC state on dc-rtr-01
`lte-backup` keeps default routes via modem link-locals that ra-guard
withdraws (router lifetime 0 every 5 minutes, confirmed with a dump), and
`vl300_lte1` keeps the SLAAC addresses of old prefixes since lte-watch was
removed. Worked on together with the proxmox-infra session.
- [x] ra-guard stopped on the modem (15:15) to test whether its
      router-lifetime-0 RAs re-create those routes on RouterOS: they do not,
      the stale routes only went away with a `vl300_lte1` bounce
- [x] proxmox-infra removed the stale addresses and bounced the interface
- [x] After the bounce the router failed duplicate address detection on
      its own address: radish (`-x`, ND proxy) answered for it because
      ra-guard held it as a permanent neighbor. ra-guard now routes the
      router's global addresses via its pinned link-local (`/128`) instead;
      the router took its address again at the next prefix (18:59)
- [x] ra-guard restarted (15:33)
- [ ] Decide whether the router-lifetime-0 RAs from stale link-locals stay:
      useless for RouterOS, harmless

## Page strings to locales
- [x] Move the English page strings to `locales/` (en, it): one namespace
      per page (registered in `lib/i18n/resources.ts`), the shell, the
      shadcn primitives that show text, and the Recent Activities and AT
      messages built outside React (`lib/i18n/message.ts`, translated at
      render)
- [x] Translate the Connection Monitoring files left out while the watchdog
      work changed them: `components/system/watchdog.tsx`,
      `latency-history.tsx`, `connectivity-status.tsx`,
      `watchdog-settings-card.tsx`, `watchdog-activity.tsx`,
      `hooks/use-watchdog.ts` (the `monitoring` namespace);
      `lib/bridge/store.ts` shows no text. The event details, the status
      note and the log still come in English from the watchdog daemon
- [x] Italian pages checked on the modem: 18 pages, no raw keys, no
      console errors, no 4xx (2026-10-19)

## Signal Details cleanup ✅
Done on 2026-10-20 after 13 h with every log subscribed.
- [x] diag_bridge subscribes in service mode only the 21 logs that arrive and
      feed the JSON; 0xB823, 0xB8D8, 0xB884, 0xB180, 0xB9CD (never seen),
      0xB14E, 0xB187, 0xB897 (no decoder) and 0xB8A1 (debug-only, about 20000
      a minute) only with `-d`/`-s` (bridge `9b48341`)
- [x] Fields this firmware never sends are hidden instead of a dash: NR SNR
      and per-chain SNR, NR TX power and path loss, the LTE neighbour card
- [x] The DIAG log coverage card stays at the bottom of Signal Details
      (cheap, and it is how a new firmware shows what it logs)

## Modem actions not exercised yet
They send the same commands as the classic pages did.
- [ ] SIM switch
- [ ] SMS send and delete (also through `atcli_smd8 -p`, `cgi-bin/send_sms`)
- [x] SMS inbox read in PDU mode (2026-12-30): with `AT+CSCS="UCS2"` text
      mode printed senders and bodies as hex and dropped the headers of
      long messages; 23 stored parts now read as 12 messages, accents and
      senders right
- [ ] IMEI write
- [ ] Watchdog save
- [ ] eSIM download
- [x] Unlocking a cell leaves `AT^SLMODE` at 1,0 instead of 1,7: same RATs
      (0 is automatic, 7 the 3G+4G+5G mask, every RAT of this modem); Cellular
      Settings then shows Automatic. Accepted (2026-10-20)

## Other
- [ ] QMI service rediscovery while Linux keeps running (a modem subsystem
      restart): `AT+CFUN=1,1` and `reboot` restart the whole system, after
      which system_bridge finds every service again (checked 2026-10-19);
      the in-process path (`qmi_lookup` when a service is marked lost)
      cannot be triggered from AT
- [ ] `config/simpleadmin.conf` is still served without login (no secret
      left in it). Hiding it would take a `D:*` line in `config/httpd.conf`,
      untested on busybox 1.29.3 httpd (started without `-c`)
- [x] Tailscale auth key in the GET query string of `cgi-bin/tailscale`:
      risk accepted (2026-10-07)
- [x] Front-end lint errors (2026-11-26): the 13 `react-hooks` errors
      (`set-state-in-effect` x12, `purity` x1) fixed: initial loads start
      with `setTimeout(fn, 0)` in the effect (as `use-sim-profiles` did),
      nav group and SMS dialog adjust state while rendering, unit
      preferences use `useSyncExternalStore`, `AnimatedBeam` (unused) has a
      fixed default duration. `eslint .`: 0 errors
- [ ] Front-end lint warnings left: 13 `no-location-assign-relative-destination`
      (`window.location.href` to internal pages), 4 `no-img-element`, 1
      `react-hooks/incompatible-library`
- [x] Lint fixes checked on the modem (2026-11-26, `--onlywww`, browser):
      SMS inbox loads and the compose dialog is empty on every opening,
      the sidebar opens the active item on load and on in-app navigation
      (desktop width; on mobile the sheet closes anyway), `/reboot/` without
      the flag goes to the login, About, credentials, Tailscale, Local
      Network, Cellular Settings, eSIM and the dashboard load; no console
      errors
- [x] Dropbear 2026.95 replaces the firmware's 2020.80 (2026-12-30,
      `deploy/dropbear`): key login, `scp -O` both ways, same host keys,
      hybrid post-quantum key exchange; the fallback to the firmware's
      Dropbear checked with a broken link, the listener restarted after a
      SIGKILL, a second install changes nothing
- [ ] Dropbear: root password login (only key login checked) and a start at
      boot through `dropbear-start`

## Done on 2026-10-19 ✅
- [x] Text assets installed gzip-only (web root 5.5 → 2 MB, rootfs 4.9 →
      7 MB free); `.html` pages also uncompressed for Next.js prefetches
- [x] Band lock and reset, LTE and NR cell lock and unlock, APN change
      exercised on the modem and restored
- [x] APN change and airplane mode use CFUN=4, not CFUN=0 (which lost the
      SIM until a reboot)
- [x] system_bridge back with every QMI service after a full restart
- [x] `bridge0` link-local stable across reboots (`fe80::255:7bff:feb5:7df7`)
- [x] Dashboard Recent Activities from DIAG events, radio changes and the
      connectivity checks, with the event model shared with Signal Details
- [x] QMI NR SINR copied only onto the same NR PCI, summary recomputed
      after the QMI merge
- [x] Antenna Statistics, Antenna Alignment, Frequency Calculator
- [x] next 16.4.2, clean `BUILD` stamp, change password from the user menu,
      `get_sys_info` removed, GUI toggle key out of the web root

## Done before ✅
- [x] Shell: sidebar, session gate, login, user menu, en + it
- [x] Dashboard from diag_bridge / system_bridge, About page, reboot countdown
- [x] Every former page rebuilt (Signal Details, Cellular Settings, Band and
      Cell Locking, SMS Center, eSIM, Local Network, Connection Monitoring,
      Tailscale, AT Terminal, Credentials, System)
- [x] Signal Details on the AirScreen-based diag_bridge (2026-10-17/18):
      throughput, carrier table, radio events log, trends, histograms,
      neighbours, per-carrier cards, DIAG log coverage; dashboard CQI, rank,
      TX power, cell distance
