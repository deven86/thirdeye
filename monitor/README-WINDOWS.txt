THIRD EYE MONITOR (Windows)
===========================

Watches your Third Eye trades 24x7 and sends alerts to your iPhone, even when the app is closed:
entry zone reached, stop-loss hit or close, each take-profit, the plan's time limit, sharp moves
against you, and a 09:00 / 21:00 summary.

SETUP (once)
1. Make a folder C:\ThirdEye and put thirdeye-monitor.exe in it.
2. Put your Apple key file AuthKey_XXXXXXXXXX.p8 in the same folder (see the guide).
3. Install Tailscale on this PC and on your iPhone, signed in with the same account.
4. Start menu -> type "cmd" -> right-click Command Prompt -> Run as administrator, then:
       cd C:\ThirdEye
       thirdeye-monitor install
   It shows your PC address and a 6-digit pairing code.
5. iPhone: Third Eye -> Settings -> Alerts -> enter the address and code -> Connect -> Send test alert.

If Windows SmartScreen says "Windows protected your PC": click "More info" -> "Run anyway"
(the program is not code-signed; it is built from the public source on GitHub).

POWERSHELL: Windows Terminal opens PowerShell, which runs a program in the current folder only with .\ in
front. There, type  .\thirdeye-monitor install  /  .\thirdeye-monitor pair  /  .\thirdeye-monitor status

UPDATING to a new version: download the new zip, unzip thirdeye-monitor.exe over the old one in C:\ThirdEye
(stop it first with  thirdeye-monitor uninstall  if Windows says the file is in use), then run
thirdeye-monitor install  again as administrator. Your pairing and settings are kept.

DAILY INVESTMENT CHECK (0.11+): every trading day at 15:50 IST the PC checks the investments you hold
(Pro mode -> Investment list) and NIFTY 50, and alerts when a holding leaves its uptrend (it turns SELL),
comes back, or when NIFTY falls below its 50/200-day average or 10% / 20% below its high.

OTHER COMMANDS (in C:\ThirdEye)
  thirdeye-monitor status      what it watches, last prices, recent alerts
  thirdeye-monitor pair        a new pairing code
  thirdeye-monitor uninstall   remove the background task

Full step-by-step guide: https://github.com/deven86/thirdeye/blob/main/docs/ALERTS.md
