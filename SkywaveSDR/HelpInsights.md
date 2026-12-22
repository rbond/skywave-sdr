# activityCalendar | Channel Activity Calendar
@keywords: activity history automatic monitoring only off source hourly refresh update pinned unpinned listening all observed channel activity band activity most active insights retention calendar background monitor
@related: monitoring, monitorHistory, autoCaptures, idJournal, profiles, activity

Open **Workspace → Activity Calendar** on the Mac. Start with **All Observed** to see recorded frequencies, including channels you have never pinned. Calendar hours use local time. The open calendar refreshes every 15 seconds. You can also choose **Refresh**.

## Find a channel or antenna
Choose a date range, then search by name or frequency. Try **146.760** for MHz or **7275 kHz**. Select **Live** to jump to a current Desk channel. **Recently Active** covers this hour and the previous 23.

In **All receivers**, choose an SDR for all its setups or a location and antenna for a particular combination. Receiver Desk and Signal Discovery share that selection. Switch profiles when you change antennas. Earlier observations keep their original setup.

## Read the source and hour
Choose **Show → Background Monitor** for both types of plan. Select a frequency, then use **Source** to choose the specific receiver, setup and measurement. **Background Monitor** counts active time against checked time on a channel. **Band Discovery** counts checks with a signal and also appears under **Show → Discovered**. Several checks can cover one transmission.

In **Channel Activity**, select an hour. An empty hour can mean the receiver never checked the channel. Use the measured time or check count to tell a quiet period from a gap.

## Review a waterfall or recording | listen
On a background row, select an hour and choose the waterfall count. The Signal Journal shows captures for that hour, receiver, profile, source, mode and frequency. **Review Clips** opens Transmission Inbox audio matching the frequency, mode and time across receivers. An activity reading can exist without any saved media.

Choose **Monitoring → Manage Plans** to set **Automatic Captures…** for future activity. Use **Monitoring → Monitoring History** to inspect coverage and gaps for one session.

## Compare channels
- **Band Activity** compares local hours. Select a cell to jump to the matching source and most recent detection at that hour, or the last quiet visit.
- **Most Active** discounts brief observations in its default ranking. **Activity** shows the raw percentage. **Coverage** shows the time checked or the number of checks.
- **Insights** compares changes only when both periods have coverage. Select a result to inspect its source.

## Choose what to keep | save
Open **History** in the calendar or **Settings → Activity History**. **Automatic** includes live SDR listening, Background Monitoring, Scan My Pins, Monitor Band and Signal Discovery. **Monitoring Only** skips ordinary listening. **Off** pauses background plans and new calendar entries. Existing history continues to age out.

The default is 90 days. Shortening retention removes older calendar and background session history. Signal Journal captures, Inbox clips, training samples and archived Signal Discovery reports have separate storage settings.

# profiles | Antenna and location profiles
@keywords: Insights setup save coordinates GPS site change antenna labels receiver locked location name
@related: activityCalendar, monitoring, explorer, compare, patterns, filters, report, combined, readiness

Receiver Desk and Signal Discovery share one antenna and location selection per SDR. In Studio, use the antenna menu beside the receiver at the bottom of Receiver Desk. In Classic, look beside the pin location. Choose **Manage Profiles…** to edit the same saved setups available in **Signal Discovery → Insights → Profiles**.

Select the matching setup when you change the antenna. Skywave cannot identify a physical antenna swap. Choosing a profile leaves tuning, antenna inputs and pin locations unchanged.

## Save a setup | save
1. Under **New setup**, enter a **Location name** such as Home. **Use Desk name** copies the current Receiver Desk profile name.
2. Enter an **Antenna name** such as Window loop. Each name can have up to 60 characters.
3. Choose **Save & use**. The checkmark under **Saved setups** marks the active setup for this SDR.

Use the same location name on different receivers to share local frequency history and return predictions. Give different antennas distinct names so you can compare them later.

## Add or forget coordinates | save
Apply a listening position in **Explorer** first. When saving the setup, check **Save Explorer position**. All antennas at this location on this SDR share the coordinates. **Forget saved position** clears them. Your location and antenna names can appear in exported reports.

