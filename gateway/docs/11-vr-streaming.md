# Streaming SteamVR to the Quest

This page sets the house up for Steam Link, Valve's app on the Meta Quest 2, to
stream SteamVR from PC 1, PC 2 or the Steam Machine over Wi-Fi. Each setting
follows one of Valve's two FAQs, "Steam Link For Meta, HTC and PICO Headsets"
and "Remote Play Streaming Suggested Network Settings", fitted to this house
and to Australia's radio rules. No stream has run here yet ([gaps.md](gaps.md),
60).

The short answers:

- **The stream never reaches the Pi.** It runs on VLAN 1 from the computer's
  cable to the access point's radio, switched all the way, so no rule of the
  router's or the Pi's sees it. The Pi answers the headset's DNS and takes no
  part in the stream (§1).
- **The headset stays on the LAN.** Valve supports a headset on its computer's
  own network alone, and nothing here repeats discovery across a routed
  boundary. `make validate` notes a `QUEST_HOST` on the IoT network (§5).
- **The radio carries the load.** The headset joins the household SSID on
  5 GHz. One access point broadcasts it, on a fixed 80 MHz channel that needs
  no DFS, with client isolation off (§2).
- **The computers are wired**, at a gigabit on every link, with their own
  Wi-Fi off (§3).
- **Steam stays open.** AdGuard proves `steampowered.com` resolves for the
  household at every reload and smoke run, unless `ADGUARD_BLOCK` names `steam`
  or its group, `gaming` (docs/decisions.md, The household's blocked topics
  follow `.env`).

---

## 1. The path

```mermaid
flowchart LR
  QUEST["the Meta Quest 2<br/>${QUEST_HOST}"]
  RTR["TP-Link ER7206<br/>${ROUTER_IP}"] ---|"VLAN 1 alone"| WIFI["the main Wi-Fi router,<br/>bridged as an access point"]
  WIFI ---|"5 GHz, today"| QUEST
  RTR ---|"VLAN 1 untagged"| OSW

  subgraph OMADA["the Omada managed switch"]
    direction LR
    OSW["its uplink port"]
    OSW ---|"VLAN 1"| PC1["PC 1"]
    OSW ---|"VLAN 1"| PC2["PC 2"]
    OSW ---|"VLAN 1 alone"| GSW["the gaming switch,<br/>unmanaged"]
    GSW --- STEAM["the Steam Machine"]
    OSW -.-|"VLAN 1 untagged, VLAN 40 tagged,<br/>once it takes over"| EAP["the Omada EAP723"]
  end

  EAP -.-|"5 GHz, from then"| QUEST
  QUEST -.->|"DNS, never the stream"| PI["AdGuard, on the Pi"]
```

The computer sends the headset video and sound. The headset sends back its
position and its controllers' input. While the main Wi-Fi router is the access
point, the stream crosses the router's LAN ports. Once the EAP723 takes over
from a port on the Omada switch, where the work network's plan puts it
([docs/plans/work-vlan.md](../../docs/plans/work-vlan.md) §2.1), the stream
never leaves the switch. Either way it is switched within VLAN 1, so the
router's rules and the Pi's firewall never see it. Nothing on the Pi can speed
it up or slow it down.

## 2. The radio

Set these on whichever access point broadcasts the household SSID: the main
Wi-Fi router today, the EAP723 once it takes over
([10-work-devices.md](10-work-devices.md) §5). The EAP723's are set in the
Omada controller. The main Wi-Fi router names each in its own way, and its make
and model, which [06-segments.md](06-segments.md) §3.1 asks to be recorded, lead
to its manual.

| Setting | Value | Why |
|---|---|---|
| The headset's band | 5 GHz | Valve asks for 5 GHz. The Quest 2 has no 6 GHz radio, and nor has the EAP723 |
| Band Steering | `Prefer 5GHz/6GHz` on the household SSID, in its Advanced Settings under Network Config > WLAN | the headset then joins 5 GHz wherever both bands reach it |
| Channel | fixed at 36, or at 149 where the access point offers it, whichever the neighbours use less | neither needs DFS here, so no radar can move the radio mid-game (docs/decisions.md, Steam Link streams within the LAN) |
| Channel width | 80 MHz, so 36 to 48 or 149 to 161 | Valve asks for 80 or 160 MHz, and warns that 20 and 40 MHz may cause problems. Every 160 MHz channel allowed here needs DFS |
| WLAN Optimization | its schedule and Adaptive WLAN Optimization off, under Network Config > Network Settings > WLAN > WLAN Optimization | either would choose the channel, width and power again, undoing the two rows above |
| Client isolation | off on the household SSID | Valve supports no network with it on. The household SSID is the LAN either way ([06-segments.md](06-segments.md) §1) |
| The headset's SSID | the household's own, never a guest network | Valve supports the SSID of the LAN alone. There is no guest access here anyway (docs/decisions.md, No guest access) |
| Access points | one broadcasting the household SSID, with no mesh node or repeater | Valve supports neither mesh networks nor several access points with one SSID or channel. The day the EAP723's household SSID goes on, the main Wi-Fi router's radios go off |

To choose between 36 and 149, look at the neighbours' 5 GHz networks from
where the headset is used, with any Wi-Fi analyser on a phone. Prefer the block
with fewer and fainter networks, and 149 where they tie, as Valve prefers the
top of the band. Whether the EAP723 offers 149 in Australia is unproven. Its
channel list in the controller shows it.

If the headset still lands on 2.4 GHz, a second SSID on the EAP723, 5 GHz
alone and untagged on VLAN 1, leaves it no choice. It costs a second passphrase
into the LAN, rotated with the household's.

