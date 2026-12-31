# How to build a customer APK

One customer = one dataset = one APK, with the voter data **encrypted inside it**.
The customer and all their booth workers install the same APK and log in with the same
mobile number and password. Everything is built on this Windows PC with one command.

## Vidhan Sabha (one AC, up to 8-10 lakh voters)

1. Put all Excel or CSV files of the AC in one folder (the Vidhan Sabha Excel with ACNO, PARTNO, SRNO, VID, MVNAME ..., or the columns of the ward Excel).
2. `py -3 tools/ac_to_db.py --ac 40 --name "अमरोहा" D:\AC40` -> `UP-VS-2027-AC-040_v1.db` and an `_issues.csv`.
   The state is Uttar Pradesh unless you say so: `--state UK` (Uttarakhand, Hindi) or `--state PB` (Punjab,
   Punjabi). It is part of the dataset id, so AC 40 of UP and AC 40 of Punjab are never mixed up.
   Election names, slip header and dataset prefixes are at the top of `ac_to_db.py`.
3. Upload that `.db` in the web builder and generate the APK as usual.

Use the `--version 2` option for corrected data. The APK is about 40 MB for 5 lakh voters. The phone needs
about 3-4 times that free (the app makes its search indexes once, at the first login).

## App language: English + Hindi, or English + Punjabi

Every app shows English and ONE mother tongue. Choose it in the web builder ("App language", preselected from
the names in the `.db`, with a warning when your choice does not match) or as `"language": "hi"` or `"pa"` in
`customer_input.json`. Without it the app is Hindi, so old customer folders keep working.

- For Punjab the `*_hi` columns hold the names in Punjabi letters (Gurmukhi); the column names do not change.
  Ward: `py -3 tools/excel_to_db.py Ward.xlsx --lang pa`. AC: `ac_to_db.py --state PB`.
- The build puts the labels and the gender / relation words of the chosen language into the encrypted copy. Your
  own `data.db` is not changed.
- Optional Excel column for the booth name in English: `Polling Station English` (`polling_station_en` in the file).
  It is printed on English slips; without it they show the booth name you have.
- The worker chooses the **slip language** on the slip screen or in the printer settings (mother tongue at first).

## New PC? Start here

Download the repo, double-click **`setup_builder.bat`** (installs and checks Flutter, the Android SDK,
Java 17, Python and the signing key; the internet is needed only for this), then
**`start_builder.bat`**. Full steps and troubleshooting: `SETUP_NEW_PC.md`. The builder page opens
with a *System check*; **Generate APK stays off until everything is green**.

## Using the web builder (no terminal)

Instead of editing JSON files, you can use one local web page.

1. One-time: run `setup_builder.bat` (see above; it also installs the Python packages).
2. Double-click **`start_builder.bat`** in the project folder. A black window opens and your
   browser opens the page. Closing the black window stops the builder.
3. Fill the form:
   - **Name, code, app label.** The code is filled from the name (letters, numbers, `_`) and
     can be edited. A long app label shows a warning.
   - **App language.** English + Hindi or English + Punjabi (see "App language" above).
   - **Login.** A strong password is generated for you (**Generate new** makes another;
     **Show** reveals it; you may type your own: 10+ characters, letters and numbers).
   - **Look.** Two photos and a colour:
     - **Photo 1 - Splash screen** (optional): shown full screen for about 3 seconds (2 s plus fades) every time the
       app opens. A phone-shaped preview (9:19.5) with a **Fill / Fit** toggle shows exactly how
       it will look. Use a portrait image, ideally 1080x1920. Empty = no splash screen.
     - **Photo 2 - Login photo** (required): shown as a large square with rounded corners on the
       login screen (a small mock of the login screen is the preview); also the app bar logo, the
       slip logo and the launcher icon.
     - **Colour** (picker or the Saffron / Green / Blue / Red / Purple presets).
   - **Voter data.** Choose the ward `.db` file made by `tools/excel_to_db.py`. The page checks it
     at once: valid, or a plain error (a file in another format lists the missing columns), then
     dataset name, id, version, **ward, voter count, parts, booths, families** and the **first 5
     voters** (Hindi + English name, relation, age, house no, part / serial). Check that this is
     the right ward.
   - **Slip text** is optional and prefilled from the data; if you change it, the new text is
     written into the encrypted copy only.