## Switch or remove a setup
Choose a saved name in either window to start a new observation period. The Signal Discovery Live list clears. Earlier bookmarks, reports and calendar observations keep their labels, even if you remove a setup with the trash button. If the controls are locked, finish the recording first.

A profile change starts a fresh background session for that SDR. Use **Workspace → Activity Calendar → All receivers** to compare observations by receiver or antenna profile. Older Desk observations can appear under **Profile not recorded**.

## Correct historical profile | save
1. Choose **Signal Discovery → Combined report**. Select the morning and find the receiver session by its name and start time.
2. Click **Correct historical profile…** beside the recorded setup. Type an antenna or location name, or pick an existing name from the adjacent menu. Each field left blank keeps the original value of that field on each record.
3. Choose **Review changes**. Check the receiver, dates, replacement labels and linked counts. **Apply correction** updates this session’s report, the combined text report and the remaining linked training samples, journal entries and reception history. **Open backup** reveals the original files in Finder.

Only completed legacy Signal Discovery timers can be corrected. Wait for outstanding saves to finish. If a review changes after the preview, check the updated records and try again. Deleted records stay deleted. Older recordings without a session link keep their original labels.

The correction preserves review decisions, media, hardware ports and saved coordinates. A location change can regroup earlier observations in Insights. To change the profile used for future captures, choose it separately in **Insights → Profiles**.

# bookmarks | Bookmarks
@keywords: Insights create save trace frequency signal note bookmark vs watch waterfall journal recently lost
@related: live, watchlist, idJournal, logbook

Keep a signal you want to investigate later. A bookmark saves an observation on this Mac. **Watch** alerts you when a frequency becomes active in the monitored range.

## Create a bookmark | save
1. Open **Signal Discovery → Live** and select a current or recently lost signal.
2. Choose **Bookmark** beside the small waterfall and reception score.
3. Give the observation a name, set the identification status, add notes and choose **Save**.

Skywave keeps the trace, strength history, frequency, receiver and setup in the Signal Journal. To save audio, use **Record 10 s** separately while the signal is live on the dial.

## Find and review a trace | listen
Open **Insights → Bookmarks**. Search by frequency, setup, receiver, title or note. Clear the search if the list is empty. **Review → Open & Compare** opens the saved observation in Signal ID.

## Return to the frequency | tune
**Tune** uses the saved frequency and listening mode on the selected SDR. Select that receiver in Receiver Desk and pause any monitoring plan using it. The station may have gone off air since you saved it.

# patterns | Patterns and return times
@keywords: Insights recurring signals prediction return times repeat schedule 30 minutes UTC new frequencies learning missing
@related: watchlist, alerts, profiles, compare

**Insights → Patterns** estimates when a frequency might become active again at the selected location. Different stations can share that frequency.

## Read a prediction | listen
**Next likely 30-minute window** shows the next start of the most frequently observed half hour in UTC. **Days seen** counts separate UTC dates for that window. Choose **Refresh** to include new observations.

## Why is it still learning?
Keep the frequency in range with **Detect Signals** on. A group needs at least three detections in the same half hour on each of two or more UTC dates at this location. Multiple receivers on one date still count as one day. Local history covers up to 35 days.

## Watch a recurring signal | background
Choose **Watch** to add the frequency to this receiver’s Watchlist and enable detection. Keep the frequency in your capture when the predicted window begins. Skywave leaves the dial where it is.

## Get alerts for new frequencies | background
Enable **Alert me to new frequencies at this location**. Groups new to the retained history show **NEW** for five minutes. An alert requires three seconds of activity. Watch and schedule alerts take priority. See **Alerts & saves** for recent alerts.

# compare | Compare reception
@keywords: Insights compare antennas day yesterday last week overnight settings strength signal activity percentage samples
@related: profiles, history, patterns, overnight

Use **Insights → Compare** to find frequencies you received more often or more strongly with a different antenna, receiver or listening period.

