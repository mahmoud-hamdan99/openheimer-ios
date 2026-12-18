# Using Openheimer

## 1. Pair your phone with the car (once, about 1 minute)

Stand next to the car with **a Tesla key card** in your hand. The car must already be unlocked or awake.

1. Open Openheimer and enter:
   - **VIN**: shown in the Tesla app, at the bottom of the windshield, or under *Controls → Software* on the car's screen. It never leaves your phone.
   - **Steering side**: left-hand drive for most countries, right-hand drive for the UK, Ireland, Australia, Japan and others. This decides which physical door "front left" means, so get it right.
   - A nickname (optional).
2. Tap **Pair**. The app:
   - creates a key in the iPhone's Secure Enclave;
   - finds the car over Bluetooth;
   - sends a pairing request as a **Driver** key. Owner is available as an option, but isn't needed for doors.
3. The car's screen asks you to tap a key card. **Tap your key card on the console card reader** behind the cupholders, then confirm on the screen.
4. Openheimer detects the new key within a few seconds and shows **Paired**.

To remove the phone key later, either:

- in the app, go to *Settings → Forget vehicle & delete key*, then delete the key in the car under *Controls → Locks* (the phone key is listed by its name);
- or delete it in the car only. The app then reports that the key isn't recognised.

## 2. Open a door in the app

1. Tap a door on the car, or one of the four buttons.
2. **Press and hold** *Hold to open* until the ring fills.
3. Watch the result:

| Result | Meaning |
|---|---|
| **Door is open** | The car reported the door open afterwards. |
| **Already open** | The door was already open, so nothing was sent. |
| **Command accepted** | The car accepted the command but didn't report the door as open within about 2.5 s. Look at the door. |
| **Refused** (with a reason) | The car said no, for example not in Park, unlatch failed or busy. Nothing happened. |
| **Not sent** (with a reason) | The app stopped before sending: Bluetooth off, car not found, Park not verified, and so on. |
| **Uncertain** | The connection dropped after sending. The door **may** have opened. The app never retries automatically, so check the door. |

## 3. Siri and Shortcuts

Built-in phrases work immediately after install. Apple requires that they contain the app name:

- "Hey Siri, open the front left door with Openheimer"
- the same for *front right*, *rear left* and *rear right*
- "Hey Siri, check my doors with Openheimer" (read-only status)

**For exactly "Hey Siri, open the front left door"** (about 1 minute):

1. Open **Shortcuts → +**.
2. Add the action **Openheimer → Open Front Left Door**.
3. Name the shortcut exactly **Open the front left door**.
4. Repeat for the other three doors.

Siri runs a personal shortcut when you say its name. *Settings → Siri & Shortcuts* in Openheimer shows the same steps.

**Every Siri or Shortcuts door command:**

- requires the iPhone to be **unlocked**;
- asks **"Open the front left door?"** and waits for your yes;
- runs without opening the app;
- connects, verifies Park, sends one command and checks the result;
- **says honestly** if it failed or the result is uncertain.

There is a time limit of about 25 s; if the car is asleep and slow to wake, Siri reports a failure.

Siri can only reach the car in the background after the app has connected to it once in the foreground, because iOS needs the remembered Bluetooth device.

## 4. Troubleshooting

| Symptom | Try |
|---|---|
| "Car not found" | Get within a few metres of the car. Make sure no more than 2 other phone keys are actively connected, because the car allows only about 3 Bluetooth connections. Toggle Bluetooth off and on. |
| "Key not recognised" | The key was removed from the car, or the app was reinstalled. *Settings → Forget vehicle & delete key*, then pair again. |
| "Park could not be verified" | The car often reports "gear: inactive" while parked and asleep. Press the brake once, or enable *Settings → Accept inactive gear when stationary*. Understand what that setting does before enabling it. |
| Door shows "Command accepted" but didn't open | That door may not support Bluetooth unlatch on your firmware. Note it in the test plan below. |
| Siri says the app isn't available | Open Openheimer once after installing or updating. Check that the app hasn't expired in SideStore (see INSTALL.md § E). |
| App won't open at all | The 7-day signature expired. Refresh in SideStore (INSTALL.md § E/G). |

*Settings → Diagnostics* shows the last 200 protocol events. It contains no keys and shows a masked VIN.

## Vehicle test plan

Nothing below has been tried yet. Do it with the car **in Park, in a safe spot, with nobody next to the doors**, and record each result.

| # | Test | Expected | Result |
|---|---|---|---|
| 1 | Pair (Driver role) with key card tap | "Paired", and the key is listed in *Controls → Locks* | |
| 2 | Status refresh with the car locked and asleep | Lock and door states shown. The car is **not** woken. | |
| 3 | Front left (driver) door, car unlocked, P | Door is open | |
| 4 | Front right door | Door is open, or a clear refusal | |
| 5 | Rear left door | Door is open, or a clear refusal | |
| 6 | Rear right door | Door is open, or a clear refusal | |
| 7 | Any door with the **car locked** | Note what the car does | |
| 8 | Any door with the car asleep for more than 15 min | Wakes, verifies P, opens; or a clear "Park could not be verified" | |
| 9 | Any door in **D** with your foot on the brake | **Refused / Not sent: not in Park**. Nothing opens. | |
| 10 | Hold the button twice quickly | Second command blocked ("in progress" or cooldown) | |
| 11 | Siri: "open the front left door with Openheimer", phone unlocked | Confirmation, then the result spoken | |
| 12 | The same with the phone **locked** | iOS asks you to unlock first | |
| 13 | Personal shortcut "Open the front left door" | As in test 11 | |
| 14 | Walk away mid-command | "Uncertain" or "Not sent", and **no automatic retry** | |
| 15 | After a SideStore refresh: open any door | Still paired (key survived re-signing) | |