## 3. The wire

1. Keep each computer that streams on its cable: PC 1 and PC 2 on the Omada
   switch, the Steam Machine on the gaming switch
   ([05-router.md](05-router.md) §4).
2. Turn off each computer's own Wi-Fi, or forget the household SSID on it. A
   computer streaming over Wi-Fi spends the channel's airtime twice, once to
   the access point and again to the headset. Valve names that interference a
   main cause of a choppy stream.
3. Check that every link on the path runs at a gigabit, which Valve asks for at
   least. On Windows, `Get-NetAdapter | Format-Table Name, Status, LinkSpeed`
   in PowerShell shows `1 Gbps`. On the Steam Machine or any Linux host,
   `cat /sys/class/net/<interface>/speed` prints `1000`. The Omada controller
   shows each switch port's speed, the gaming switch's uplink and the access
   point's among them.
4. Leave the computers' switch ports, and the gaming switch's, out of Port
   Isolation. The work network's plan isolates the EAP723's port, and an
   isolated port reaches only ports that are not
   ([docs/plans/work-vlan.md](../../docs/plans/work-vlan.md) §2.1).

## 4. The computers

Steam Link streams from Windows 10 or 11, and from Linux under Valve's
experimental support, the Steam Machine's SteamOS included. Valve's floor is an
NVIDIA GTX 970 or an AMD RX 570, with a hardware video encoder. The AMD RX 6400
and RX 6500 XT have none.

On each computer:

1. Turn Remote Play on in Steam's settings.
2. Tick Prioritize Network Traffic, under Steam > Settings > Remote Play >
   Advanced Host Options.
3. Keep SteamVR current. Valve says versions before 2.16 may not work.
4. Leave Steam Link's settings in SteamVR on their automatic values. Where they
   were changed, keep its bandwidth on `Auto`, its Encoded Video Size at 1280 or
   less and SteamVR's Render Resolution at 175% or less.
5. Make SteamVR the system's OpenXR runtime, under OpenXR in SteamVR's
   settings, where another runtime, such as Meta's, holds it.
6. Turn off any VPN while streaming.
7. Set OBS, Discord or any other recorder to encode in software, or it takes
   the video encoder from Steam Link.

On Windows, also:

1. Set the network's profile to Private. Antivirus software can turn it back to
   Public unnoticed.
2. Let Steam and SteamVR through the firewall: UDP 27031 and 27036, TCP 27036
   and 27037, and UDP 10400 and 10405 for VR.
3. Keep NVIDIA's driver at 546.29 or newer.

On the Steam Machine, or any Linux host, Steam Link uses Vulkan Video. That
needs Mesa 25.2.2 or newer for AMD graphics, or NVIDIA's driver 575.64.05 or
newer, so keep SteamOS updated. A firewall, where one runs, opens the same
ports.

## 5. The headset

1. Reserve its address on the router, set `QUEST_HOST` to it and run
   `make reload` ([01-install.md](01-install.md), Post-install, step 1).
   AdGuard's rules for the headset and `make validate`'s check of its network
   then follow it.
2. Join the household SSID, and forget every other network on the headset.
3. Turn Battery Saver off, under Settings > System > Power > Battery Saver.
   Valve ties it to brightness faults in the stream.
4. Install Steam Link from Meta's store, and pair it with each computer. The
   store's downloads come through the names the update block keeps
   (docs/decisions.md, The Quest is refused Meta's shared CDN).
5. Keep the headset's system software at v74 or newer, which Steam Link
   requires. While `QUEST_HOST` is set, AdGuard refuses the headset its system
   updates. To let one through, empty `QUEST_HOST`, run `make reload` and
   update the headset, then set it again and reload.

The headset stays on the LAN. On the IoT network, the router refuses it every
computer here, and `make validate` notes a `QUEST_HOST` there.

## 6. Over USB instead

A USB-C cable from the headset to the computer streams with no radio at all.
Once Steam Link starts on a headset plugged into the computer, the headset
brings up a USB NCM network of its own, on Horizon OS 2.5 or newer. That
network is the cable's alone and never reaches the LAN.

On Linux, the Steam Machine included, Valve asks for the computer's end to be
set by hand while no USB icon shows in Steam Link: `10.86.13.38/29`, with the
headset at `10.86.13.37`. A Quest needs Horizon OS 2.7 or newer for that.

## 7. Prove it

1. On the headset, Steam Link lists each computer running Steam, by name.
2. Its Wi-Fi indicator shows no exclamation mark, which would mean 2.4 GHz.
3. The access point's client list shows the headset on the household SSID, at
   5 GHz, on the channel §2 set.
4. Every link on the path reads a gigabit (§3, step 3).
5. A game streamed for ten minutes neither stutters nor drops. A fault that
   comes and goes is the radio's ([failure-modes.md](failure-modes.md),
   Streaming to the Quest).

Record the run in [records.md](records.md). It closes gap 60.

## 8. Keeping it true

| What must hold | Where | Re-check after |
|---|---|---|
| §2's settings on the household SSID's access point | the Omada controller, or the main Wi-Fi router | a firmware update, a re-adoption, a restore of the controller or a new stutter |
| One access point broadcasting the household SSID | both access points | the EAP723's move |
| PC 1, PC 2 and the gaming switch at a gigabit, on ports outside Port Isolation | the Omada switch | recabling, and the work network's isolation |
| The headset's reservation and `QUEST_HOST` | the router and `.env` | a factory reset or a new headset |