4. Tick **"I checked this is the correct data for this customer"**. Only then does
   **Generate APK** switch on.
5. Generate. The page shows "Step x of 5" while the same build as `build_customer.ps1` runs
   (encrypt, verify, build, check the APK for leaks, clean up). One build at a time. If it
   fails, the page shows the reason; nothing is left behind, and you upload the `.db` again.
6. When it is done: **Download APK**, and the customer's **mobile and password with Copy
   buttons**. Both are also saved as before (`customers\<CODE>\credentials.txt`,
   `releases\<CODE>\`).

**Rebuilding an existing customer.** The page notices that the customer code exists and asks **"Customer exists -
overwrite and rebuild?"** before it builds.

- When the mobile number is the saved one, **"Keep this customer's existing password"** is ticked by itself. Leave it:
  the workers log in once with the same password, and their "Voted" marks and added mobile numbers stay.
- If you untick it, use another password or change the mobile number, a red warning appears: **"Workers will lose all
  Voted marks and added mobile numbers on their phones."** Generate works only after you tick **"I understand, build
  it anyway"**. The page does not tick "Keep ..." again for that customer after you unticked it. Typing exactly
  the old password is no change, so there is no warning.
- The same red warning appears when the uploaded file is **another dataset** (another `dataset_id`, for example another
  ward or AC) than the customer has now: the app erases marks and numbers of another dataset. A **new version of the
  same dataset** (same `dataset_id`, `--version 2`) gives no warning. "Now" means the last finished build. For another
  ward or AC it is usually better to use another customer code.
- The version goes on: v1, v2, v3 ... If `.build_number` is missing or too low, the page continues after the highest
  APK in `releases\<CODE>\`, so an older APK is never overwritten.
- The builder itself checks this too, not only the page. If a customer folder has no saved login
  (`credentials.txt`), it cannot know that the login stays the same, so it warns as well.
- `build_customer.ps1` on the command line does **not** ask: `-GeneratePassword`, or another `password` or `mobile` in
  `customer_input.json`, or another dataset in `data.db`, has the same effect on the phones. It also counts only with
  `.build_number`, without looking into `releases\`.

Safety of the page itself:

- It listens on `127.0.0.1` only, so no other device or network can reach it. Requests with a
  foreign `Host` header, or without the random token that only the page served by this
  process knows, are refused.
- It works fully offline: no CDN, all CSS/JS is local.
- Uploads are streamed to disk (logo up to 10 MB, `.db` up to 2 GB) under fixed file names,
  first into `customers\.staging\<random>\` (so a half-finished form never touches an
  existing customer) and then into `customers\<CODE>\` when the build starts. Old unused
  staging folders are deleted when the builder starts.
- The password is only in the form and in memory: never in a URL, a log line, cookies or
  browser storage; the build is started with `-HidePassword` so it is not printed in logs.
- Every check and the build itself are the existing code (`encrypt_db.py`,
  `customer_build.py`, `build_customer.ps1`); the page does not duplicate them.

## 1. One-time setup

```powershell
py -3 -m pip install sqlcipher3-wheels pillow
```

- `sqlcipher3-wheels` encrypts the database (SQLCipher 4, same format the app reads).
- `pillow` checks, shrinks and cleans the logo and makes the launcher icon.
- Use `py -3`, not `python` (on this PC `python` is a different install without pip).
- Flutter must work (`flutter doctor`) and `android\key.properties` must point to your
  release keystore. The build **refuses** to run without it: an APK signed with the debug
  key must never go to a customer.

## 2. Make the customer folder

```
customers\
  RAMKUMAR\                  <- the customer code (letters, digits, - and _)
    customer_input.json
    data.db                  <- plain SQLite made from Excel (see below)
    candidate_photo.jpg      <- photo 2: login photo / logo (optional)
    banner.jpg               <- photo 1: full-screen splash image (optional)
```

`customers\`, `releases\` and `credentials.txt` are git-ignored. Never commit them.

### customer_input.json

```json
{
  "customer_code": "RAMKUMAR",
  "display_name": "श्री राम कुमार",
  "mobile": "+91 98765 43210",
  "password": "",
  "app_label": "Ram Kumar Sarthi",
  "photo2": "candidate_photo.jpg",
  "photo1": "banner.jpg",
  "photo1_fit": "fill",
  "theme_color": "#FF9933",
  "validity_months": 3
}
```

| Field | Required | Meaning |
|---|---|---|
| `customer_code` | yes | Must equal the folder name. |
| `display_name` | yes | Shown on the login screen and in the app bar (max 80 characters). |
| `mobile` | yes | Login mobile number. Typed as `+91 98765 43210`, `098765 43210` or `9876543210`: all become the same 10 digits. |
| `password` | no | Min. 10 characters with letters **and** numbers; weak ones are refused. Leave empty or write `"generate"` to get a strong random 16-character password. |
| `app_label` | no | Name under the app icon (max 30 characters, no `< > & " ' \`). Default `ElecSarthi`. |
| `photo2` | no | The login photo / logo: PNG or JPG **inside the customer folder**. Without it the app shows a coloured circle with the first letter of the name and keeps the default icon. Old folders may still say `"logo"`; it works the same (`photo2` wins if both exist). Max 1024 px, about 300 KB. |
| `photo1` | no | The full-screen splash image (PNG or JPG in the customer folder), shown for about 3 seconds (fade in, 2 s, crossfade) at every start. Resized to max 1920 px on the long side, under about 600 KB, GPS/EXIF removed. Without it there is no splash. |
| `photo1_fit` | no | `"fill"` (default: covers the screen, edges may be cropped) or `"fit"` (whole image visible, the rest in the theme colour). |
| `slip_party`, `slip_election`, `slip_leader_name`, `slip_vote_time`, `slip_title`, `slip_footer` | no | The slip design texts (see "Slip design" below). Empty or missing = that part is left off the slip. `slip_title` defaults to `Voter Slip`; `slip_vote_time` may have two lines (`\n`). |
| `slip_leader_photo`, `slip_symbol` | no | PNG or JPG inside the customer folder: the leader photo (max 800 px, about 200 KB) and the party symbol (max 600 px, about 150 KB). Checked by content, GPS/EXIF removed. |
| `validity_months` or `valid_until` | **yes** (one of them) | How long the app works: `validity_months` = 1, 2, 3, 6 ... calendar months from today (IST), or `valid_until` = the last valid day as `YYYY-MM-DD` (today or later, at most 5 years). The app stops at **23:59:59 IST** on that day. Without either, the build stops. See "Validity and renewal" below. |
| `language` | no | The mother tongue of the app: `"hi"` (default) or `"pa"`. English is always there. |
| `slip_party_en`, `slip_election_en`, `slip_leader_name_en`, `slip_vote_time_en`, `slip_title_en`, `slip_footer_en` | no | The same slip texts for the English slip. Empty = the text without `_en` is printed. |
| `theme_color` | no | Hex colour, e.g. `#FF9933`. Missing = default indigo `#3949AB`. A wrong value (e.g. `blue`) stops the build. |

### data.db (one ward)

**The workflow is: Excel (ONE ward) -> `tools/excel_to_db.py` -> one `.db` -> web builder -> APK.**

```
py -3 -m pip install openpyxl                       (once)
py -3 tools/excel_to_db.py Ward28.xlsx              -> CHD-MC-2026-WARD-28_v1.db
py -3 tools/excel_to_db.py Ward28.xlsx --version 2  -> ..._v2.db (corrected data, same ward)
```

The Excel file needs one ward only (first sheet, first row = headers: `MunWard, PARTNO, MunPSNO,
MunPoolingStation, SRNO, VOTERID, VFNAME, EVFNAME, RFNAME, ERFNAME, RELATION, HOUSENO, AGE, GENDER,
SECTION, Main Town or Village, Police Station, Tehsil, District, Pin code`, optional `Mobile`).
The converter cleans the OCR text, writes the file next to the Excel file and an `_issues.csv` with
everything it fixed or flagged - read it. Set the election name, header, footer and WhatsApp greeting
at the top of `excel_to_db.py`. Upload the `.db` in the web builder (or put it in the customer
folder as `data.db`); the builder encrypts it - never encrypt it yourself. One APK = one ward
(about 5,000-30,000 voters). Any other format is refused with the list of missing columns.

**Table `voters`** - one row per voter, already sorted by `part_no, serial_no` (the app shows them in
that order). Every column below must exist; extra columns are ignored.

| Column | Hindi label | In the app |
|---|---|---|
| `id` | | primary key |
| `name_hi` / `name_en` | मतदाता का नाम / Voter Name | list title + English subtitle; detail; searched (English any case); slip "Name" |
| `relation_type` / `relation_type_en` | संबंध | detail as `पति / Husband : राम कुमार (RAM KUMAR)` |
| `relative_name_hi` / `relative_name_en` | पिता/पति/माता का नाम | list; detail; searched; slip "Relative Name" |
| `age` (may be empty) | आयु | list; detail; age-group filter; slip "Age" |
| `gender` / `gender_en` | लिंग | filter (Hindi); detail `महिला / Female`; slip "Sex" prints the English one |
| `house_no` | मकान नं. | list; detail; searched; slip "House No" |
| `voter_id` (unique) | वोटर ID (EPIC) | detail; searched (exact, then prefix); slip "Id Card"; **key of the mobile numbers added on the phone** |
| `ward_no` | वार्ड नं. | app bar "वार्ड 28"; detail; slip "Ward No" |
| `part_no` | भाग संख्या | list "भाग P / क्रम S"; filter; detail |
| `serial_no` | क्रम संख्या | list; detail; slip "Voter Serial No" |
| `ps_no` | मतदान केंद्र संख्या | booth filter (shown with the polling station name); detail; slip "Booth No" |
| `polling_station` | मतदान केंद्र | detail `30 — SCHOOL...`; slip "Booth" |
| `section` | अनुभाग | filter; detail |
| `town`, `police_station`, `tehsil`, `district`, `pin_code` | शहर / गाँव, पुलिस थाना, तहसील, जिला, पिन कोड | detail (Address) |
| `family_id` (may be empty) | परिवार ID | the Family button / screen; hidden in the detail |
| `mobile` (10 digits, usually empty) | मोबाइल | detail Mobile row; "Has mobile number" filter; WhatsApp. Workers can add / correct numbers on the phone |

Indexes written by the converter: `(part_no, serial_no)`, `ps_no`, `section`, `gender`, `house_no`,
`voter_id` (unique), `family_id`.

**Table `app_config`** - one row per column: `column_name, label, slip_label, show_in_list,
show_in_detail, searchable, filterable, printable, sort_order`. The app follows these flags (the
converter writes the defaults: list = names, relative, age, house, part, serial; searchable = the 4
names, house, voter ID - keep it to 3-6 columns; filterable = part, booth, section, gender;
printable = Name, Relative Name, Age, Sex, House No, Id Card, Ward No, Voter Serial No, Booth No,
Booth). `label` is the text in the app (Hindi), `slip_label` the text on the printed slip and in the
WhatsApp text (empty = `label`). The slip prints the `printable` columns in `sort_order`.

**Table `app_meta`** - key / value: `dataset_id` (fixed for this ward, never reused for other data),
`dataset_name`, `dataset_version` (raise it when you send updated data), `election_type`, `ward_no`,
`title_column` (`name_hi`), `subtitle_column` (`name_en`), `family_column` (`family_id`),
`mobile_column` (`mobile`), `slip_header`, `slip_footer`, `whatsapp_greeting`, `voter_count`,
`created_on`.

### Mobile numbers and WhatsApp slips

If the voters already have phone numbers, put them in the `mobile` column of `voters` (10 digits).
The voter is identified by the `voter_id` (EPIC) column.

Workers can also add or correct a number on the phone ("Add mobile number" on the voter page).
Those numbers are kept encrypted on that phone only, tied to the voter ID (EPIC), so they survive
APK updates (when the worker logs in again with the same password). They are erased when
another customer's APK is installed. They can never be exported. Numbers in the data can be
overridden on the phone but not deleted.

"WhatsApp Slip" opens WhatsApp (or WhatsApp Business) in that voter's chat, whether the
number is saved in the phone's contacts or not. The first time it types a greeting (set
`whatsapp_greeting` in `app_meta`, default "नमस्ते 🙏 आपकी मतदाता पर्ची"), and a few seconds
later the slip image follows by itself (or when the worker returns to the app, or text
only: the worker picks the mode and the delay in the Printer settings screen). The worker
taps Send each time; the app sends nothing and still has no internet permission. After the
first time the chat is marked "opened" and the image goes in one step. "Send slip image
again" repeats the image.

