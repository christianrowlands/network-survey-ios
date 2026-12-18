# Network Survey for iOS: user guide

Network Survey records the Wi-Fi access points, Wi-Fi clients and Bluetooth LE
devices around you, each tagged with location. Because iOS cannot scan Wi-Fi,
the app uses a small ESP32 sensor called NS Scout as its radio. This guide covers
everything from pairing the Scout to getting the data out.

Contents:

1. [What you need](#what-you-need)
2. [Pairing a Scout](#pairing-a-scout)
3. [Using several Scouts](#using-several-scouts)
4. [Starting a survey](#starting-a-survey)
5. [While a survey runs](#while-a-survey-runs)
6. [Where the data goes](#where-the-data-goes)
7. [Looking at the data](#looking-at-the-data)
8. [Wi-Fi watchlist](#wi-fi-watchlist)
9. [Nearby Bluetooth (no NS Scout needed)](#nearby-bluetooth-no-ns-scout-needed)
10. [Privacy controls](#privacy-controls)
11. [Updating Scout firmware](#updating-scout-firmware)
12. [Troubleshooting](#troubleshooting)

## What you need

- An iPhone with iOS 18 or later.
- An NS Scout: an ESP32 board running the Network Survey firmware. An
  ESP32-C5 board is recommended, because it is the only supported chip that
  hears 5 GHz. [networksurvey.app/scout](https://networksurvey.app/scout)
  says what to buy and how to install the firmware the first time. In the app,
  **Survey > Scouts > New to NS Scout?** walks through the same steps.
- No Scout yet? Open **Survey > Scouts** and turn on **Demo Scout**. It is a
  simulated Scout with made-up data, so you can try every screen. Data from
  the demo Scout is never sent to NS Analytics.

The app asks for two permissions:

- **Bluetooth**, to talk to your Scout. It is asked the first time you open
  Scouts (or Nearby Bluetooth, whichever comes first).
- **Location (While Using)**, to place each record on the map. Allow
  **Precise** location; with approximate location the map is not useful. The
  app never asks for "Always": a survey you start keeps location running in
  the background until you stop it.

The app has five tabs:

- **Survey** starts and stops a survey and shows it live. **Scouts** at the
  top right pairs and manages your Scouts.
- **Signals** lists the access points, clients, probe requests and Bluetooth
  devices a survey saw.
- **Map** shows them where they were heard, plus nearby cell towers.
- **Tools** holds Nearby Bluetooth, the Wi-Fi watchlist, the Wi-Fi spectrum
  and the OUI and PLMN lookups.
- **Settings** is where the data goes, privacy, this phone and help.

## Installing the Scout firmware

A new board needs the Scout firmware once. On a computer with Chrome or Edge,
go to <https://install.networksurvey.app/> and plug the board in with a USB
data cable. Click **Connect board** and pick the board from the list your
browser shows, choose which board it is, then click **Install NS Scout**. It
takes about a minute, and the installer then shows the Scout's name. Later
updates install from the app over Bluetooth. Which boards work and where to
buy them: <https://networksurvey.app/scout#what-you-need>.

## Pairing a Scout

1. Power the Scout. A new Scout is ready to pair as soon as it is on. Boards
   with an LED blink it cyan fast (yellow on the XIAO ESP32-C5); the
   T-Display C5 has no LED.
2. In the app, open **Survey** and tap **Scouts** (or **Find Scouts** in the
   Still to do list).
3. Hold the Scout next to your iPhone. It appears under **Scouts in range** as
   `NS-XXXX`, where `XXXX` is its short ID (also shown by the web installer).
4. Tap the Scout. When iOS asks, tap **Pair**. The Scout moves to **Your
   Scouts** and its LED turns solid blue (solid yellow on the XIAO).

A Scout that has never been paired is always ready to pair. A Scout that
already has a phone is shown as **Paired with another phone** or **Not ready
to pair**. To pair it with this iPhone, hold its **BOOT** button for about
3 seconds, then tap it within 60 seconds. A Scout
keeps one pairing: pairing a new phone replaces the old one.

After pairing, the app reconnects to the Scout on its own whenever it is in
range. You do not need to pair again. With no survey running, the app lets go
of the Scout while it is in the background, which saves battery on both, and
reconnects when you open it again. During a survey it stays connected.

A Scout on battery turns itself off when it has not been used for 30 minutes,
never during a survey. It tells the app first, and its row shows **Turned
off**. When the app cannot reach a Scout for a while and no survey is running,
the row shows **Probably off**. Either way the Scout's page and the Survey
screen say how to turn it on: on the LILYGO T-Display C5, hold the **IO0**
button for 2 seconds. The app connects as soon as it is on.

Tap a Scout under **Your Scouts** to see its details: model, firmware version,
battery, GPS, what it is doing now, and its role. From there you can
**Connect** or **Disconnect** it, update its firmware, or **Remove Scout**.

**Removing a Scout** stops the app from connecting to it. Both the Scout and
the iPhone keep their pairing, so it shows under **Other Scouts** as **Used with
this iPhone before** and you can add it back with one tap, without pairing again.

**Erase pairings on the Scout** (under Advanced, while connected) makes the
Scout forget every phone. You only need it before giving a Scout away for good:
to pair it with another phone, holding BOOT for 3 seconds is enough. iOS keeps
its own copy of the pairing and apps cannot remove it, so after an erase the
app walks you through **Settings > Bluetooth > Forget This Device**.

## Using several Scouts

You can use up to four Scouts at once, for example two ESP32-C5 Scouts to
cover 2.4 and 5 GHz faster, or a third Scout just for Bluetooth. Pair each one
as above.

By default every Scout is on **Automatic**: the app splits the channels
between the Scouts, so each one hops fewer channels and misses less. When you
mix ESP32-C5 Scouts with 2.4 GHz-only Scouts, the 2.4 GHz Scouts take 2.4 GHz
and the ESP32-C5 Scouts take 5 GHz. With BLE on and two or more Scouts on
Automatic, one of them listens to Bluetooth full time.

To set a Scout's role yourself, tap its chip on the Survey screen or open its
details:

| Role | What the Scout does |
|---|---|
| Automatic | Shares the channels with your other Scouts. Recommended. |
| 2.4 GHz only | Hops the 2.4 GHz channels. |
| 5 GHz only | Hops the 5 GHz channels (ESP32-C5 Scouts). |
| One channel | Stays on one channel, so nothing on it is missed. |
| Bluetooth only | Listens to Bluetooth all the time, no Wi-Fi. |

Role changes apply right away, even during a survey.

## Starting a survey

The **Survey** tab is where a survey starts and stops.

**Still to do** lists anything that blocks a survey: Bluetooth off, no Scout
connected, location not allowed. Each item has a button that fixes it or takes
you to the right place.

**What should it survey?** Turn on what you want to record:

| Tile | Records | Default |
|---|---|---|
| Wi-Fi APs | Access points and their beacons | On |
| Wi-Fi Clients | Devices and their probe requests | On |
| Bluetooth | Bluetooth Low Energy advertisements | Off |
| Raw frames | Raw 802.11 frames, saved to a pcapng file | Off |

Raw frames are limited by the Scout's Bluetooth link, so the pcapng file is a
sample of the traffic, not a full capture. They are only saved to files.

**Where should the data go?** Turn on one or more destinations: **NS Analytics**,
**Files**, **MQTT** and **gRPC**. A destination that is not set up yet
shows **Set up** (or **Register** for NS Analytics). See
[Where the data goes](#where-the-data-goes).

A sentence under the sections says what Start will do, for example "Will save
Wi-Fi access points and clients to files on this iPhone." Then tap **Start
survey**.

What to survey and where the data goes are fixed for the length of a survey.
To change them, stop and start a new one.

## While a survey runs

The Survey screen shows:

- The elapsed time and the **Mission ID**, the survey's ID in every record, in
  your CSV files and in NS Analytics (tap copy to copy it). It is "NS", this
  iPhone's 8-character ID and the start time, for example
  `NS 12FE3A4B 20261023-140300`.
- A chip per Scout: its role and channels, the channel it is on now, battery,
  records per second and records lost.
- How many unique access points, clients and Bluetooth devices this survey
  has seen.
- A row per destination: whether files are saving, streams are connected,
  how many records are queued, and when NS Analytics last uploaded. **Upload
  now** sends the NS Analytics queue right away.

When a Scout's battery gets down to 20 %, and again at 10 %, the Survey
screen says so. With the app in the background you get a notification
instead, if you allowed notifications for Network Survey (the watchlist asks
for them). The charge comes from the Scout's battery gauge when it has one
(the T-Display C5), otherwise it is estimated from the battery voltage.

You can lock the phone and put it in a pocket. The survey keeps going,
iOS shows the blue location indicator, and a Live Activity on the Lock Screen
and in the Dynamic Island shows the record count and Scout state. While the
Survey tab is open and the app is in front, the screen stays on.

If a Scout goes out of range, its chip shows **Reconnecting** and the app
reconnects when it comes back. The Scout keeps surveying in the meantime, and
the survey keeps the same Mission ID. How much of the gap is kept depends on
the Scout:

- **Scouts with PSRAM** (the ESP32-C5 boards) running firmware 0.2.0 or later
  keep each record until the app confirms it, so nothing is lost to the
  dropout itself. Once back in range the Scout sends what it stored, and its
  details show **Catching up** until it is done. Those records get the phone's
  location from when they were made. Without the phone the Scout keeps
  surveying until the oldest record it holds is about 2 hours old (as far back
  as the app keeps locations) or its storage is full, and for at most 4 hours.
- **Scouts without PSRAM** (C6, S3 and C3 boards), and Scouts with older
  firmware, work as before: they keep surveying for 5 minutes without the
  phone, but hold only a few seconds of records and drop the oldest when full,
  so most of what they hear out of range is lost.

A Scout that stopped surveying by itself while it was away is started again
when it reconnects. The Survey screen then says why it stopped and when it
came back, since the survey has a gap for that Scout, and its details show
the reason under **Stopped capturing**.

Tap **Stop**, then **Stop survey** to end it. If a Scout is still catching up,
the survey shows **Finishing** with how much is left to send and saves those
records before it ends. **Skip** ends it right away and discards what the
Scout has not sent. If the Scout stops sending for about 15 seconds, the
survey ends without them and the Scout keeps them for your next survey. A
Scout with PSRAM that is out of range when you stop also keeps what it stored
and hands it to the next survey. If the app was closed while a survey ran (for example
the phone restarted), the Survey screen offers to **Resume** it or **End it**
the next time you open the app.

The app stops a survey by itself when the iPhone runs low on storage, and says
so on the Survey screen.

## Where the data goes

All data stays on your iPhone unless you set up a stream or an upload.

### Files

**Files** opens from the folder button on the Files row of the Survey tab,
from **Files for this survey** in the title menu of Signals and the Map, from
**See files** after you stop a survey, and from **Settings > Files**. Opened
for one survey, it shows just that survey's files; tap **Show every survey's
files** for the rest. **Save files on this iPhone**, at the top, is on by
default. Each survey gets its own folder of files:

- Network Survey CSV files for Wi-Fi access points, Bluetooth, clients and
  probe requests (the Wi-Fi and Bluetooth files use the same format as the
  Network Survey Android app).
- A pcapng file of raw frames, when **Raw frames** is on.

Below the options, Files lists the surveys with their files. Tap a file to
preview it, share one file or a whole survey, or delete a survey (which also
removes its map and list data). After you tap **Stop**, the Survey tab shows
**Survey saved** with **Share files** for the survey that just ended. **Open in Files** opens the folder in the iOS Files
app, under **On My iPhone > Network Survey > Surveys**.

The columns of every file are described in [csv-formats.md](csv-formats.md).

### MQTT

**Settings > MQTT** streams records as NS Messaging JSON to an MQTT broker you
run, the same way the Network Survey Android app does.

- **Host** and **Port** (8883 by default), **TLS** (on by default), optional
  **Client ID** (the app picks one if empty), **Username** and **Password**.
- **Topic prefix** goes in front of every topic, for example `site1/`.
- Topics: `80211_beacon_message` (access points), `80211_probe_request_message`
  (probe requests), `bluetooth_message` and `device_status_message`.
- **Stream client records** (experimental) also sends Wi-Fi client records on
  `80211_client_message`, new in NS Messaging 2.7.0.
- The [Wi-Fi watchlist](#wi-fi-watchlist) streams too, unless you turn off
  **Stream over MQTT** on the Watchlist screen: `watchlist_match_message` for
  each sighting (`WatchlistMatch`) and `watchlist_entry_message` with your
  whole watchlist (`WatchlistEntryUpdate`), sent when the broker connects and
  whenever the list changes.
- The queue holds records while the broker is unreachable (20,000 by default,
  0 means no limit) and sends them when the connection comes back. With no
  limit, the queue still holds at most 20,000 records until the broker is first
  reached in a survey, so a wrong host does not fill the phone.

A broker on your local network needs the Local Network permission, which iOS
asks for the first time.

### gRPC

**Settings > gRPC** streams records to a gRPC server that implements the NS
Messaging services (for example one built from the NS Messaging library).

- **Host** and **Port** (2621 by default), and **TLS** (off by default).
- The queue size set under MQTT also applies to gRPC.
- Access points, probe requests, Bluetooth and device status each go on their
  own stream. Client records are not sent over gRPC yet.

### NS Analytics

NS Analytics is a web platform that puts surveys from every phone in a
workspace on one map. Uploading is optional and needs a workspace.

**To register this iPhone:**

1. In NS Analytics, a workspace admin creates a device registration QR code
   or link.
2. In the app, open **Settings > NS Analytics** (or tap **Register** next to NS
   Analytics on the Survey screen).
3. Tap **Scan QR code** and point the camera at the code, or copy the link and
   tap **Paste**.
4. Confirm. The screen shows the workspace name and **Registered**.

**Uploading.** With **Upload to NS Analytics** on, records are queued on the
phone and uploaded every 15 minutes during a survey (you can pick another
interval, or **Only when a survey stops**), and again when the survey stops.
Uploads finish in the background. Records without a location are not
uploaded. If the phone is offline, records wait in the queue and go up later.

NS Analytics receives access points, Bluetooth devices and device status.
**Upload probe requests** and **Upload client records** are experimental: NS
Analytics does not store these yet, so leave them off unless you have been
asked to test them.

Surveys that use the demo Scout are never uploaded.

**Unregister this phone** stops uploads. Records that were not uploaded yet
stay on the phone and go up if you register again.

### Device name

**Settings > Device name** sets the name stamped on MQTT and gRPC records, so
you can tell phones apart on the server. By default it is `iPhone-` and four
characters from this install's ID.

## Looking at the data

- **Map** shows what the survey running now has seen, at the place each one
  was strongest. Nearby markers group into
  clusters; tap a cluster to zoom in, or a marker to open its details. The
  options menu filters by type and band, shows your track, switches to
  satellite imagery, and edits privacy zones.
- **Towers** on the Map shows cell towers near you, also without a survey. See
  [Cell towers](#cell-towers).
- **Signals** has tabs for access points, clients, probe requests and
  Bluetooth devices, with
  search, sort (signal, last seen, frame count, name) and filters (band,
  security, hide randomized addresses). The Bluetooth list also has **Named
  only** and **Find My trackers**.
- **Find My trackers**: an AirTag gets an **AirTag** tag, and another Find My
  tracker or accessory a **Find My** tag. The app reads this from the
  device's Apple Find My advertisement. A device's details show its **Find My
  type**, also for iPhones, Macs and AirPods. A Find My accessory can't be
  told apart from a second-generation AirTag without connecting to it, and a
  survey never connects.
- **By SSID** (the default) groups access points by network name: one row
  per network with its number of access points, security, bands and
  strongest signal. Tap a network to show its access points, and tap again
  to hide them. Hidden and unnamed networks stay one row per BSSID. **By
  BSSID** lists every access point on its own row. The choice is kept.
- **Spectrum** (**Tools > Wi-Fi spectrum**, or the chart button at the top
  left of **Signals > APs**) shows
  how busy each Wi-Fi channel is. Each access point is a curve over the
  channels it uses, as wide as its channel width and as high as its signal.
  It shows the access points heard in the last 2 minutes, kept live while a
  survey records; for a past survey, the last 2 minutes of that survey. Pick
  2.4 or 5 GHz at the top, and for 5 GHz a channel range. Tap a curve or a
  row under the chart to open that access point.
- **Details** show everything known about one access point, client or
  Bluetooth device, a signal chart, and related devices (an access point's
  clients, a client's access points and the networks it probes for).
- **Manufacturers** appear next to each address in Signals and on the detail
  screens, from the IEEE MAC address registries built into the app, so
  nothing is looked up online. Randomized addresses, and the documentation
  addresses the Demo Scout uses, have no manufacturer. Tap **Manufacturer**
  (**Address registered to** for Bluetooth) on a detail screen to see the
  registry entry, or use
  **Tools > OUI lookup** for any address or its first 6 hex digits.
- **Between surveys** Signals and the Map show **Not surveying** instead of
  the last survey, because a Scout only hears while a survey runs. Tap
  **Show last survey**, or pick any survey from the title menu, to look back
  at one. A **Past survey** bar with its date stays at the top until you tap
  **Close**, and starting a new survey always switches back to it.

### Cell towers

Tap **Towers** at the top of the Map to show cell towers. The iPhone does not
survey cellular networks; the towers come from the Network Survey tower
service, the same one the Android app uses, with data from
[OpenCelliD](https://opencellid.org) (CC BY-SA 4.0) and, for Poland,
[BTSearch](https://btsearch.pl).

- To find towers, the app sends the area shown on the map to the tower
  service, with the app's version. Nothing from your surveys is sent. The first time you turn towers
  on, the app asks before it sends anything.
- Zoom in to a city or region to see towers. Each tower is a rounded square
  in its operator's color (the same colors as the Android app), with its
  generation (2G to 5G). Towers close together group into a counted bubble;
  tap it to zoom in.
- Tap a tower for its details: operator, area code (LAC or TAC), cell ID,
  eNodeB and sector for LTE, PCI, estimated range, when it was first and last
  seen, and how far it is from you. **Look Around** shows the street near the
  tower where Apple has imagery. **Directions** opens Apple Maps. The map
  draws the tower's range and a line from you to it.
- The filters button next to **Towers** picks technologies (5G NR and 4G LTE
  by default), one operator, the data source and how recently a tower must
  have been seen.
- **Find a tower** in the options menu looks up a tower by MCC, MNC, LAC or
  TAC and cell ID.
- **Tools > PLMN lookup** finds mobile network operators by MCC (310),
  MCC-MNC (310-260), country or operator name, with their brand, company,
  country, status, bands and TADIG code. **Look up operator** on a tower's
  details opens it for that tower's MCC-MNC. Each search is sent to the
  tower service, so it needs a connection. Builds from source without a
  tower service key cannot look up operators.

Tower positions are estimates from crowd-sourced measurements and can be off
by hundreds of meters.

## Wi-Fi watchlist

The watchlist keeps Wi-Fi networks you care about. When a Scout sees one
during a survey, you get a notification and the sighting is saved with its
time, signal and location. Open it from **Tools > Watchlist**. Tapping a
notification shows the sightings over whatever tab you are on, and while a
survey records the Survey tab shows how many watched networks it has seen.

- **Watch a network** by its name (SSID) on any access point, by one access
  point's MAC address (BSSID), or by both together. With both, it matches only
  when that access point broadcasts that name. Names and addresses match
  without regard to case, and a hidden network never matches a name.
- **Add from an access point:** on its details, tap **Add to watchlist**. The
  form is filled in from the access point; pick **Network name**, **Access
  point** or **Both** and tap **Add**. Adding from there also turns
  **Watchlist alerts** on. A probed network's details have **Add to
  watchlist** too, for its name. Or tap **+** on the Watchlist screen to type
  one in.
- **Watched** marks a watched access point in Signals and on its details.
- **Watchlist alerts** at the top of the Watchlist screen turns watching on
  and off for the whole list. Each network also has its own **Alerts for this
  network** switch, to mute it without removing it.
- **Notifications:** the app asks to send notifications when you add your
  first network. A network alerts when it appears after being gone for a
  minute, not on every scan, and the same network alerts at most once every
  15 minutes. Alerts work with the app in the background while a survey runs.
  If notifications are off, sightings are still saved, and the Watchlist
  screen says so.
- **History** lists each network that was seen, with how many times, when it
  was last seen and the best signal. Search it, sort it by **Most recent**,
  **Strongest** or **Most seen**, or clear it. Tap a network (here or on the
  Watchlist screen) for each sighting, with a map of the ones that have a
  location.
- **What is checked:** every access point a Scout hears during a survey,
  including networks on your ignore list. Records a Scout sends late, after
  being out of range, never alert. Inside a privacy zone a sighting is saved
  without its location.
- **Share:** **More > Share watchlist** on the Watchlist screen, or the share
  button on one network, makes a `https://networksurvey.app/app/watchlist`
  link with the networks in it (up to 100). It is the same link format the
  Network Survey Android app opens, documented on the
  [link format page](https://networksurvey.app/manual/advanced/watchlist-deep-links/).
- **Import:** open a watchlist link on the iPhone, or tap **More > Import from
  a link** and paste it (a message with the link in it works too). You see the
  networks first, with the ones you already watch marked **Already saved**;
  **Add** adds only the new ones and turns watchlist alerts on. Nothing already
  on your list is changed. A link with anything out of bounds (a malformed MAC
  address, a name that is too long, more than 100 networks) is refused whole.
- **MQTT:** while a survey streams to an MQTT broker, sightings and your
  watched networks (with their names) are sent to it, as on Android. Turn off
  **Stream over MQTT** on the Watchlist screen to keep the watchlist on the
  iPhone. A phone that never had a watched network sends nothing. See
  [MQTT](#mqtt).

The watchlist and its history stay on this iPhone unless you share them or
stream them over MQTT. Sightings are kept for 90 days.

## Nearby Bluetooth (no NS Scout needed)

**Nearby Bluetooth** lists the Bluetooth LE devices this iPhone's own radio
can hear, without a Scout. Open it from **Tools > Nearby Bluetooth**, from the
link under Still to do on the Survey tab when no Scout is connected, or from
**Signals > Bluetooth** when no survey is running. It is not available while
a survey runs.

It is a separate tool, not a survey:

- The list is live and stays on the iPhone. Nothing it hears is saved, shown
  on the Map or in Signals, written to files, or sent to MQTT, gRPC or NS
  Analytics. Closing it clears the list.
- It only works while its screen is open. iPhones don't let apps look for
  nearby devices in the background, so it pauses when you leave the app; tap
  **Look again** when you come back. **Pause** and **Look** stop and resume it.
- iPhones hide Bluetooth addresses from apps, so a device that changes its
  address (most phones, watches and earbuds do, every 15 minutes or so) shows up
  again as a new row.
- While it looks, the iPhone may ask nearby devices for their names. A Scout
  only listens.

Tap a device for its signal over the last two minutes and what it advertises:
company, services, TX power, Find My type and manufacturer data. Find My
trackers get the same **AirTag** or **Find My** tag as in Signals. **Hide for
now** removes it from the list until you close Nearby Bluetooth.

What this iPhone can and can't see:

| | Nearby Bluetooth (this iPhone) | Survey with an NS Scout |
|---|---|---|
| Device address | No, iOS hides it | Yes |
| Fixed or randomized address | No | Yes |
| Same device across surveys and phones | No | Yes, for fixed addresses |
| Works with the iPhone locked or in a pocket | No | Yes |
| Wi-Fi | No | Yes |
| Saved, mapped, exported or uploaded | No | Yes |
| Signal, company and services | Yes | Yes |

## Privacy controls

Network Survey records radio metadata such as network names and hardware
addresses. These controls help you keep out what you do not want. All of them
are off or empty until you set them up, and changes apply to a running survey
right away.

### Privacy zones

Nothing is recorded while you are inside a privacy zone, for example your home
or office. Records, your track and device status location are all left out.

- **To add a zone:** on the **Map**, open the options menu and choose **Edit
  privacy zones**, then long-press where the zone should be. Name it and set
  the radius (25 m to 2 km). You can also start from **Settings > Privacy
  zones**.
- Zones are checked against the phone's location fix, allowing for its
  accuracy: a record that might be inside a zone is dropped. Without a
  current fix, the last fix from the past 5 minutes decides.
- Zones apply to new records. They do not delete data recorded earlier.

### Ignore list

Networks and devices on the ignore list are never recorded or sent anywhere,
for example your own access points or phone.

- On a detail screen, tap **Ignore** and choose this access point (BSSID),
  every network with this name (SSID), or this device (MAC).
- Or add entries in **Settings > Ignore list**: an SSID (exact match, case
  sensitive), a BSSID, a MAC address, or a MAC prefix.

### Randomized MAC addresses

Most phones use a random, changing MAC address when they look for networks,
and many Bluetooth devices do the same. The app marks these with a
**Randomized** badge in the lists, and **Hide randomized addresses** in the
Signals filter hides them.

- For **clients**, randomized means a locally administered address.
- For **Bluetooth**, the badge is shown only for private random addresses,
  the kind that change over time.
- **Access points** never get the badge. A locally administered BSSID usually
  means a virtual access point (one radio serving several networks), and the
  details say so.

### Crash reports

App Store builds send a report to the developers when the app crashes or
hangs, so the bug can be fixed. Unlike the controls above, this is on until
you turn it off: **Settings > Send crash reports**.

- A report holds the app version, the iPhone model and iOS version, and what
  the app's code was doing. It never includes survey data, location, network
  names, addresses, screenshots or anything about you.
- The same switch covers session records: a short note each time you use
  the app, with the app version, how long the session lasted and whether it
  ended in a crash, so the crash-free rate can be measured.
- Reports go to Sentry, a crash reporting service. Builds made from the
  source code send nothing, and there the switch is not shown.

## Updating Scout firmware

Scout firmware updates go over Bluetooth from the app.

1. Open **Survey > Scouts**, tap the Scout, then **Update firmware**.
2. Tap **Check for update**. The app downloads the latest release and checks
   its signatures.
3. If a newer version is available, tap **Install**. Keep the phone next to
   the Scout and the app open until it finishes (usually a minute or two);
   the screen stays on during the update.
4. The Scout restarts into the new firmware and the app reconnects.

Updates are not possible during a survey, or for the demo Scout. If the link
drops during an update, the app resumes where it left off; **Resume update**
continues after a failure. If the new firmware does not start properly, the
Scout goes back to its previous version by itself.

When the app says a Scout **Needs a firmware update**, the Scout speaks an
older protocol version than the app. Update it before surveying.

**Install firmware from file** (on the Scout's page) installs a firmware image
you have on the phone, for example a build of your own or a Scout that has no
official image. Choose the `.bin` file and, if you have them, its `.sig` and
`.mldsa87.sig` files. On iOS 26 and later a signed file needs both; with only
one of them the app refuses the file. Below iOS 26 the `.sig` is enough. A
file without signatures can still be installed, but the app warns you and
asks you to confirm.

## Troubleshooting

**The Scout does not show under Scouts in range.**
- Check that it is on. On boards with an LED, it blinks cyan fast when it is
  ready to pair, or a short blue blink every 2 seconds when it is waiting for
  the phone it is paired with. Hold it within a few meters of the iPhone.
- A Scout that is connected to another phone does not advertise. Disconnect
  it there, or switch that phone's Bluetooth off.
- Check that Bluetooth is on (Control Center) and that Network Survey is
  allowed to use it (**Settings > Network Survey > Bluetooth**).

**"Probably off" or "Turned off".** The Scout is off, or out of range with no
survey running. Turn it on (on the T-Display C5, hold IO0 for 2 seconds) or
bring it within a few meters; the app connects on its own.

**"Paired with another phone" or "Pairing refused".** The Scout belongs to
another phone, or its pairing window closed. Hold the Scout's BOOT button for
about 3 seconds, then connect again within 60 seconds.

**"Pair this Scout again" or "Pairing lost".** The Scout no longer has this
iPhone's pairing (it was reinstalled, its pairings were erased, or it was
paired with another phone), but iOS still has its half. The app notices this
as soon as the Scout is nearby. Tap **Show me how**: it lists the steps
(**Settings > Bluetooth**, the info button next to the Scout, **Forget This
Device**) and connects the Scout again on its own when you come back to the
app. iOS does not let apps remove a pairing themselves.

**Starting over with a Scout.** To delete every pairing on the Scout, power
it up, then within 5 seconds press and hold BOOT for about 10 seconds until
the LED flashes white. (Holding BOOT while the Scout powers up starts its
download mode instead; just power it up again.) Then connect it in the app
and follow **Show me how** to forget it in iOS Settings.

**Start is disabled.** The text above the button says why: no Scout
connected (or the Scout is off), nothing to survey, no destination turned on,
or location not allowed.

**Records are being lost.** A Scout chip shows records lost when the
Bluetooth link cannot keep up, usually because the phone is too far from the
Scout or the radio band is very busy. Keep the Scout close to the phone, turn
off **Raw frames** if you do not need them, or spread the work over more
Scouts.

**The map is empty or records are in the wrong place.** Check that location is
allowed with **Precise** on, and that the phone has a fix (the Survey screen
shows the location source and accuracy). Records made inside a privacy zone
are left out on purpose.

**MQTT or gRPC shows "Can't connect".** Check the host, port and TLS setting
(MQTT over TLS usually uses port 8883, plain MQTT 1883). For a server on your
local network, allow **Local Network** for Network Survey in iOS Settings.
Records are kept in the queue while the server is unreachable.

**NS Analytics shows "Not uploading" or "Paused".** The registration may have
been removed in NS Analytics (register again), or the workspace has reached
its upload limit (uploads resume at the time shown). Records stay queued on
the phone either way.

**The survey stopped by itself.** The iPhone ran low on storage. Free up space,
share and delete old surveys from **Settings > Files**, and start again.
