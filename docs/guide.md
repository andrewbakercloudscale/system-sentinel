# System Sentinel user guide

[Back to README](../README.md) · [Process guide](processes.md) · **[Online guide with screenshots](https://cloudscale.consulting/system-sentinel/)** (Help, Cmd ?, in the app)

- [The basics: what the percentages mean](#the-basics-what-the-percentages-mean)
- [The menu bar icon](#the-menu-bar-icon)
- [Checkup](#checkup)
- [Overview](#overview)
- [Insights](#insights)
- [Processes](#processes)
- [Trends](#trends)
- [Next Mac](#next-mac)
- [Memory](#memory)
- [Storage](#storage)
- [Network](#network)
- [Energy](#energy)
- [Optimise](#optimise)
- [Events](#events)
- [Rules](#rules)
- [Settings](#settings)
- [Updates](#updates)
- [Fleet metrics](#fleet-metrics)
- [Resource alarms](#resource-alarms)
- [Notifications](#notifications)
- [Killing processes](#killing-processes)
- [Explain with ChatGPT](#explain-with-chatgpt)
- [Open in window](#open-in-window)
- [Share with a friend](#share-with-a-friend)
- [Files and privacy](#files-and-privacy)
- [Getting help and reporting a problem](#getting-help-and-reporting-a-problem)
- [Reset settings](#reset-settings)
- [Uninstall](#uninstall)
- [Troubleshooting](#troubleshooting)

---

## The basics: what the percentages mean

Every CPU figure is a **share of the whole Mac**: 100% means every core is flat out. On a
10-core Mac, one process keeping one core busy shows as 10%. Activity Monitor counts per
core instead (that same process shows 100% there, and a busy one can reach 1000%), so its
numbers are the app's numbers times the core count. The Processes footer says how many cores
your Mac has.

**Network speeds** are in Mbit/s, the unit speed tests and internet plans use (8 Mbit/s is
1 MB/s). Disk speeds and sizes stay in bytes (MB/s, GB).

**Averages** cover the time System Sentinel was running. If it was quit or the Mac was asleep,
those hours count as unknown, not idle, so an evening with the Mac closed doesn't pull the
average down.

**Sampling.** System Sentinel reads the process table every 5 seconds with `ps`, the same
source Activity Monitor uses (**Settings, Refresh rates** can change this, from 2 seconds to
1 minute). System Sentinel and the commands it runs for its checks (`ps`,
`top`, `nettop`, `ping`) average well under 1% of the Mac.
Those commands count as System Sentinel in every list and chart, so they are never flagged.
**About, Details, Its own CPU** shows the figure for the last minute, and background checks
wait while it is over its budget.

---

## The menu bar icon

Click the icon to open the panel. Its colour is the Mac's health at a glance:

| Icon | Meaning |
|---|---|
| Green | All clear: under 40% of the Mac busy over the last minute. |
| Amber | Busy (40 to 70%), or something worth a look. |
| Red | Over 70%, a process was flagged, or a serious problem. |
| A symbol in the chip | The worst risk right now: red before amber, then CPU, GPU, memory, disk, heat and battery. When all is well it matches the figure beside it: a bolt for power draw, a battery for battery, the chip otherwise. |
| A flashing red plug | The battery is about to run out. |
| A blue dot | An update is ready. Open About to install it. |

**⌃⌥⌘S** (Control-Option-Command-S) opens System Sentinel's window from any app. Use it
when the icon is out of sight: on a MacBook with a full menu bar, macOS hides icons behind
the notch without saying so.

**Settings, Menu bar and header** can add a readout beside the icon: the Mac's CPU load, the
power draw in watts, or the battery charge (with time left when unplugged).

Top right of the panel, **CPU 22%** is the whole Mac's CPU load right now (100% means every
core busy), **GPU 9%** is how busy the graphics chip is, and **Power** is the draw in watts.
Each dot turns from green to amber to red as the load rises, and clicking one opens the tab
that explains it. **Settings, Menu bar and header, Panel header shows** picks which figures
appear: CPU, GPU, Power, Memory and Temperature (CPU, GPU and Power by default).

Beside them, the status chip reads **All clear** or names what is wrong (**Memory under
pressure** or **Memory pressure critical**, CPU,
GPU, disk low, heat, battery). The menu bar icon takes the same colour, green, amber or red,
and the symbol of the worst problem. The GPU counts once the graphics chip averages 60%
over a minute (amber) or 90% (red), which a local AI model can do while the CPU sits idle. Click it to open the tab about the first problem: memory pressure
opens Memory, disk opens Storage, battery opens Energy.

---

## Checkup

![Checkup tab](images/checkup-light.png)

The first tab, and the one the app opens on the first time. After that it reopens on the
tab you were last on.

- **What's wrong?** at the top. **Found on its own** lists what System Sentinel noticed
  without being asked: the Mac running hot, the processor or memory short, the battery
  draining fast, the disk nearly full, an app keeping the Mac awake, an app that keeps
  crashing, and the insights below. Each has **View it**, which opens the details under it, **Fix it** when there is a one-click fix: a menu when there is more than one, such as restarting or quitting each of the apps holding the most memory (each asks first), and **Ignore** (or **Snooze a day**). **Worth knowing**
  holds findings that are not problems.
- **Or say what feels wrong:** twelve symptoms (Slow or hot, Battery drains, Disk full, Wi-Fi
  or internet, Won't sleep, Mic or camera, App crashes or won't open, Bluetooth, Display or
  dock, Video goes black, iCloud stuck, Restarted by itself). A dot means something was found there. Picking
  one opens a panel with what was found and the fixes.
- **Ignore** a finding about a particular app that is on purpose: it stays ignored until you
  click **Show again**. A passing state such as running hot has **Snooze a day** instead.
- **Pause alerts:** the bell at the top right pauses alert notifications for 1 hour, 4 hours
  or until tomorrow morning, for a meeting or a presentation. Monitoring carries on, and a
  low battery still warns. While paused it shows the time they come back.
- **The checks**, performance first and security last: System, Apps, Network, Backup,
  Security, each with fix buttons. Buttons with a lock ask for your admin password. They run
  10 seconds after launch and then every 6 hours; **Check again** runs them now.
- **Quick fixes:** the everyday restarts (sound, Bluetooth, Wi-Fi, Finder, Dock, iCloud
  sync and more), each saying when you would need it.

---

## Overview

![Overview tab](images/overview-light.png)

Overview has three pages, picked at the top: **Now** (below), **[Trends](#trends)** and
**[Next Mac](#next-mac)**.

The answer to "is my Mac busy, and why?" in one screen:

- **Health Score** (at the top of Overview only): three rings, Memory, CPU and
  Graphics, each a score out of 100 (80 and up **OK**, 50 to 79 **Strained**, under 50
  **Poor**). The toggle picks the time: **Now** (the default), **24 h**, **7 days** or
  **30 days**. Click a ring for what it means, what used the most in that time, and a button
  to that tab. A long stretch of swap or pressure, or one app jumping by many GB, pulls the
  score down even if the rest of the time was fine.

- **Experience score.** One number out of 100 for how the Mac has felt over the last 2
  minutes, and a score each for Memory, Processor, Network and Storage. 85 and up is good, 70
  to 84 fair, under 70 struggling. Point at a tile to see what it counts. It is scored the
  same way as the fleet console scores fleet reports, and is shown whether or not fleet
  metrics are on.

- **CPU panel.** A dial with the whole Mac's load, how many cores are busy, a thermal chip
  (Cool, Warm, Hot, throttling, or Overheating) and the watts the CPU is drawing. When the
  Mac is hot, macOS slows the CPU down, so the same work takes more of it. From 30% load it
  also names the two apps doing most of it, in their chart colours, with their share of the
  Mac ("claude 14%").
- **GPU panel.** The same for the graphics chip: a dial, its name and core count, its watts
  and the two apps using it most (5% or more each). Local AI models, video and games load the
  GPU rather than the CPU, so a quiet CPU dial can sit beside a full GPU one.
- **Power line.** Always shown on a Mac with a battery: **Charging** (green, what the charger
  delivers), **Using** (red, the whole Mac), and **Battery** (green and + while charging, red
  and − while draining). Then **No power**: on battery, how long until it runs out, to the
  nearest hour ("No power: 5 hrs", minutes under an hour; hover for the exact time and clock):
  green with more than 4 hours left, amber under 90 minutes, red under 30. While charging it
  shows **Full** instead, in blue ("Full: 4h 8m, 18:40"). Plugged in and barely charging, it
  shows **If unplugged**: how long the charge would last at the Mac's average use over the last
  hour. When the charge went down over the last hour even on the charger (it is too small for
  the load), it shows **No power** instead. Both are worked out every 10 minutes, and at once
  when you plug in or unplug, so a busy or quiet minute does not make them jump. Battery
  (red and −) is the reading right now.
- **1 min / 15 min / 1 hour** on each panel. Use averaged over each period. A high 1 minute
  figure with a low 1 hour figure is a spike; all three high means it has been busy for a while.
- **Right now.** A donut of the five apps using the most CPU at this moment, plus
  everything else. The number in the middle is how busy the whole Mac is.
- **Last hour, by app.** A stacked chart of the top apps over the last hour, as a share of
  the whole Mac. Colours stay with each app across every chart in the app, so Chrome is
  always the same colour.
- **Click either chart** to open a larger, live version in its own window. The larger
  Right now chart lists more apps; the larger Last hour chart shows the
  values at any moment when you hover over it.
- **Cores.** The load on each core over the last 5 seconds. On Apple silicon the
  efficiency cores (E) come first and the performance cores (P) after. macOS runs
  background work on E cores; busy P cores mean heavy foreground work, and that is where
  most of the power goes.
- **Memory.** Memory pressure as macOS judges it (Normal, Under pressure or Critical), memory
  used, compressed and swapped to disk. Pressure matters, not how full memory looks.
- **Graphics (GPU).** How busy the graphics chip is now and on average over the last hour,
  a chart of that hour, the graphics memory in use, and the apps using the chip right now
  with each one's share. Games, video export, 3D and AI models use it most. On Apple silicon
  graphics memory is part of the Mac's memory, not separate.
  **power now** is the watts the graphics chip draws (point at it for the hour's average and
  its share of the whole Mac's draw). **Save power** lists what would cut it right now, with
  buttons: optimise the screen, close a browser tab that is drawing, unload a local AI model
  (or use a smaller, 4-bit one), quit an app using the chip in the background, or turn on
  Low Power Mode on battery, which lowers the graphics clock.
- **Top 10 graphics users.** Over 24 hours or 7 days (and 14, 28 or 90 when Settings, History keeps that long): each app's GPU time (time with the whole
  graphics chip flat out), its average and its peak share of the chip. Kept from version
  0.8.64.
- **Things to look at.** When Checkup has found something, a line at the top of the
  Overview says how many and names the first. Click it to go to Checkup.

---

## Insights

Insights are short findings worked out from what System Sentinel has seen. They are listed
on Checkup: the ones worth acting on under **Found on its own**, the rest under **Worth
knowing**. The most urgent ones come first. Each has a coloured edge: red is urgent, amber is worth a look, blue is
for your information and green means all is well.

Click **More** on an insight to open it:

- **What is happening:** the longer explanation.
- **The processes involved:** each one with its CPU, what it is, and **started by**: the
  app that launched it. That is how you find which app keeps taking screenshots, for
  example. Each process has its own Explain, bring-to-front and Kill buttons.
- **What to do:** numbered steps.
- **Explain and how to fix it:** copies the whole insight as a prompt and opens ChatGPT
  (see [Explain with ChatGPT](#explain-with-chatgpt)).

Many insights also carry **fix buttons**, visible without opening them. Red ones act:
**Quit** (the app quits normally and can save), **Stop** (kills the processes; stopping
several asks first, except `caffeinate`), **Turn on Low Power Mode** (asks for your
password). Blue ones open the right page of System Settings.

A minute after you quit or kill something, a banner says what it changed, for example
"power 14.0 W → 6.0 W, CPU 30% of the Mac → 8.0% of the Mac, about 4h 0m more battery". The
Events tab keeps the recent results.

### Insights you may see

| Insight | When it appears | What it tells you |
|---|---|---|
| **Overheating / hot / running warm** | macOS reports a raised thermal state | macOS is slowing the CPU to cool down. Close the heaviest apps and give the Mac airflow. |
| **Low Power Mode is on** | Low Power Mode is enabled | The CPU runs slower, so everything reads higher. |
| **The Mac is N% busy** | 70% or more of the whole Mac is busy | The Mac is close to flat out. |
| **Busier than usual** | Load is at least twice the last hour's average | Something new has started. |
| **All quiet** | Under 10% of the Mac is in use | Nothing needs attention. |
| **X has averaged N% for 15 minutes** | A process has stayed at 50% or more for the last 15 minutes | Sustained use, not a spike: a candidate for a rule. |
| **X (N%): what it is** | A macOS service you may not recognise is at 20% or more | What it does and whether to wait or act. See the [process guide](processes.md). |
| **Screen capture is costing N% of the Mac** | WindowServer plus the capture services use 10% of the Mac or more (under that it is an info row ending "fine", not in Checkup) | Every screenshot, recording, screen share or AI agent screenshot makes WindowServer draw a full frame. The capture services are listed one by one, with how to stop each. |
| **WindowServer is at N%** | WindowServer is busy with no capture running | Usually displays: scaled resolutions, 120 Hz, many windows, transparency. |
| **N copies of X use N% together** | Three or more processes of one app add up to 15% or more | Easy to miss in a list, such as Chrome tabs or idle terminal sessions. |
| **X used N% of all CPU time today** | After 30 minutes of recording | The day's heaviest app. |
| **macOS itself vs your apps** | After 30 minutes of recording | How much CPU went to background system work compared with apps you run. |
| **Busiest hour** | After an hour of recording | When in the day the Mac worked hardest. |
| **X was flagged N times this week** | An app was flagged three or more times in 7 days | Set a rule instead of dismissing the alert again. |
| **X costs about N minutes of battery an hour** | On battery, one app is 20% or more of all energy use | Its share of the power draw, and how much longer the battery would last without it. |
| **N% left: Low Power Mode would stretch it** | On battery at 30% or less, Low Power Mode off | How to turn it on. |
| **Time Machine / Spotlight / Photos analysis running on battery** | A deferrable macOS job is at 20% or more on battery | Plug in and it finishes sooner at no battery cost. |
| **N things are keeping your Mac awake** | Something has held a sleep assertion for over an hour | Who is holding it (for `caffeinate`, the tool it works for) and a Kill button for each. |
| **X wakes the CPU N times a second** | An app causes 150 or more idle wakeups a second | Constant wakeups cost battery even at low CPU. |
| **macOS says: Check Battery** / **Battery holds N%** | macOS reports a battery condition, or capacity is under 80% | What it means and what to do. |
| **The Mac is N times busier than usual this hour** | The last hour is at least twice the 7 day hourly average | Something unusual is running. |
| **Memory is tight: N GB in swap** | macOS reports memory pressure | The apps holding the most memory, and a Quit button for the largest. |
| **X is working N times harder than usual** (or **is busy, and it is normally idle**) | An app has averaged 30% or more for 15 minutes, at least 4 times its own hourly average over the last week | Measured against the app's own history, so a normally light app working hard stands out below the alert threshold. |
| **X is using the graphics chip in the background** (or **is using N% of the graphics chip**) | An app has averaged 25% of the graphics chip or more for 5 minutes while another app is in front, or 60% while it is in front | Says what to do for the kind of app: find the tab in a browser, stop a local AI model, lower a game's settings. Quit, and Low Power Mode on battery. When the screen itself is the cost (WindowServer), it offers Optimise screen and Displays settings instead. |
| **Lost N% an hour while asleep** / **Woke N times while asleep** | Sleeping on battery lost 1.5% an hour or more, or 40 or more dark wakes in 24 hours | What wakes it and how to stop it. |
| **Plugged in at 100% N% of the time** | Over the last week, 10 or more hours on the charger, mostly full | Sitting full wears the battery; set a charge limit. |
| **X survived a kill** | A kill failed in the last 24 hours | The process ignored the polite stop signal; only a force kill would stop it. |

### Example: WindowServer and screen capture

WindowServer draws everything on your displays. Normally it redraws only what changed,
which is cheap. A screen capture makes it produce a whole new frame at full Retina
resolution every time, even when nothing moved. Something that captures several times a
second keeps WindowServer busy all the time:

- **SkyComputerUseService, Codex Computer Use:** AI agents that screenshot your screen so
  the AI can see it. They can keep capturing while idle; a few percent of the Mac is normal.
  Quit ChatGPT with Cmd-Q (closing the window is not enough) to stop it. Settings, **Stop
  ChatGPT's screen helper when idle** (off by default; turn it on there) stops it after 15 minutes without ChatGPT
  in front; ChatGPT starts it again when you use it.
- **replayd:** macOS screen recording. Busy while any app records, streams or shares the screen.
- **screencapture:** the screenshot command. If it keeps coming back, check **started by**
  to see which app runs it in a loop.
- **screencaptureui:** the screenshot toolbar and recording overlay (Cmd-Shift-5).

To fix it: stop the agent, recording or screen share. Then review **System Settings >
Privacy & Security > Screen & System Audio Recording** and switch off apps that shouldn't
be capturing.

---

## Processes

![Processes tab](images/processes-light.png)

The 30 busiest processes, refreshed every 5 seconds.

- **Why is it slow? (last 5 minutes)** sits above the list when no filter is typed. It
  groups the busiest processes into families (all the `python3` running one script, every
  Chrome helper) and shows each family's share. Each family has a red **Kill** menu; see
  [Kill many at once](#kill-many-at-once).
- **Filter.** Type 2 letters or more to list every process whose name, script, path or full
  command line contains them (`python`, `sg_console`, a folder name). Each row then gets a tick
  box: tick the ones to kill, or **Select all** and untick the ones to keep, then **Kill
  selected**. Ticked rows turn red. **✕** or Esc clears the filter.
- **Copies are grouped.** While filtering, several copies of one script (15
  `linkedin_relay.mcp_server`, say) show as one row with **× 15**, their total CPU and
  memory, folder and parent. Its tick box ticks them all (a dash means some are ticked);
  click the row to list each copy.
- **Scripts are named.** A Python, Node, Ruby, Perl or shell process shows the script it runs
  ("exitrisk serve", "linkedin_relay.mcp_server") with the interpreter beside its pid, and
  the folder it was started in and what started it on a third line. Point at the name for the
  full command line.
  **Sort** with the **Sort** menu, or click a column title: **Process**
  (name, A to Z), **CPU** (now), the average (click again to switch between 15 minutes,
  1 hour and 6 hours), **memory** or **GPU**. Sorting by an average ranks every process,
  including ones idle right now.
- **pid and uptime:** "up 13d 0h" means the process has been running for 13 days. A busy
  process with a long uptime is a classic stuck process.
- **What it is waiting on**, after the uptime, for a process doing something: **Busy on
  CPU**, **Waiting on disk** (heavy reads or writes, or stuck in the kernel on disk),
  **Waiting on memory** (stuck paging while memory is tight) or **Waiting on network**.
  Nothing is shown for an idle process.
- **Badges** are small icons beside the name; point at one to read it: a lock (runs as
  root, needs your password to kill), a flame (over your threshold, and for how long), a
  warning (flagged), a tortoise (background priority), and its rule if it has one. A
  flagged process, or one over your threshold (flame), gets the whole row in red.
- **15 min trend:** a sparkline of its CPU.
- **CPU / 15 min / memory / GPU:** the CPU now with a heat bar, the 15 minute average,
  memory used, and its share of the graphics chip over the last 5 seconds ("–" for none).
- **⋯ Actions** holds everything you can do to it. It shows a wand instead when there is a
  specific fix for that process.
  - **What is this?** opens a window with its averages, a 1 hour chart and its full path.
    If the [process guide](processes.md) knows it, it also says what it is and gives a
    verdict: *Normal: it settles on its own*, *Safe to stop*, *Do not kill* or *Something
    you started*.
  - **Where did it come from?** opens a window with how it started, the chain of processes
    that started it, its full command line and its network connections.
  - **Explain with ChatGPT.**
  - **Optimise…** lowers its priority, restarts it, or applies a fix for that process.
    For WindowServer, **Optimise the screen…** opens settings that make it draw less.
  - **Kill**, **Force kill (kill -9)…**, or **sudo kill…** for a core macOS process; see
    [Killing processes](#killing-processes). While a kill runs a spinner replaces the
    menu, and a banner over the page then says whether it worked.
  - **More** has the right-click items below.
- **restarted** means the process was killed a moment ago and launched again under this pid.

**Right-click** a row for more:

- **Rule:** Alert me (default), Auto-kill, Auto-kill on battery, Auto-kill when battery under
  30%, Ignore during work hours (9:00–17:00), Ignore overnight (22:00–07:00), Ignore for 1
  hour, Always ignore. See [Rules](#rules).
- **For apps:** Bring to front, Quit gracefully (asks the app to quit, so it can save your work).
- Reveal in Finder, Copy pid, Force kill (kill -9)…, Copy sudo kill command, Open Activity
  Monitor.

Chrome runs each site in its own process, shown as **Chrome tab (renderer N)**. Chrome
doesn't reveal which tab a renderer serves; use Chrome's own Task Manager (Window > Task
Manager) to match them up.

**Top 10 CPU users**, below the list, ranks apps over 24 hours, 7 days, or longer when Settings, History keeps it: CPU time (time on
one core flat out), the average share of the whole Mac over the time recorded, and the peak.

---

## Trends

![Trends page](images/trends-light.png)

The second page of Overview. What used the CPU over time, kept across restarts.

- **30 min / 3 hours / 6 hours / 24 hours / 7 days**, and **14 days / 28 days / 90 days**
  when Settings, History keeps that long. Bars of 1 minute, 5 minutes, 10 minutes, 1 hour and
  6 hours, then 12, 24 and 72 hours. Up to 6 hours comes from a one-minute record, longer from
  the hourly one.
- **Group by app.** On: helpers count towards their app, so all Chrome tabs count as
  Chrome. Off: each executable on its own line.
- **Tiles:** how long was recorded, total CPU time used, the average load and the top app.
- **CPU by hour:** stacked bars as a share of the whole Mac. The top six apps have their
  own colours and the rest are grey. Hours with no recording are left blank.
  **Hide everything else** drops the grey bars, so the named apps fill the chart.
- **Heaviest users:** share of all CPU time (the bar), the average over the recorded time,
  the peak hour and when it was, and total CPU time. Hover a row to see what the process is.

**CPU time** is core-time: one core busy for one minute is one minute of CPU time, so an
app can use more CPU time than the time that passed.

---

## Next Mac

The third page of Overview. It reads what this Mac has done over the kept history (up to 30
days) and suggests the MacBook that suits it, in two versions:

- **Recommended:** the least that fits this workload, from the MacBook Neo through the Air to
  the MacBook Pro with the M5 Pro chip. The Neo is offered for light work: under 3 cores busy
  in a busy hour, little graphics, up to 512 GB of files, a 13 or 14-inch screen, and room in
  its 8 GB (busy minutes under 6.5 GB, or an 8 GB Mac that rarely ran low). Its 8 GB can never
  be upgraded, so the advice says so and the Air is the Gold Plated step.
- **Gold Plated:** room to grow for four or five years: a step up in chip and memory, and four
  years of disk growth. The Max chip only for work that uses it.

**This Mac's workload** shows whether the processor, memory, disk and graphics chip are
enough today, and the **user type** the apps suggest (Software, Data, AI, DevOps and Cloud or
Cyber Security Engineer, Video Creator, Designer, Music Producer, 3D and Games, Meetings and
Chat, Office or Browser User), with each one's share of the work. Memory counts as short only
when macOS reported memory pressure, not because RAM is full: a Mac that fills its memory
but rarely runs low stays at the same size. **Screen size** keeps this Mac's size or picks 13
or 14-inch, or 15 or 16-inch. Prices are Apple's US list prices before tax; memory and SSD
cannot be added to a MacBook later.

---

## Memory

Memory pressure is what matters, not how full memory looks: macOS fills spare memory with
caches on purpose. The tab shows:

- **Memory:** pressure (Normal, Under pressure or Critical), used, compressed and swap.
- **Memory and swap over time:** 1 hour, 6 hours, 24 hours or 7 days, and 14, 28 or 90 days
  when Settings, History keeps that long.
- **Memory by app:** each app's whole footprint, helpers included, with Quit and a **Rule**
  menu to quit it by itself over 2, 4, 8 or 16 GB (see [Rules](#rules)).
  **What is running?** opens an app with several processes by what they actually run, such
  as the scripts and servers behind "Python" or "node", each with the folder it started in,
  its memory and its own Stop, so you can stop one without quitting the rest. Each has a
  **?** (what it is), **Which tabs?** for Chrome's helpers, and **Disable…** for a background
  job that starts at login (asks first; `launchctl enable` turns it back on). A Chrome that
  another program started for itself, such as an AI agent's browser, is marked as such:
  quitting that program closes it.
- **Chrome tabs** (when Chrome holds 1 GB or more, and under **Which Chrome tabs?** on the
  Memory ring): **Find the heavy tabs** reads every Chrome running, yours and any another app
  started (each its own section). For each it reads Chrome's own Task Manager (macOS asks
  once to allow Accessibility; the window is minimised the moment it opens, then closed) and
  its tab strip, and lists:
  - each tab and add-on by memory, 1 GB or more in red, with **Show**, **Sleep**, **Close…**
    and, for add-ons, **Turn off…**;
  - tabs that are open but **Asleep** (no memory until clicked) or **Crashed**;
  - page processes Chrome's Task Manager did not name (it sometimes shows them only as
    "Renderer"), with how much they hold together, so the total is never hidden.

  **Without Accessibility** (declined, or blocked on a work Mac) it still lists your tabs by
  name (macOS asks once to let it talk to Chrome) and Chrome's page processes by size, but
  cannot say which is which. **Open Accessibility settings** goes straight to the switch;
  IT can turn it on for everyone with the ready-made profile
  `docs/SystemSentinel-Privacy-with-Accessibility.mobileconfig`.

  **Sleep** opens Chrome's Discards page, where **Urgent discard** on that tab's row frees its
  memory and keeps it in the tab strip; Chrome lets no other app do this itself. **Close…**
  asks first and keeps the tab's address under **Closed here**, with **Reopen** and
  **Forget**. The card also says whether Chrome's Memory Saver is on and how hard it works,
  why some tabs never go "Inactive" (sound or video playing, camera, microphone, a
  half-filled form, or the "Always keep these sites active" list), with **Change in
  Chrome…**, and checks Chrome is genuine (signed by Google, every helper inside it).
- **Free up memory:** what would free the most, with buttons. For the app holding the most
  swap there is also **Restart**: it quits the app the normal way (as ⌘Q would), opens it
  again and says how much swap came back. macOS has no way to flush swap, so this is the only
  way to free it without restarting the Mac. The same button is on the "holds the most swap"
  insight. Each action shows its size beside its title, big, so you see it before the words.
- **iOS simulators** count as one group, though each is hundreds of small processes.
  **Shut down the simulators** asks first, then shuts every booted one down; **What is
  running?** lists each simulator with its total and its own **Shut Down**.
- **AI helpers (MCP servers)** such as `chrome-devtools-mcp` are explained: an AI coding tool
  starts one per open session, quitting Chrome leaves them running, and quitting them is safe.
- **Where the memory is:** a bar of app memory, wired, compressed, cached files and free.
- **How Mac memory works:** compression, swap and why free memory is wasted memory.
- **Top 10 memory users:** over 24 hours, 7 days, or longer when Settings, History keeps it, each app's average and peak memory, and
  the average and peak of the part out of RAM (**Swap avg**, **Swap peak**). macOS does not
  split compressed memory from swap per app, so these count both. The history keeps the five
  largest apps at each reading, so averages are over the readings an app was among them.

---

## Storage

How full the disk is, what is growing and what you can safely delete.

- **The header:** free space, what macOS frees by itself when needed (purgeable), growth a
  day over the last week, and when the disk would be full at that pace. Green says **Plenty
  of space**, or **Enough space today, but filling up** when it would be full within 60 days.
- **Disk use over time** (24 hours, 7, 30 or 90 days) and **What grew** (24 hours, 7 or 30
  days): the folders that grew.
- **Space freed:** every time space was given back, on the chart and in a list. A green dashed
  line is the automatic clean-up (on its schedule or when free space was low). A blue solid
  line is something you did: Empty Trash, a quick cleanup, clearing app caches, moving files
  to another drive, or Run now. The totals show how much was freed automatically and by you.
  Moving files to the Trash counts only once the Trash is emptied.
- **Quick cleanups:** the Trash, Downloads, caches, old simulators and installers, each with
  its size and a button. Things go to the Trash where they can, so you can put them back.
  If **Empty Trash** fails it says why. When macOS refuses it control of Finder and it has
  Full Disk Access, it empties the Trash itself.
- **Disc images** (.iso, .img) are kept apart from app installers. They are offered to move
  to a drive, and are never bulk-trashed or auto-cleaned.
- **Automatic clean-up:** off until you tick what it may move (temporary files, old logs,
  developer caches, caches of closed apps, browser caches, old downloads, installers of
  installed apps, old `node_modules`). It runs daily, weekly (the default) or monthly, and at
  once when free space drops under a level you pick. Files only go to the Trash. The card says
  when it last ran and how much it cleared, and when it runs next (for example "Next run Fri
  18 Dec at 23:33 (in 6 hours), weekly"); it runs while System Sentinel is open. **Run now**
  (green) runs it at once, **History** lists every run, and **Change** or **Review choices**
  opens the setup; the same is in Settings.
- **App caches:** each app's cache and its size, with a button to clear it. Caches of open
  apps are skipped; **Quit and clear** closes the app, clears it and opens it again.
- **Downloads:** everything in Downloads with its size; tick items and **Move to Trash**.
- **Where the space is**, **Largest files**, **Packages you can delete**, **Videos**,
  **Photo folders to archive** and **Known folders** (Xcode, Docker, npm, Cargo and others).

Without **Full Disk Access** macOS hides Desktop, Documents, Downloads, the Trash, Mail,
Messages and other apps' data, so those are left out. Grant it once in System Settings,
Privacy & Security, Full Disk Access to measure everything and stop macOS asking about each
folder.

macOS applies the switch only when System Sentinel starts again, so after Open settings the
banner offers **Reopen** (it asks first). Still blocked after reopening? The switch belongs to an
older copy (signed differently): macOS keeps that entry, shows it on and greys the app out under
+, but does not apply it. Select System Sentinel in the list, click −, add it again with +,
switch it on and Reopen. Deleting an app never removes its entry; − does. On managed Macs the
privacy profile grants it by Developer ID and avoids all of this. Right-click **Help** >
**Save privacy profile for IT (MDM)** (or **Profile for IT** in the diagnose window) saves one made
from the running copy's own signature, ready to upload to Intune, Jamf or Kandji; `scripts/make-pppc.sh`
writes the same file. Ready-made ones for the published app are in `docs/`:
`SystemSentinel-Privacy.mobileconfig`, and `SystemSentinel-Privacy-with-Accessibility.mobileconfig`
for the Chrome tabs card.

Still stuck? While the banner shows Full Disk Access missing, **Diagnose Permission Issue** opens
a report: the running copy and its signature, every other copy on the Mac, what each protected
place answered, any MDM privacy profile lines that name the app (with the signing requirement
they expect: one made for a copy signed by someone else is ignored), macOS's privacy log for the app, and each launch and reopen (from
`permissions.log` in Application Support). **Copy all** or **Save to Desktop** to send it.

---

## Network

Is the connection healthy, and which app is using it.

- **The header:** **Connection is healthy**, **Working, N things to check**, or
  **Connection problem**, with Wi-Fi signal and band, any VPN or zero trust client (Zscaler,
  Netskope, GlobalProtect and others) and the speed now. **Network issues** below it lists
  each problem found, with what to do.
- **Network health report:** under the header, **Run All Tests** asks how long
  (1, 2, 5, 10, 15 or 30 minutes; 5 by default), then **Start tests** runs a network check
  (Diagnose my network) and, on Wi-Fi, a Wi-Fi test together. **Stop** (red, with the time
  run) ends both early. Running the tests saves nothing: when both finish, look through the
  results, then **Export to PDF** (green, beside it) asks where to save the PDF; **Share…** and
  **Show in Finder** then appear beside **Saved**. Export to PDF also works after a Diagnose my
  network check run on its own. Clicked while a check or Wi-Fi test is already running, Run
  All Tests says to wait for it. What the PDF holds is under
  [The network PDF](#the-network-pdf).
- **Speed, last hour**, **Connection** (interface, router, address, DNS, VPN or proxy) and
  **Quality:** delay, loss and jitter to the router and the internet, tested every 3 minutes,
  resent packets and the largest packet that fits (MTU), inside a tunnel too. Where pings
  are blocked (zero trust networks often drop them), it times TCP connections to port 443
  instead: 1.1.1.1, then 8.8.8.8, then one of Apple's addresses. Every 30 minutes it runs the
  do-not-split ping sweep you would run by hand (`ping -D -s size host`) to 1.1.1.1, 8.8.8.8
  and 9.9.9.9, and the packet size finding shows every size tried, whether the router sends
  "too big" messages back (path MTU discovery), whether a 1600-byte packet still arrives
  split, and the TCP segment size real servers agree (www.apple.com, 1.1.1.1,
  www.netflix.com), which shows whether the router clamps MSS to fit a PPPoE or VPN line.
  When name lookups fail or are slow, it asks each DNS server directly and says which one,
  who runs it (router, VPN, Cloudflare, the provider), or that the delay is on the Mac itself.
  The **Name lookups are slow** finding then shows three tables: **Where name lookups go**
  (everything else, and each work domain the VPN answers, with its servers and who runs
  them), **Names looked up just now** (everyday names such as login.microsoftonline.com and
  teams.microsoft.com, and each work domain, timed through macOS and asked of each server
  directly, slow ones marked !) and the **slow lookups in the last day**. The finding names the
  slowest names and any DNS server that was slow for most of them.
- **DNS doctor** (every 10 minutes): each DNS server the Mac uses, asked directly; whether
  names resolve and how fast; whether a name that cannot exist still gets an answer (a
  provider or network rewriting failed lookups); a sign-in page in the way (hotel and airport
  Wi-Fi); and the **Work name to check** from Settings, which only resolves on the office
  network or VPN. When lookups fail, the **DNS failed** finding lists them in a table: when,
  result, cause and what each server said. A lookup that failed while the network was down is
  counted apart and not blamed on DNS. **Map a name…** opens the [DNS map](#dns-map).
- **Wi-Fi test: strength and consistency:** a **Live now** graph of the signal and the router
  delay over the last 5 minutes is always shown while the card is on screen; it is not recorded.
  To record the Wi-Fi into the report, pick 1, 2, 5 or 15 minutes (5 by default) and **Start test** on the
  right, or use **Run All Tests**. Once a second it reads the signal, noise and link speed and pings the router (the
  Wi-Fi alone, not the internet line); then it scans the networks around. You get **No
  problem** or **Problem**, graphs of the signal and the router delay on green, amber and red
  bands with the limits marked and each reading coloured by its band (drops and lost pings as
  red lines), a table of strength, noise margin, steadiness, link speed, drops, roaming,
  delay, jitter and loss, the nearby networks by channel, and what to do. **Copy report**
  copies it as text.
- **Route test (mtr):** to 1.1.1.1, 8.8.8.8, google.com, cloudflare.com, apple.com or a name
  you type,
  for 1, 2, 5 or 15 minutes or an hour (5 by default): loss, delay and jitter at every hop, who owns each hop's
  network, a chart of when it happened and a report to send your provider.
- **Speed test:** macOS's own `networkQuality`, about 20 seconds, against Apple's servers.
  Runs only when you click **Run**. It warns first on a phone hotspot or metered connection.
- **HTTPS inspection** (every 30 minutes): whether a company proxy is re-signing secure
  connections, and the lines that make developer tools (git, npm, pip, curl) trust its
  certificate.
- **Top talkers**, **Where the data goes** and **Connections that failed** over the last
  hour, by app. A tunnel such as Zscaler carries every other app's traffic, so it is shown
  with a "carries all traffic" pill instead of being blamed for it.

### Diagnose my network

For a problem that comes and goes: it watches every connection closely while you make the
problem happen.

- Pick **Light** or **Full (packet capture)** and how long (1, 2, 5, 10, 15 or 30 minutes),
  then **Start check** and reproduce the problem. **Stop check** (red, with the time run)
  ends it early.
  - **Light** works for anyone and needs no admin password: it reads the system's counters
    for each connection.
  - **Full** adds a packet capture of headers only (no content): resets, connection attempts,
    zero windows, ICMP errors and DNS, each tagged with its app. It needs a small capture
    helper that an admin allows once: **Set up packet capture…**, then allow it in System
    Settings, General, Login Items. IT can install it, or turn it off, with the
    configuration profile. **Remove helper** takes it away again.
- Live graphs fill in as it runs: connections open, new, short-lived, cut off (resets), no
  answer, data in and out, resent, duplicate or out of order, zero window, round trip and
  fragmentation (IP fragments received, lost before they could be rebuilt, split by this
  Mac, and packets too big to send unsplit: the signs of a packet size (MTU) problem, often a
  VPN or tunnel).
- At the end it looks up the name and network owner of every address in trouble, and runs a
  route test to the worst three.
- **Click any graph** for the connections behind it: the app, the figure, the server and
  who owns its network, ports, state, when it opened, data in and out and round trip.
  Click a column heading to sort; **Most relevant first** puts it back. **Copy table**
  copies it for a spreadsheet or ticket; **Close** (or Esc) shuts it.
- **Sending it to someone:** when the check finishes, **Share…** makes a PDF and opens the
  share menu (Mail, Messages, AirDrop, Teams and others); **Export PDF…** saves the PDF
  where you choose. **Copy report** copies the text; **Show files** opens the check's folder
  (in `~/Library/Application Support/SystemSentinel/Network reports/`) with `report.txt`,
  `summary.json`, the PDF and, for a Full check, `capture.pcapng` (opens in Wireshark).
- With fleet metrics set up, the finished check (report, summary and any capture) also goes
  to IT support automatically. It does not when your organisation sends reports anonymously,
  or has turned this off.

### Traffic map

**Traffic map, last hour** (and **Who this Mac talked to** in a finished check) shows every
public address this Mac's apps connected to, on a world map: a filled circle per country,
bigger for more data, and a dashed ring where connection attempts got no answer. The colours:
**green** normal traffic, **gold** a watched country, **purple** a Tor relay, **red** an
address on a public threat list. **Worth a look** lists each flagged address with why.

Below it, **Countries** and **Networks (AS numbers)**: the share of data as a bar, the data
moved and the number of addresses. Click a row to see its addresses: name, address, data,
which apps, ports and connections. Everything is checked on this Mac against lists it
downloads (abuse.ch Feodo Tracker, Spamhaus DROP, Emerging Threats, the Tor relay list); no
address is sent anywhere. A match is a lead, not proof.

![Traffic map with countries and networks](images/traffic-map-light.png)

### DNS map

**Map a name…** (on the DNS doctor card) opens a window: type a name and it shows how this
Mac finds and reaches it. **What it found** first, then **The map**, how this Mac looks it up
(VPN rules, split DNS, `/etc/hosts`), **Each DNS server's answer**, the **Records**, a **Walk
down from the root** (`dig +trace`), **The name's own servers**, **Every address** with who
owns its network, **Tunnels on this Mac**, the **Routes**, the **HTTPS certificate**, and
**Every check run** with the exact commands. For a public name it also asks 1.1.1.1 and
8.8.8.8, and Cloudflare and Google over HTTPS, to compare. A work name that only exists
inside the company (or every name, when IT sets `DisablePublicDNSLookups`) is never sent to
public DNS servers. It runs only when you ask.

### The network PDF

**Export to PDF** in the report bar makes a **Network health report**; **Share…** or **Export
PDF…** after Diagnose my network makes a **Network fault report**. Both are A4, with page
numbers, and hold the same parts:

- A cover page: the Mac, its network, the verdict and every graph from the check.
- **Summary of findings:** each check in one line, worst first, with what to do, then a
  findings-at-a-glance table.
- **Wi-Fi health** (the Wi-Fi now and the Wi-Fi test with its graphs), **Network findings**
  with their tables, **Name lookups (DNS)** (each server and the last 7 days of lookups),
  **Speed and secure traffic** (the speed test and HTTPS inspection) and the route test.
- **Processes of Interest:** apps and processes on this Mac that did something unusual on
  the network in the last hour, each marked *Find out why* or *Worth a look*:
  - **Scanning the local network:** connections to 15 or more machines on the local network,
    mostly failing.
  - **Trying many ports on one machine:** 10 or more ports on one address.
  - **Failing to connect over and over:** the same address and port failing 5 times or more,
    such as an SSH login or a sync retried in a loop.
  - **Another machine keeps connecting to this Mac:** 20 or more incoming connections from
    one address to one service (Apple's own AirPlay, Handoff and Universal Control are left
    out).
  - **Many addresses did not answer:** 20 or more different internet addresses failing.

  Scans and incoming repeats are marked *Find out why*; the rest *Worth a look*. Nothing is
  stopped: the section says what to check and when to tell IT security. Connections are read
  every 3 to 15 seconds, so a very fast scan may be undercounted.
- The check's own problems and route tests, **What the names and terms mean** (program names
  and network terms in plain English), and the **Connections behind each graph** as tables.

---

## Energy

![Energy tab](images/energy-light.png)

What the Mac draws and what is costing battery:

- **Battery.** Charge, time left (macOS's estimate, or the charge left divided by the
  current draw), charging state, charger watts, temperature and the whole Mac's power
  draw in watts, with the same Charging / Using / Battery chips as the Overview. A
  charger too small for the load shows as **Losing charge on power**, with the time to empty.
  On a Mac without a battery this is replaced by a note.
- **Power draw.** Watts over the last hour, 8 or 24 hours, or 7 days (14, 28 and 90 days
  with longer history), coloured by battery
  or mains power, with the average, peak, time on battery and how many percent an hour the
  battery dropped. A MacBook idles at about 3 to 8 W with the screen on.
- **Power by part.** Watts for the processor, the graphics chip, the Neural Engine and
  memory, measured by the chip itself every 5 seconds without a password, the display engine,
  and the rest of the Mac (screen backlight, Wi-Fi, SSD, charging). Apple silicon only.
- **Energy by app.** Activity Monitor's Energy Impact (CPU plus the cost of waking the
  chip, graphics and disk) and idle wakeups a second, refreshed every 30 seconds.
  Each app's estimated watts is its share of Energy Impact applied to the draw above about
  2.5 W (screen and idle chip); on battery it also shows the minutes of each hour it
  costs. **Now** is the latest reading; **1 hour**, **8 hours**, **24 hours** and the day
  ranges rank average Energy Impact over that period.
- **Keeping your Mac awake.** Every process holding a sleep assertion, how long it has
  held it, and for `caffeinate` the tool it works for ("for claude (pid 61739)").
  Killing `caffeinate` lets the Mac sleep; the tool carries on.
- **Battery health.** Capacity against new, charge cycles against the design count, and
  macOS's verdict (Normal, Check Battery, Service Recommended), with advice.
- **Sleep, last 24 hours.** From macOS's power log: time asleep, dark wakes (the Mac
  waking with the screen off) and what caused them, and charge lost an hour while asleep
  on battery. About 1% an hour or less is healthy.
- **Graphics and displays.** How busy the graphics chip is, screen brightness, each
  display with its resolution and refresh rate, and tips (brightness is often the biggest
  single draw; external and high refresh displays cost graphics work).
- **Network and disk.** Download, upload and disk traffic by app, every 30 seconds. Disk
  for processes run by the system is not visible to apps.
- **Battery wear and charging.** Health logged once a day, charted with the 80% line, a
  projected date for reaching 80% after two weeks of readings, cycles a week, and
  charging habits: time on the charger and how much of it at 100%.
- **Chrome tabs.** On the Chrome row of Energy by app, **Tabs** lists every open tab with
  likely energy users first (video, calls, live apps), each with **Show** and **Close**.
  Chrome does not say which tab uses what, outside its own Task Manager.
- **Top 10 power users.** Over 24 hours, 7 days, or longer when Settings, History keeps it: the energy each app drew (Wh), its average
  and its peak watts. Each hour, the Mac's measured draw above idle is split between apps by
  their share of Energy Impact, so these are estimates.
- **Today in brief.** The day in a few sentences: average load, heaviest apps, busiest
  hour, time on battery, average draw and drain, and sleep blockers.

---

## Optimise

**Optimise** (from a WindowServer or graphics insight, or a process's Actions menu) lists
what makes the Mac draw less: **Draw less** (reduce transparency and motion, Stage
Manager, desktop widgets, window and Dock animations and more, each with Apply and Undo), **Displays**, **Windows on screen**, and **Menu bar
icons hidden behind the notch**. Every change records what it was, so Undo puts it back.
For one process, **Optimise…** lowers its priority (it then waits for the efficiency cores),
restarts it, or applies a fix known for it.

---

## Events

![Events tab](images/events-light.png)

**Your week** at the top: core-hours used, hours watched, time on battery, average power
draw, the five heaviest apps and the busiest day.

**Heavy processes** lists everything that kept a whole core busy (two readings in a row) or
used 1 GB of memory or more in the last 7 days. Each shows the script it ran, its peak CPU and
memory, how long it stayed heavy, the folder it was started in and what started it, read
while it ran. It stays after the process ends, so a runaway script that has already exited
can still be named. Right-click for **Copy command** or **Reveal folder in Finder**;
**Copy all** copies the list.

Everything System Sentinel did, or decided not to do:

| Event | Meaning |
|---|---|
| **Flagged** | The process stayed over your threshold for the whole window. |
| **Killed** | You killed it. |
| **Auto-killed** | A rule killed it. |
| **Kill failed** | It was still running after the kill: it ignored the polite signal, or the password prompt was cancelled. |
| **Held back** | A rule said auto-kill, but it had already been killed 3 times in the last hour, so you were alerted instead. |

The tiles count the last 7 days, the chart shows each day, and the log lists every event
with its time and CPU.

**Not responding** lists apps that froze (the spinning wheel) for more than 2 seconds, and
System Sentinel's own window if it froze for more than half a second, each with the likely
reason taken at the moment it froze: the app busy on CPU or waiting on disk, memory or
network, the whole Mac busy, memory pressure or swap, or heat. "No sign of CPU, memory or
disk trouble" means the app itself was stuck. **Copy all** puts the list on the clipboard
for a bug report.

**What stopping things changed** lists the measured result of recent quits and kills.
**Share a report** saves the week, today, battery, sleep and memory as Markdown or PDF.

---

## Rules

![Rules page](images/rules-light.png)

The second page of Settings. Every app you have set a rule for, and a button to remove each one. Below them,
**Starts by itself** lists every launch agent and daemon (from `~/Library/LaunchAgents`,
`/Library/LaunchAgents` and `/Library/LaunchDaemons`): whether it runs at login, stays
running or runs on a timer, whether it is running now and its CPU, heaviest first.
The bin stops one and moves its file to the Trash (Put Back undoes it); ones installed for
every user ask for your password. **Login Items** opens System Settings, where you can
switch them off instead.

Rules are keyed by the
program's path, so they survive restarts and new process IDs. All Chrome tabs share one
path, so a rule for one tab applies to every tab.

| Rule | What happens when the process is flagged |
|---|---|
| **Alert** (default) | A notification; you decide. |
| **Ignore for 1 hour / always** | Nothing. |
| **Auto-kill** | It is killed and you are told. Not offered for root or core macOS processes. At most 3 kills an hour per app; after that you are alerted instead. |
| **Auto-kill on battery** | Auto-kill while on battery; alert when plugged in. |
| **Auto-kill when battery under 30%** | Auto-kill only on battery below 30%; alert otherwise. |
| **Ignore during work hours (9:00–17:00) / overnight (22:00–07:00)** | Nothing during those hours; alert outside them. For a build server that is expected to be busy at work, or a backup at night. |

**Memory rules** are set from the **Rule** menu on each app under Memory by app: quit it by
itself when it holds over 2, 4, 8 or 16 GB. It must stay over the limit for 5 minutes and not
be the app in front; it is asked to quit politely (as with Cmd-Q, so a VM host such as Rancher
Desktop shuts its virtual machine down cleanly), at most once every 30 minutes, and you get a
notification. For a VM, the limit counts the app and its virtual machine together. They are
listed under Rules with a Remove button.

---

## Settings

![Settings tab](images/settings-light.png)

Settings has two pages, picked at the top: **Settings** (below) and **[Rules](#rules)**.

- **When is a process a bad actor?** **Over N% of the Mac for N minutes without a break**
  decides when a process is flagged. The default is 80% of one core (8% of a 10-core Mac)
  for 2 minutes. Builds and other short bursts never count; only a process that stays over
  the line the whole time does. The same card has **Stop ChatGPT's screen helper when idle**
  (off by default) and **Tell me when an app stops responding** (on by default): a
  notification when an app has shown the spinning wheel for 10 seconds, with the likely
  reason.
- **Startup:** **Launch System Sentinel at login.** If it ever crashes it opens again by
  itself; quitting it from the menu keeps it quit.
- **Appearance:** Match the Mac (the default), Light, Dark, or Dazzle (dark with glowing,
  colour-cycling cards; it uses a little more power to animate).
- **Menu bar and header:** nothing, CPU load, power draw or battery beside the icon, and which
  figures the panel header shows (CPU, GPU, Power, Memory, Temperature).
- **Heat and power alerts** (on by default): a pop-up when macOS reports the Mac is hot,
  or when the power draw stays over your level (10 to 60 W, default 25 W) for your chosen
  time (1 to 30 minutes, default 3). A MacBook idles at 3 to 8 W; 20 to 30 W is heavy
  work. The alert names the likely culprit with Kill and Ignore buttons, at most once
  every 30 minutes (getting hotter still breaks through).
- **Sleep blockers:** notify when something keeps the Mac awake longer than N hours
  (default 2). Once per hold; several at once arrive as one notification.
- **Resource alarms:** see [below](#resource-alarms).
- **Network:** the **Work name to check** for the DNS doctor, and **Notify when the Mac joins
  a phone's hotspot, and as mobile data adds up** (on by default).
- **Reports:** **Weekly report notification, Monday morning** (on by default).
- **Refresh rates:** how often each kind of reading is taken. Processes and CPU every 5
  seconds (2 seconds to 1 minute); memory, graphics and battery on every sample (or every 15
  seconds to 5 minutes); energy by app every 30 seconds (15 seconds to 5 minutes); sleep
  history every 15 minutes (5 minutes to 1 hour). **Defaults** puts them back.
- **History:** keep 7, 14, 28 or 90 days (the default) of CPU, memory, energy, power and DNS
  readings, about 7, 10, 15 or 23 MB on disk. The longer settings add 14, 28 and 90 day ranges
  to the CPU, Memory, Power draw and Energy charts. Past 28 days, memory and power are kept in
  10 minute steps and the smallest apps of each hour are grouped as Other apps. CPU minute by
  minute is always kept for 6 hours. A shorter setting deletes the older readings within a
  few minutes.
- **Automatic clean-up:** see [Storage](#storage).
- **Updates:** see [Updates](#updates).
- **Permissions:** what System Sentinel may do, and what stops working without each one.
- **Fleet metrics:** whether your organisation collects them; see
  [Fleet metrics](#fleet-metrics).
- **Diagnostics:** background jobs, recent errors, **Copy diagnostics**, **Report a
  problem**, **Export…** and **Reset all settings…**.
- **Safety:** what is never killed automatically.
- **Low battery alerts** (always on, no setting): a notification at 20 minutes of battery
  left and again at 5, with the time it runs out. They also fire when plugged into a charger
  that cannot keep up. Once each per drain; plugging in and charging starts over.

Changes take effect when you click **Save**: a card you have changed shows **Unsaved
changes** with **Revert** and **Save**. Unsaved changes are kept if you close the panel, and
a pencil on the Settings tab shows they are waiting. Going to another tab with changes
unsaved asks whether to **Save** or **Discard changes**.

### Export

**PDF** at the bottom of every tab saves that tab as an A4 PDF: all of it, not just the part
on screen, with the Mac's name and the time on each page.


**Export…** (Settings, Diagnostics; also on Events and Processes) saves your data as CSV, for
a spreadsheet, or JSON:

- **History:** CPU, memory, swap, power, battery, disk and network readings over time, one
  reading per row (time, metric, value, unit).
- **Events:** flags, kills, crashes and alerts.
- **Processes now:** every process with CPU, 15-minute average, memory and GPU.
- **Full report** (JSON): all of the above plus the Mac, macOS and app version, for IT.

Times are in UTC, decimals use a dot, and CPU is a share of the whole Mac.

---

## Updates

System Sentinel checks for a new version 30 seconds after it opens and then every 6 hours.
**Settings, Updates, Check automatically (at launch and every 6 hours) and notify me** (on
by default) turns this off. A check that fails, usually because the network dropped for a
moment, is tried again after 2, 5 and 15 minutes. **Check for updates** (Settings, Updates,
and About) checks now.

- **Where updates come from:** the GitHub releases, or your organisation's own server when
  IT has set one (`UpdateURL`). Settings, Updates says which. With GitHub it also lists the
  changes made since your version.
- **When one is out:** a notification, a blue dot on the menu bar icon, a blue **Update
  available** banner at the top of every tab (with **Release notes**, **Install and
  relaunch** and **✕** to hide it until the next version), and **About: vN is out** at the
  bottom of the panel.
- **Install and relaunch** asks first, downloads the new version, checks it is signed by the
  same developer as the copy you have (and, from your organisation's server, its SHA-256),
  replaces the app and reopens it. Settings and history are kept. It never installs a version
  older than the one you have.
- **Reinstall…** (Settings, Updates) downloads the latest release and installs it again,
  even if you already have it.
- **Download the DMG:** when an update cannot install itself, or a check fails, a green
  **Download the DMG** button appears on the failure message, on the update banner, in
  Settings, Updates and in About. It opens your organisation's update server if IT has set
  one, otherwise the latest `System-Sentinel.dmg` on GitHub. Open the DMG and drag the app
  into Applications.
- **Signing:** releases from 1.0.14 on are signed with the Developer ID certificate
  *Developer ID Application: Andrew Baker (6FFVAKTKNB)* and notarised by Apple. 1.0.13 and
  earlier were signed with a different certificate, so they cannot update themselves to
  1.0.14 or later (the download is refused as "not signed by the same developer"). Install
  the DMG by hand once; updates then work as normal.
- Where IT manages updates (`DisableSelfUpdate`), the buttons say **Updates come from IT**
  and nothing is downloaded.

---

## Fleet metrics

Off unless your organisation turns it on with a configuration profile (MDM). While it is
off, nothing is collected for it and nothing leaves the Mac; **Settings, Fleet metrics** says
**Off. Nothing leaves this Mac.**

When it is on, this Mac sends one small report every 2 minutes while you use it: how busy
it was, memory, power, network health, free space and which apps used the most. Nothing is
collected or sent while the Mac is locked, asleep, has its display off, is switched to
another user or is logged out; the next report only says since when. On a phone hotspot or
in Low Data Mode, reports go together every 10 minutes. Reports that cannot be sent wait on
the Mac (7 days of use by default) and go when the network is back.

**Settings, Fleet metrics** shows:

- Whether it is on, where reports go, when the last one was sent and how many are waiting.
  It also says when your organisation has paused it, or when the profile is missing a
  setting (then nothing is sent).
- **Support code:** the code IT support finds this Mac by in the fleet console, with
  **Copy**. Normally it is the Mac's serial number. When your organisation sends reports
  anonymously it is an anonymous ID, grouped so it can be read out over the phone; IT never
  sees the serial or your name, so you choose whether to give it. Shown only while fleet
  metrics are on.
- What reports carry and how they are sent: **Apps**, **Crashes**, **Network** (every
  minute), **Folder scan**, **Which Mac** (serial number or anonymous ID), **Sent to**,
  **Uploads** and **Kept if unsent**. Each row says **Set by your organisation** or
  **Default**. You cannot change them.
- **See what is sent** (or **See what would be sent** while it is off) opens a window with
  the report in plain words: the **Experience score**, a **Summary**, **Network, minute by
  minute** (link, VPN, signal, speed, internet delay and loss, DNS), **Apps**, **Crashes**,
  **Never sent**, and **The exact file** (**Show**, **Copy**, **Show last report in
  Finder**). Pick **Last full report** or **This window so far** at the top.

**Never sent:** web addresses, window titles, file names and paths, command lines, the
Wi-Fi network's name, the Mac's own network addresses, who is signed in, and the names of
programs kept in your home folder.

**Internet provider.** While reports with network readings are being sent, each network
minute also carries the internet provider of the line the Mac is on: its name, its network
number (AS number) and the public address the internet sees for the line, so IT can compare
providers. It is looked up when the network changes and then every 30 minutes, not while
fleet metrics are off or paused, and not when your organisation leaves network readings out.
To find it, the app reads the public address from `https://ip.zscaler.com/` (behind Zscaler
this names the line's own gateway, not Zscaler's address), or else from
`https://1.1.1.1/cdn-cgi/trace`, then asks Team Cymru's DNS service
(`origin.asn.cymru.com`, `ASnnn.asn.cymru.com`) through the Mac's own DNS for the network
number and name. The window's Network card shows the result: "Internet provider: name (ASnnn),
public address …".

**Faster network tests.** While fleet reports are being sent and the Mac is on power (not in
Low Power Mode), the network test runs about every 2 minutes instead of every 3, so each
report has a fresh reading.

**Network checks to IT.** A finished [Diagnose my network](#diagnose-my-network) check, or a
network health report, also goes to IT support with its report, summary and any packet
capture. Not when reports are anonymous, or when IT turns this off.

Reports go to your organisation's own storage on Amazon Web Services: the Mac signs in at
`rolesanywhere.<region>.amazonaws.com` with a device certificate the profile names, then
uploads to `<bucket>.s3.<region>.amazonaws.com`. For IT: [docs/ENTERPRISE.md](ENTERPRISE.md).

---

## Resource alarms

A notification when the whole Mac crosses a line you set, once, then not again until it is
back under the line and at least an hour has passed. All on by default:

| Alarm | Default |
|---|---|
| Whole Mac busy | over 85% of all cores for 10 minutes |
| Swap used | over 8 GB |
| Memory pressure | Under pressure or Critical for 5 minutes |
| Disk space low | under 20 GB free |
| Memory runaway | one process grows 2 GB within 3 minutes and holds 2 GB or more |
| Heavy Chrome tab | one Chrome tab holds 1 GB or more (checked every 10 minutes; named once in 12 hours per tab) |

**Memory runaway** names the script, its folder and what started it, and the notification
has **Kill**. It catches a leak or a runaway script before it pushes the Mac into swap, and
alerts once an hour per process. An app set to **Always ignore** is left out.

Per-app CPU alerts are set at the top of Settings; heat, power and sleep alerts in the cards
above the alarms.

---

## Notifications

When a process is flagged you get a notification with:

- **Kill**: kill it now.
- **Ignore for 1 hour**: no more alerts for it for an hour.
- **Always ignore**: never alert for this app again (removable on Settings, then Rules).
- **Always auto-kill**: kill it now and every time from now on.

Heat and power alerts carry the same buttons for the likely culprit. If the culprit has
an Ignore rule, the alert still comes but does not name it.

Each process alerts once per episode, not every 5 seconds. If notifications don't appear,
allow them in **System Settings > Notifications > System Sentinel**.

---

## Killing processes

These are in each row's **⋯ Actions** menu.

| Action | For | What happens |
|---|---|---|
| **Kill** | Your own processes | A polite stop signal (SIGTERM), and a force kill (SIGKILL) 5 seconds later if it is still running. |
| **Kill (asks for your password)** | Root processes, e.g. PerfPowerServices | macOS asks for your admin password, then sends SIGTERM. Daemons like this are restarted by launchd, usually without the problem. |
| **sudo kill…** | Core macOS processes: WindowServer, kernel_task, launchd, loginwindow, Finder, Dock, coreaudiod and others | A warning of what will happen, then four choices: **Open sudo shell** (Terminal with `sudo kill -TERM <pid>` typed in), **Kill with password**, **Copy command**, or **Cancel**. pid 0, pid 1 and System Sentinel itself are always refused. |

### Kill many at once

A runaway script that starts dozens of copies, or a loop that keeps launching Python, needs
them all stopped together, and often the parent that keeps starting them. The red **Kill**
menu on each **Why is it slow?** family, and **Kill selected** after ticking rows in the
Processes filter, offer:

| Choice | What goes |
|---|---|
| **Kill all N** | Every process in the family, or every ticked row: filter on `python` for every Python script, on `my_script.py` for only that one. |
| **Kill all N and their parents** | Those, plus the processes that started them: the shell script or Python process running the loop. Parents are stopped first, so they cannot start new children. |
| **Stop service (label)** | Shown when a launchd background service starts them. Killing those only brings them straight back; this runs `launchctl bootout` so the service stays stopped until your next login. Remove its plist from `~/Library/LaunchAgents` to stop it for good. |

- It always lists what will be killed (the first 8, then "and N more") and asks first.
- Each process is asked to quit, then forced 5 seconds later, as with a single Kill. A
  banner says how many stopped.
- **Never killed:** core macOS processes, company security agents, System Sentinel itself,
  and root processes (use the row's own Kill for those, with your password).
- **Never taken as a parent:** launchd, a shell or terminal you are typing in (Terminal,
  iTerm2, Ghostty, tmux, VS Code, Cursor and others), or an app with a window. A shell
  running a script, or Python itself, can be.
- Turned off with the rest of process control when the organisation sets
  `DisableProcessControl`.

The same from Terminal:

```bash
pgrep -lf python                         # list them
pkill -f my_script.py                    # every process running that script
kill PID $(ps -o ppid= -p PID)           # one process and its parent
launchctl bootout gui/$(id -u)/LABEL     # a service that keeps restarting it
```

### Things to know

- **Killing WindowServer logs you out** and closes every app. **kernel_task** is macOS
  cooling the Mac and can't be killed usefully. The [process guide](processes.md) gives a
  verdict for each common process.
- **Force kill.** Some processes ignore the polite signal, and the kill then shows as
  **Kill failed**. Checkup's "survived a kill" finding lists the process with a
  **Force kill** button, and every process's Actions menu offers **Force kill (kill -9)…**.
  It confirms first, because the process can't save or clean up. Root and macOS processes
  ask for your password, or you can open a Terminal with `sudo kill -9 <pid>` typed in.
- **Relaunched at once?** Some programs come straight back under a new pid, launched by
  macOS (launchd) or by the app that owns them. The banner says so and names who restarted
  it, and the row shows **restarted**. Killing it again won't help: stop whatever launches it.
- **Terminal kills** (Open sudo shell) are watched for a minute. When the process exits,
  the banner says it stopped.
- **Quit gracefully** (right-click an app) is the gentle option for apps: it asks the app to
  quit, so it can save first.
- Killing a **Chrome tab** renderer shows "Aw, Snap!" in the tabs it served. Reload them to
  bring them back.
- The first time you use the Terminal option, macOS asks whether System Sentinel may control
  Terminal. Allow it, or use **Copy sudo kill command** and paste it yourself.

---

## Explain with ChatGPT

Every ✨ button copies a prompt to the clipboard and opens `chatgpt.com` in your browser.
System Sentinel sends nothing itself: paste the prompt (Cmd-V), read it, and send it only if
you want to. Your home folder and user name are taken out of it first, and company security
software is left out of the process lists. For a process, the prompt contains:

- the process name, path, whether it runs as root, its CPU now and averaged over 1 minute,
  15 minutes and 1 hour, its memory and when it started;
- what the process guide knows about it;
- your Mac model, number of cores, macOS version, thermal state, displays (resolution and
  refresh rate) and the other busy processes.

An insight's prompt contains the insight, each process involved and who started it, and
the same Mac details. It asks what is going on, the likely causes on your machine, step by
step fixes, and whether killing is safe.

Once you paste and send it, OpenAI receives what the prompt says. IT can turn Explain off
(`DisableExplain`).

---

## Open in window

The menu bar panel stays pinned under the icon, at a fixed size, and closes when you click
elsewhere. Click **Window** at the bottom to open the same screens in a normal window.
You can drag it, resize it to any size (the screens fill it) and minimise it, and it stays open
while you work. It remembers its position and size. **⌃⌥⌘S** opens it from any
app.

---

## Share with a friend

Click **Share with a friend** in About, or **Share** at the bottom of the panel. The
Mac's share menu opens: Messages, Mail, WhatsApp, AirDrop, Notes and so on. The message says
what the app does and how to install it: a link to the latest .dmg
(https://github.com/andrewbakercloudscale/system-sentinel/releases/latest/download/System-Sentinel.dmg),
then drag it onto Applications and open it. The app is signed with a Developer ID and
notarised by Apple, so it opens with no warnings and no Terminal. Where IT manages
updates, or serves them from its own server, the share button does nothing.

---

## Files and privacy

History and rules are kept in `~/Library/Application Support/SystemSentinel/` (About,
**Open the data folder**):

| File | Contents |
|---|---|
| `policies.json` | Your CPU rules |
| `memory-rules.json` | Your memory rules |
| `history.jsonl` | Events (flagged, killed, and so on) |
| `usage-24h.json` | Hourly CPU time per program (7 to 90 days, per Settings, History) |
| `usage-6h.json` | CPU time per program per minute for the last 6 hours |
| `gpu-hourly.json` | Hourly graphics chip time per program |
| `power-7d.json` | Power draw and battery level per minute (10 minute steps past 28 days) |
| `energy-7d.json` | Hourly Energy Impact per program |
| `memory-7d.json` | Memory, swap and pressure, and the largest apps |
| `heavy-7d.json` | Heavy processes (Events), last 7 days |
| `storage-90d.json`, `storage-scan.json`, `storage-tree.json` | Disk use over time and the last scan |
| `space-freed.json` | Space you freed by hand, 90 days (automatic clean-ups are in the clean-up history) |
| `cleanup-log.json`, `cleanup-history.json` | What automatic clean-up moved, so Put back works |
| `dns-24h.json`, `network-issues-7d.json`, `speed-test.json` | Name lookups, network problems and the last speed test |
| `Network reports/` | One folder per Diagnose my network check: `report.txt`, `summary.json`, the PDF, any `capture.pcapng` |
| `battery-health.json` | One battery reading a day, kept indefinitely |
| `tweaks-backup.json` | What each Optimise change replaced, so Undo can put it back |
| `fleet-last-report.json`, `fleet-state.json`, `fleet-queue/` | Only with fleet metrics: the last report, and reports waiting to be sent |
| `errors.log` | Background failures, for Diagnostics |

Settings are kept by macOS in its preferences, under `consulting.cloudscale.systemsentinel`.

**What leaves the Mac.** Nothing about you, your files or your apps is uploaded, and there is
no tracking, unless your organisation turns on [fleet metrics](#fleet-metrics). The checks
themselves have to reach the internet. Everything System Sentinel contacts:

Always, in the background:

- **Every 3 minutes** (about every 2 minutes while fleet metrics are sending, on power): 8
  pings to 1.1.1.1 and to your router, and a lookup of `www.apple.com` through the Mac's own
  DNS. Where pings get no answer, TCP handshakes on port 443 to 1.1.1.1, then 8.8.8.8, then
  17.253.144.10 (Apple). When the lookup fails or is slow, the same name is asked of each of
  the Mac's DNS servers directly.
- **Every 30 minutes** (packet size): do-not-split pings to 1.1.1.1, 8.8.8.8 and 9.9.9.9, one
  1600-byte ping to 1.1.1.1, and a TCP handshake with `www.apple.com`, 1.1.1.1 and
  `www.netflix.com`. Through a VPN or Zscaler tunnel, also do-not-split pings to the tunnel's
  own server.
- **Every 10 minutes** (DNS doctor): each DNS server the Mac uses is asked for
  `www.apple.com` (or, for a VPN's work domains, that domain); a fixed made-up name,
  `nxdomain-check-7f3a9c2e.system-sentinel-test.com`, is looked up to check that names which
  do not exist fail; `http://captive.apple.com/hotspot-detect.html` is loaded to spot a
  sign-in page; and the **Work name to check**, if you set one, is looked up.
- **Every 30 minutes** (HTTPS inspection): the certificates of `github.com`,
  `registry.npmjs.org` and `pypi.org`.
- **Checkup** (10 seconds after launch, every 6 hours, and when you ask): pings to 1.1.1.1
  and your router (TCP handshakes where pings are blocked), do-not-split pings to 1.1.1.1, a ping to Cloudflare over IPv6 (2606:4700:4700::1111), the time from
  `time.apple.com`, a lookup of `www.apple.com`, and reverse lookups of any unencrypted
  connections' addresses to name who owns them.
- **Updates:** `api.github.com` 30 seconds after launch and every 6 hours (retried after 2, 5
  and 15 minutes if it fails), for the latest release and the list of changes since your
  version; downloads come from `github.com` and `*.githubusercontent.com`. Where IT has set
  its own update server (`UpdateURL`), that server is used instead and GitHub is not
  contacted. **Settings, Updates** turns automatic checks off.

Only when you start them:

- the **speed test** (macOS's `networkQuality`, against Apple's servers);
- the **route test** (1.1.1.1 or the host you pick);
- the **Wi-Fi test** (a ping to your own router once a second, and a scan of the Wi-Fi
  networks around, which stays on the Mac);
- **Diagnose my network** and the **network health report** (route tests to the worst
  addresses, and the owner lookups below);
- the **DNS map**: the Mac's DNS servers, 1.1.1.1 and 8.8.8.8, DNS over HTTPS to
  `cloudflare-dns.com` and `dns.google`, a `dig +trace` from the root servers down, the name's
  own name servers, `https://ip.zscaler.com/` when a Zscaler tunnel is seen, and an HTTPS
  `HEAD` request to the name itself. Each address it finds gets a ping, connections to ports
  80 and 443, a certificate check and a route trace; routes also go to the DNS servers, the
  name servers and any tunnel server. For a name that only exists inside the company, no
  public DNS server is asked.

**Who owns an address.** The DNS map, the route test and Diagnose my network name the
network that owns each public address, and fleet metrics name the internet provider. For
this the app asks Team Cymru's DNS service (`origin.asn.cymru.com`, `origin6.asn.cymru.com`
and `ASnnn.asn.cymru.com`) through the Mac's own DNS. Private addresses are never looked up.

**Only with fleet metrics** (set up by your organisation's profile): the reports, and network
checks for IT support, go to `rolesanywhere.<region>.amazonaws.com` and
`<bucket>.s3.<region>.amazonaws.com`; and the internet provider lookup reads the public
address from `https://ip.zscaler.com/` or `https://1.1.1.1/cdn-cgi/trace`, on a network
change and every 30 minutes. See [Fleet metrics](#fleet-metrics).

**✨ Explain** only copies a prompt to the clipboard and opens `chatgpt.com` in your browser.
The app sends nothing; OpenAI receives the prompt only if you paste and send it.

---

## Getting help and reporting a problem

- **Help** (Cmd ?) at the bottom of the panel opens the
  [online guide](https://cloudscale.consulting/system-sentinel/). Right click it for the
  **Welcome tour**: the three step welcome shown on first launch (what it watches, Notifications
  and Full Disk Access, the ⌃⌥⌘S shortcut). It is also in About.
- **Report a problem**, in About and in Settings, Diagnostics, puts the diagnostics on the
  clipboard and opens a new GitHub issue with your version and Mac filled in. Paste the
  diagnostics into it and say what happened.
- After a crash, a red banner says so the next time it opens, with **Show report**.

---

## Reset settings

**Settings, Diagnostics, Reset all settings…** asks first, then:

- **Reset settings** clears every setting, your CPU and memory rules, ignored findings and
  lowered priorities, keeps your history, and reopens the app;
- **Reset and delete history** also deletes the history, so every chart starts empty.

Launch at login and the permissions you gave are left as they are.

---

## Uninstall

1. If you set up packet capture, click **Remove helper** under Diagnose my network on the
   Network tab. Then click **Quit** at the bottom of the panel.
2. Delete the app: drag `/Applications/System Sentinel.app` to the Trash.
3. Delete its data and settings in Terminal:
   ```bash
   rm -rf ~/Library/Application\ Support/SystemSentinel
   defaults delete consulting.cloudscale.systemsentinel
   ```
4. In System Settings, remove it from General, Login Items, and from Privacy & Security
   (Full Disk Access, Automation) if you allowed those.

---

## Troubleshooting

**The menu bar icon is missing.** The menu bar may be full: quit a few menu bar apps or
hold Cmd and drag icons around. Press **⌃⌥⌘S** to open the window meanwhile. Check it's running with `pgrep -l SystemSentinel`.

**Trends (on Overview) is empty or says "0 min recorded".** It fills in while System Sentinel runs. The
last-hour chart needs a few minutes and the daily insights need 30 minutes.

**Kill on a root process does nothing.** The password prompt may have been cancelled. The
event shows as **Kill failed**.

**"Kill failed: still running after SIGTERM as admin".** The process ignored the polite
signal. Core macOS processes often do. See [Killing processes](#killing-processes).

**The sudo kill button doesn't open Terminal, or the error mentions -1743.** System Sentinel isn't
allowed to control Terminal. Allow it in **System Settings > Privacy & Security >
Automation > System Sentinel > Terminal**.

**macOS says the app is damaged or can't be opened (downloaded build).** Releases from 1.0.14 on
are signed with a Developer ID and notarised by Apple, so they open normally: download the
latest one. If it still happens, the
download may be incomplete or changed: delete it and download it again from the releases page. An
older release needs `xattr -dr com.apple.quarantine "/Applications/System Sentinel.app"`, which
removes only the flag macOS adds to downloads.

**Activity Monitor shows a process over 100%, System Sentinel much less.** Both are right:
Activity Monitor counts 100% per core, System Sentinel counts a share of the whole Mac. See
[the basics](#the-basics-what-the-percentages-mean).

**An update fails with "not signed by the same developer".** You have 1.0.13 or earlier,
which was signed with a different certificate. Click **Download the DMG**, open it and drag
the app into Applications once; later updates install themselves.

**An update will not install.** Click **Download the DMG** (on the message, the update
banner, Settings, Updates or About), open it and drag the app into Applications. Settings and
history are kept.