## 3. Build

```powershell
.\tools\build_customer.ps1 -Customer RAMKUMAR
```

It takes a few minutes. What it does, and stops on the first failure:

1. Checks `customer_input.json` and that `data.db` is valid SQLite with the 3 tables, a
   `dataset_id`, and at least one voter.
2. Refuses weak passwords. With no password it generates one (or **reuses the one in
   `credentials.txt`** for a rebuild, so the customer's login does not change).
3. Makes a random salt, derives the key exactly as the app does (PBKDF2-SHA256, 200,000
   rounds) and encrypts `data.db` with SQLCipher 4.
4. **Verifies** the encrypted copy: it opens with the key, has the same rows as the
   original, fails with a wrong key, does not start with the `SQLite format 3` header, and
   none of its text is readable in the raw bytes.
5. Empties `assets\bundled\` and copies in **only** `dataset.enc`, `customer.json` (salt,
   name, dataset id/version/name, colour, photo file names and fit: no password), the processed
   photo2 (max 1024 px, under about 300 KB) and photo1 (max 1920 px, under about 600 KB); EXIF/GPS
   is removed from both. It also creates the launcher
   icon from the logo and sets the app label.
6. Raises this customer's build number (v1, v2, ...; app version `1.0.<n>`) and runs
   `flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build\symbols\<CODE>`.
7. Opens **every** APK as a zip and checks that the bundled database is the verified
   encrypted copy, that plain `sqlite3` cannot open it, that the customer's login does,
   that the password and the derived key appear in no file at all, that no plain database
   is anywhere in the APK, and that the APK does not ask for the INTERNET permission.
8. Copies the arm64-v8a APK to `releases\<CODE>\ElecSarthi_<CODE>_v<n>.apk` and the 32-bit APK
   next to it as `ElecSarthi_<CODE>_v<n>_32bit.apk` (see "Old phones (32-bit)").
9. Empties `assets\bundled\`, removes the per-customer settings and restores the default
   launcher icons, **even if the build failed**.
10. Prints a summary (customer, mobile, dataset, voters, logo, colour, APK path and size)
    and the login.

If a build is ever interrupted (power cut, Ctrl+C): `.\tools\build_customer.ps1 -Clean`.

### The login (give it to the agent)

The summary prints the mobile number and password, and they are saved in
`customers\<CODE>\credentials.txt`. To force a brand-new password:
`.\tools\build_customer.ps1 -Customer RAMKUMAR -GeneratePassword` (the workers then lose their "Voted" marks and
added mobile numbers).

## Slip design and printing slips

### Slip design (web builder, section 5)

Every slip has the same layout, black on white, 384 px wide (one dot per pixel on a 58 mm printer):

1. **Party name** (largest, bold) and **constituency / election name** (bold), centred.
2. A row with the **leader photo** (110x130, dithered) and the leader's name under it on the left, and the
   **party symbol** (110x110, dithered), "चुनाव चिन्ह" and the **voting date and time** text on the right.
3. The **title** ("Voter Slip" by default).
4. A dashed box with the voter fields, one per line as `Label : Value`, in bold. Long values wrap onto
   the next line with an indent and are never cut off.
5. An optional **footer** line.

In the web builder the "Slip design" section has a live **Printer preview**: it draws the first voter of the
uploaded `.db` file exactly as the printer will print it (pure black and white, photos dithered, real size).
Party name, constituency and footer are prefilled from the data (`slip_header`, `dataset_name`,
`slip_footer`) when it has them. Everything is optional; without any of it the slip shows the dataset's
`slip_header` / `slip_footer` and the voter fields, as before.

**Two slip languages.** The texts you type are the mother tongue texts. Open **English versions** to add English
ones; an empty box prints the mother tongue text. The preview has a switch for the language. The standard title,
"चुनाव चिन्ह" / "ਚੋਣ ਨਿਸ਼ਾਨ" / "Election Symbol" and all field labels follow the slip language by themselves.
Customers built before this change printed English labels; after a rebuild their slips start in Hindi, and the
worker can switch to English once (the app remembers it).

### Printing slips

The slip screen (one voter) and the family screen (all members) have three buttons:

* **Print** (the big button; **Print all** for a family): straight to the thermal printer over
  Bluetooth. With a saved printer it prints at once; the first time it opens the printer screen,
  you choose the printer, and it prints.
* **Share**: the slip as an image (WhatsApp ...).
* **Other printer / Save PDF**: the Android print dialog (any Wi-Fi / USB printer, or "Save as PDF").

**Pairing the printer (once per phone)**

1. Switch the printer on (hold the power button until the light is on).
2. On the phone: Settings > Bluetooth > pair the printer (it shows as "Mobile Printer", "MPT-II", "PT-210" or
   similar). The PIN is usually **0000**, sometimes **1234**.
3. In the app open any slip > press **Print** (or the Bluetooth icon at the top right) > choose the
   printer from the list of paired devices. The app remembers it. **Change printer** picks another one.
4. Press **Test print**. A sample slip with your design comes out.

The list shows **every** paired device, with likely printers (names like Printer, MPT, PT-, POS, RPP,
BlueTooth) first and marked; nothing is hidden, because cheap printers often report a wrong device type.
If your printer is missing, use **Refresh**, **Open Bluetooth settings** (the buttons next to the list), or
type its address (MAC, printed on the printer or shown in the phone's Bluetooth device details) under
"Printer not in the list?".

On Android 12 and newer the app asks for the "Nearby devices" permission. The screen always says the real
problem: permission not given (button **Allow**), permission blocked (button **Open app settings**, then
Permissions > Nearby devices > Allow), Bluetooth off (button **Open Bluetooth settings**), or "Android
reports 0 paired devices". (The app never asks for location or internet.)

**How it connects.** Cheap printers differ, so the app tries these in order until one works, with a
10 second limit each and one more round if all fail: (1) normal serial port (SPP), (2) the same without
pairing security, (3) RFCOMM channel 1. It remembers the method that worked for that printer and tries it
first next time. Which one worked is shown on the printer screen and in the diagnostics.

**Diagnostics (the "i" button on the printer screen).** Shows Bluetooth on/off, the permission, the Android
version and phone model, how many devices are paired and, for each one, its name, address, type
(classic / LE / dual), device class and whether it offers the serial-port service, plus the chosen
printer, the method that worked and how the last connection went. If printing still fails, photograph this
whole screen.

Nothing is written to a file when printing over Bluetooth: the slip is drawn in memory and sent to the printer.

## "Voted" marks and booth results

**Marking.** Every voter card, the voter page and the slip screen have a **Mark as voted** button. A marked voter
shows a solid green **✓ Voted** and a green edge. Tapping it again removes the mark (the app asks first). Printing
never marks anybody; after a print the message offers **Mark voted**.

**Booth results** (button next to Filters): the total, and for every booth marked / all voters, the percentage and a
bar, by booth number or most votes. It is the workers' own count, not an official result.

**Several phones.** There is no internet in the app, so the phones exchange a WhatsApp message:

1. Worker: Booth results > **Send my report** > name (only once) > choose the candidate's chat.
2. Candidate: press and hold that message in WhatsApp > **Copy** > Booth results > **Add a report**.

The message is encrypted and works only in this customer's app with the same login. It holds only that phone's own
marks. A voter marked on two phones counts once. A newer report replaces the older one of the same phone. Reports are
refused when they are damaged, incomplete, from another customer or from another version of the voter data: **give all
phones the same APK, and send new reports after a data update.**

Marks stay on the phone after logout, restart and a new APK (after a data update they are found again by voter ID).
They are **lost** when the customer's password or login mobile number is changed (the web builder warns you), when the app is uninstalled, or when the validity ends:
renew before voting day, not after it.

## 4. Updating a customer (new data, new logo, new colour)

Edit the files in the customer folder, raise `dataset_version` in `data.db` if the data
changed, and run the same command again. Send the new APK. When it is installed **over**
the old one:

- the app replaces its stored data with the new one automatically (progress screen);
- the customer logs in again once. **The password does not change** unless you asked for a
  new one.

## 5. Installing and testing

- Install `releases\<CODE>\ElecSarthi_<CODE>_v<N>.apk` (arm64 phones; almost all current
  phones). Allow "Install unknown apps" and tap "Install anyway" on the Play Protect prompt.
- Each customer has **its own build number**: v1, v2, v3 ... (`customers\<CODE>\.build_number`), shown in the APK name and as the app version `1.0.<n>`. The internal Android version code is separate and time-based (minutes since 2026-01-01), so a newer APK always installs over an older one on every PC and for every customer; it is shown only in the build summary.
  Installing customer B's APK over customer A's wipes A's data and saved login on that
  phone (A's login no longer works there: that is intended).
- Screenshots and screen recording are blocked in the app, and the recent-apps preview is
  blank. Backups are off. There is no export.

## Old phones (32-bit)

Every build makes two APKs: `ElecSarthi_<CODE>_v<n>.apk` (64-bit, send this one) and
`ElecSarthi_<CODE>_v<n>_32bit.apk`. Send the 32-bit file **only** to a phone that shows
"App not installed" with the normal one (some old or cheap phones are 32-bit). Both are the same
app: same login, same data, same expiry date. A worker's phone should get only one of them; to
switch, uninstall first (different builds of the same version can refuse to install over each other).

## 6. What protects the data, and what does not

- The APK holds only an **encrypted** database. Unzipping it, or copying the app's files
  from a phone, gives a file that DB Browser for SQLite, Python `sqlite3` and any other tool
  report as "file is not a database". It is never decrypted to disk; SQLCipher decrypts in
  memory while the app runs.
- The key is **not** in the APK. It exists only while someone knows the mobile number and
  password (and, after login, in the phone's Keystore until logout).
- So the **password is the real protection.** An attacker with the APK can try guesses
  offline; each guess costs 200,000 PBKDF2 rounds. Mobile numbers are easy to guess, so use
  the generated 16-character passwords. The 5-wrong-tries wait inside the app is only a
  speed bump (clearing the app's data resets it).
- Anyone who knows the login can read all the data through the app (that is the product),
  and a rooted phone or a camera can still capture the screen. Treat the login like a
  password and give it only to people who should see the whole list.

## 7. Troubleshooting

| Message | What to do |
|---|---|
| `Missing Python packages` | `py -3 -m pip install sqlcipher3-wheels pillow` (and `flask` for the web builder) |
| `android\key.properties ... is missing` | Create it from `android\key.properties.example`. |
| `Password too weak` | 10+ characters with letters and numbers, or leave `password` empty. |
| `theme_color ... is not a valid hex colour` | Use six hex digits, e.g. `#1E88E5`. |
| `logo is not a valid image` / `must be a PNG or JPG` | Re-save the image as PNG or JPG; a GIF/BMP/WebP or a damaged file is refused. |
| `... is missing table(s)` / `no dataset_id` | Fix `data.db`; it must follow the 3-table contract. |
| `APK CHECK FAILED: ...` | A leak check failed. Do **not** send that APK. Tell the developer. |
| Install fails with a version/downgrade message | The phone has a newer build of the same app: uninstall first, or build again (the number only rises). |

Files created by a build: `releases\<CODE>\` (APKs), `build\symbols\<CODE>\` (needed to
read crash stack traces from the obfuscated APK; keep them), `customers\<CODE>\credentials.txt`.

## Validity and renewal

Every APK has an end date. Choose it in the web builder (section 2, **Validity**: 1 / 2 / 3 / 6 months
or a custom end date) or in `customer_input.json` (`validity_months` / `valid_until`). The build writes
`expires_at` (23:59:59 IST on the end date) and `built_at` (the build time) into `customer.json`, prints
**Valid till** in the build summary, shows it on the result card and writes it into `credentials.txt` (for you only: the customer never sees the date before it ends).

**The date is part of the key.** The database key is made from `mobile:password:expires_at`. Editing
`expires_at` inside the APK makes the data undecryptable (`verify-apk` also checks that the APK's date is
the one the key was made with).

What the app does (trusted time, checked at every start, login and resume and every few minutes):

| Situation | What happens | Data |
|---|---|---|
| "Automatic date & time" is OFF | Block screen "Automatic date & time चालू करें / Turn on ..." with a button to the date settings; unlocks by itself when it is on | kept |
| Phone clock more than 24 h behind the latest time the app has seen, or earlier than `built_at` | Block screen "Phone date/time is incorrect" with the same button; unlocks by itself when the time is right | kept |
| Past `expires_at` | The copied encrypted database, the added mobile numbers, WhatsApp markers and "Voted" marks, the saved keys and temp files are **deleted** on that phone, an "expired" flag is set (this install never copies the data out of the APK again) and only the expired screen is shown (photo, "इस ऐप की वैधता समाप्त हो गई है / This app's validity has expired", the date, "Contact your provider") | **deleted** |
| Before the end date | **Nothing.** No banner, no "valid till" and no warning anywhere in the app. | kept |

The phone must have a correct "Automatic date & time" (network time). A build PC clock that is wrong by
more than about 10 minutes blocks a brand-new APK (`built_at` is in the future for the phone).

**Renewal** = build a new APK for the same customer (same password, new validity) and install it over the
old one. The new `expires_at` makes the old expired flag irrelevant, the data is copied again and the
worker logs in again (a new build always has a new salt). Numbers added on the device survive a renewal
that happens BEFORE the old one expired (their key does not include the date); after an expiry they are gone.

## Voice search and similar-sounding names (automatic)

Nothing to configure. Every build adds four sound-alike key columns (`k_name_hi`, `k_name_en`,
`k_rel_hi`, `k_rel_en`) to the TEMPORARY copy of `data.db` that gets encrypted (your own `data.db`
is not changed), so files converted earlier work too. `excel_to_db.py` writes them for new files.
Voice search uses the phone's Google app: the APK has no microphone and no internet permission
(`verify-apk` checks both).
