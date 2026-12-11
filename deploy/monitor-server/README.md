# Third Eye monitor on the Lightsail server

The trade watcher (stops, targets, holdings check at 15:50, crash alerts) runs on the AWS Lightsail
server next to the iTeam relay instead of the Windows PC. It listens only on 127.0.0.1 and is reached
through Tailscale, like on the PC: nothing is opened to the internet, and the firewall is unchanged.

## One-time setup
1. GitHub → deven86/thirdeye → Settings → Secrets and variables → Actions → New repository secret:
   - `SERVER_HOST` = `relay.iteamchat.in`
   - `SERVER_SSH_KEY` = the whole Lightsail private key file (Lightsail → Account → SSH keys →
     Download the default key for Mumbai), the same file as iTeam's `RELAY_SSH_KEY`.
2. Actions → **Monitor server** → Run workflow. It tests, builds and installs the monitor.
3. Lightsail → the instance → Connect using SSH, then type `thirdeye-pair`.
   The first time it shows a Tailscale link: open it and sign in with the same account as the iPhone.
   It then prints the server's Tailscale address (100.x.x.x) and a 6-digit code.
4. Third Eye → Settings → Alerts: replace the PC address with that 100.x.x.x address, enter the code,
   then run the PC self-test there.
5. On the Windows PC (Command Prompt as administrator, in the monitor folder): `thirdeye-monitor uninstall`,
   so the PC stops sending duplicate alerts.

## Apple push key
The install reuses the iTeam relay's key (`APNS_KEY_FILE` in /etc/iteam-relay/relay.env): a .p8 key
belongs to the Apple developer team, not one app. If the relay has none, add secrets `APNS_KEY_ID`
(the 10 letters in AuthKey_XXXXXXXXXX.p8) and `APNS_P8` (the file's text) and run the workflow again.

## Daily use and updates
Nothing. `thirdeye-status` in the browser terminal shows what it watches. To update, run the
Monitor server workflow again; the pairing and watched trades are kept.
On the server, secrets are stored in /var/lib/thirdeye-monitor (mode 700, user thirdeye),
not encrypted as on Windows (DPAPI), so keep the Lightsail key private.

The iTeam relay owns ports 80 and 443. The monitor uses only 127.0.0.1:8787, published to the tailnet as TCP 8788, so the relay is untouched; nothing of the relay is changed or restarted (its Apple key is only copied).