## Compare two antennas | listen
1. Save each antenna under **Profiles**. Monitor the same range in the same listening mode with each setup.
2. Choose **Refresh** in Compare. Select one setup and UTC day or session under **A**, then another under **B**.
3. Review the coverage and settings above the list. Keep gain, detection choices and time of day similar for a fair comparison.

## Read activity and strength
The largest differences in activity appear first. A reading of **25% · +8 dB** means Skywave saw the frequency in a quarter of the monitored samples and its peak averaged 8 dB above the noise floor when visible. Hover over a value for the sample count.

A dash means strength is unavailable. Older archived reports can supply approximate activity from monitored time alone.

## Why is the list empty?
Clear the frequency or mode search. Both periods must cover the frequency in the same mode, and at least one must contain a detection. If you have only one period, monitor on another UTC day or with another setup, then refresh.

# filters | Filters and interference
@keywords: Insights ignore stop ignoring unignore restore undo hide unhide missing frequency blacklist exclusion noise fingerprint suppress interference always show
@related: live, profiles, explorer, watchlist

**Insights → Filters** controls what Signal Discovery reports on this SDR at the current location. The raw spectrum and manual tuning remain available.

## Ignore a frequency or range | save
Enter a single frequency in **Start or single MHz** and leave the end blank. For a range, enter both endpoints in ascending order. Use 0.001 to 2000 MHz and choose **Add exclusion**. You can also select a signal in **Live** and choose **Ignore…**.

An exclusion takes effect immediately. It suppresses new detections, watch alerts, automatic saves and report entries, even for watched frequencies.

## Undo Ignore | save
Find the excluded frequency under **Frequency blacklist** and choose **Restore**. Check for overlapping exclusions.

## Hide likely interference | save
**Noise fingerprints** looks for steady, narrow peaks on this receiver, antenna and location. Candidates need at least 90% presence with little variation in two half-hour periods of at least 120 samples each.

**Hide likely interference** hides narrow peaks within 6 dB of their learned level. Watches, known references and schedule or directory matches stay visible. A steady carrier can be a real station.

Use **Always show** to protect a candidate from the learned filter. **Use filter** reverses that choice. Explicit exclusions still apply.

# bestBets | Shortwave best bets
@keywords: Live only empty blank missing no matching carriers signals no results nothing showing up broadcasts HFCC stations rank schedule hunting tune confidence
@related: carriers, arrivals, nextHour, worldMap, shortwaveGuide, logbook

Open **Signal Discovery → Shortwave → Best bets** to see broadcasts scheduled now. Choose **Update HFCC** while online to cache the schedule. **Refresh** recalculates recommendations using the loaded data.

## Why is Live only empty?
**Live** shows detections across the monitored spectrum. **Live only** here requires a carrier within 1 kHz of a current broadcast listing. Several detections can produce zero matching stations.

1. Start **Shortwave AM** in Receiver Desk. Enable **Detect Signals** and **Shortwave Hunting Mode** in Signal Discovery.
2. Clear the search and check that the station frequency is in your monitored range.
3. Look in **Carriers** for other detections, or turn off **Live only** to browse scheduled stations.

Best bets keeps recently lost matches during **Live → Persistence**. Their last-seen time appears in orange. World map uses only current detections for live matches.

## Read the ranking | listen
Select a listing to see its airtime, languages and estimated path. Live matches rank first by strength above noise. Other clues include transmitter power, distance, daylight and past activity during this UTC hour on this setup.

**Reception confidence** reflects strength, stability, duration, path and past activity. Several broadcasters can share one carrier. Listen for a station announcement before confirming a name.

## Tune to a broadcast | tune
**Tune** changes the receiver to the scheduled frequency. An AM listening option lets you hear some signals that need another decoder. Finish recordings, Signal ID analysis and timed monitoring before retuning.

## Save a discovery | save
**Log DX…** starts a journal entry with a waterfall trace. **Record 10 s** needs a live signal on the dial. Review the recording later under **DX logbook → From journal**.

# carriers | Shortwave carriers
@keywords: shortwave unmatched near matches frequency offset carrier weak signal missing station HFCC interference
@related: bestBets, bookmarks, live, signalID

**Shortwave → Carriers** shows detected shortwave peaks outside the 1 kHz schedule match window. Use this view when a signal appears on Live without a corresponding station in Best bets.

## Interpret an offset | listen
- **All** includes both near and unmatched carriers.
- **Near matches** are more than 1 kHz and up to 3 kHz from a scheduled broadcast. An offset of +1500 Hz puts the measured peak 1.5 kHz above the listing.
- **Unmatched** means there is no nearby active listing in the loaded schedule.

A nearby peak may be unrelated interference. Near matches do not trigger station arrival alerts.

## Investigate the peak | tune
**Tune** sets Shortwave AM to the measured carrier frequency. Check the offset before tuning if you intended to hear the scheduled broadcast.

## Save a trace | save
**Bookmark** leaves the dial where it is and opens the editor for notes. Choose **Save**, then review the trace later under **Insights → Bookmarks**.

## Why are there no carriers?
Choose **All**. Check for live Shortwave AM reception with **Detect Signals** and **Shortwave Hunting Mode** enabled. Update HFCC while online. Carriers matching a current listing appear in **Best bets**.

# nextHour | Next hour
@keywords: shortwave next hour upcoming start scheduled future station reminder tune now airtime UTC
@related: arrivals, bestBets, shortwaveGuide

**Shortwave → Next hour** lists HFCC broadcasts scheduled to begin within the next 60 minutes, including starts across midnight UTC. Check **Best bets** for broadcasts already in progress.

## Find an upcoming broadcast | listen
Search by broadcaster, country, transmitter site, language or frequency in kHz. Check the countdown beside the frequency and the UTC airtime under the name. If the list is empty, clear the search or choose **Update HFCC** while online.

## Add to arrivals | save
Add the broadcaster to this receiver’s arrival list. **On arrival list** means it is already included. Open **Best bets → Arrivals** to enable station alerts and restrict them to your selected broadcasters.

An alert requires a carrier in the monitored range. Adding a name leaves tuning unchanged and schedules no automatic retune.

## Tune now | tune
Move the receiver immediately to the scheduled frequency. You may hear silence before airtime. Check Best bets after the start for a carrier match.

# worldMap | Shortwave world map
@keywords: shortwave map transmitter coordinates path location gray grey line terminator daylight twilight distance zoom pins missing
@related: bestBets, explorer, profiles, arrivals

**Shortwave → World map** plots scheduled transmitter sites with known coordinates. The map and cached schedule work offline.

## Find a station | listen
Select a marker or choose **Show on map** from Best bets. Use the site menu when several listings share a transmitter and zoom to 2× or 4× around the selection. Selecting a marker leaves the dial unchanged. **Tune** moves the receiver.

## Read the colors
- Mint marks a site with a live carrier match. Purple marks a scheduled site. An orange ring marks your selection.
- The shaded region is night. The orange boundary is the gray line between day and night.
- Apply your location in **Explorer** to see the receiver and path. A cyan path turns orange when the Sun is within 6° of the horizon at both ends. This suggests a time to listen. Reception still depends on conditions.

## Why is a listing missing?
The map needs transmitter coordinates. **Live only** here also needs a current match. Recently lost signals can remain in Best bets. Both views share the search and Live only setting. Clear the search or update HFCC to check for newer site data.

# history | Shortwave history
@keywords: shortwave history strongest hour reception propagation bands 1 MHz UTC samples confirmed countries readability
@related: profiles, compare, patterns, logbook

Open **Shortwave → History** to decide which band and UTC hour to try next. Check the setup name above the charts before comparing results.

## Read the rankings | listen
**Frequency bands** groups detections into 1 MHz slices. **Hours** groups them by UTC hour. Both rank by average strength above the noise floor for Shortwave AM on this receiver and setup over up to 35 days.

Each visible channel adds a sample, so several signals can contribute in the same second. Compare the sample count and number of UTC days alongside the strength. A strong result on one day may be hard to repeat.

## Why are the charts empty?
Check **Insights → Profiles**. Monitor Shortwave AM with detection on. Only channels seen at least three times in a half-hour observation window contribute. Choose **Refresh** to update the rankings.

## Confirmed countries
This column uses DX logbook entries across all setups and dates. Its score is your average readability rating out of five. Include the transmitter country when confirming an entry to count it here.

# logbook | DX logbook
@keywords: shortwave DX logbook confirmed station country log DX journal recording readability save disabled
@related: bestBets, bookmarks, idJournal, history

**Shortwave → DX logbook** collects distant stations you have verified across all receivers. Each entry belongs to the local Signal Journal.

## Confirm a station | save
1. On a match in **Best bets**, choose **Log DX…**. For an existing bookmark or recording, choose **DX logbook → From journal → Log DX…**.
2. Check the station name against what you heard. Correct any schedule suggestions and enter the transmitter country and optional site.
3. Keep **Include in DX logbook** selected. Rate readability from 1 for unintelligible to 5 for perfectly clear. Choose **Confirmed**, then **Save**.

## Why is Save disabled?
Enter a name. A DX entry requires **Confirmed**. If the identity is uncertain, clear **Include in DX logbook** and save the observation with your notes for later review.

## Find a recording | listen
Clear the search and choose **From journal** for eligible entries awaiting confirmation. **Log DX…** from Best bets saves a trace. For audio, use **Record 10 s** on a live, tuned signal first.

## Correct an entry
Open **Confirmed DX → Review** and edit the journal entry. Clearing **Include in DX logbook** keeps the observation. Deleting the journal entry removes its saved media too.

# arrivals | Station arrivals
@keywords: shortwave station arrivals broadcaster notifications alarm no alerts bell silent sound selected only radio
@related: nextHour, bestBets, alerts, watchlist

Open **Arrivals** in **Shortwave → Best bets** or **World map** to get an alert when a scheduled carrier appears in this receiver’s monitored range.

## Follow selected broadcasters | background
1. Select a listing and choose **Add broadcaster to arrival list**, or use **Add to arrivals** under **Next hour**.
2. In **Arrivals**, enable **Alert when a scheduled carrier appears** and **Selected broadcasters only**. Use **Remove** to drop a name.
3. Enable **Play a sound for alerts** if desired. Read matches under **Alerts & saves**.

## Why was there no alert?
Check **Shortwave AM**, **Detect Signals**, **Shortwave Hunting Mode** and the loaded HFCC schedule. The carrier must appear in your capture for at least a second. A minute of absence resets the alert. Near matches and recently lost signals cannot trigger it.

An empty selection silences station alerts when **Selected broadcasters only** is enabled. Watchlist alerts work independently. Adding a broadcaster leaves the dial unchanged.

# shortwaveGuide | Shortwave Guide
@keywords: HFCC shortwave guide airtime schedule download cache offline language region CIRAF zones on air now tuned frequency
@related: bestBets, nextHour, worldMap, idSchedule

Choose **Guide** in Best bets or World map to browse the international broadcast schedule. The public HFCC listings describe planned airtimes in UTC. They cannot confirm local reception.

## Find a broadcast | listen
- **On Air Now** shows broadcasts scheduled at the current UTC time.
- **Tuned Frequency** uses the running Receiver Desk dial and exact frequency. It includes listings with future airtime. Check each row for **Scheduled now**.
- Search by broadcaster, site or kHz. Choose a language or intended coverage area under **Target region**. The **Zone map** link opens the online reference for CIRAF region numbers.

## Prepare for offline use | save
Choose **Refresh Schedule** while online. Check the HFCC season and download date at the bottom. The guide tries to refresh an older schedule when opened. If the update fails, you can use the copy still cached on this Mac.

## Tune from the guide | tune
**Tune** changes the frequency and listening mode in Receiver Desk. Connect an available SDR first. A **Digital** label means that broadcast needs a separate decoder. If no rows appear, switch to **On Air Now**, clear the search and choose **All** and **All zones**.
