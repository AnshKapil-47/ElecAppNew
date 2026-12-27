# ElecSarthi

Offline Android app for searching voters, viewing families and printing / sharing voter slips,
plus a local Windows tool that builds **one encrypted APK per customer** (one ward = one APK).

- Fully offline: the app has no INTERNET permission and no server. Voter data is encrypted
  (SQLCipher) and opens only with the customer's mobile number and password.
- Flutter (Android only), package `com.elecsarthi.elecsarthi`.
- Every APK has an end date; after it the app wipes its data and shows an "expired" screen.

## Requirements
- Windows 10 or 11, about 10 GB free disk space
- Internet **only during setup** (and the very first Gradle build)
- The official ElecSarthi **keystore** (signing key) from the owner. Never create a new one.
- Tools (Flutter, Android SDK, Java 17, Python 3, Git) are installed or found by `setup_builder.bat`.

## Steps
1. Run **`setup_builder.bat`** (installs/checks every tool, asks before each install).
2. Give it the official **keystore** and passwords when asked (copied outside the project, git-ignored).
3. Run **`start_builder.bat`**: the builder page opens in your browser.
4. Prepare the ward data: **Excel** (one ward) -> `py -3 tools\excel_to_db.py Ward28.xlsx` -> `<DATASET>_v1.db`. A whole Vidhan Sabha AC: `py -3 tools\ac_to_db.py --ac 40 --name "अमरोहा" D:\AC40`.
5. In the builder page upload the `.db`, fill in the customer (mobile, password, validity, branding, slip design)
   and press **Generate APK**.
6. The APK is written to `releases\<CODE>\ElecSarthi_<CODE>_v<n>.apk` (n = that customer's build number, app version `1.0.<n>`).

More: `SETUP_NEW_PC.md` (new PC setup), `HOW_TO_BUILD_CUSTOMER.md` (the full build guide),
`CLAUDE.md` (project rules and design notes).

## Private data
Customer data, passwords, keystores, `customers/`, `releases/`, `*.db`, `*.xlsx`, `credentials.txt`
and `assets/bundled/*` are git-ignored. Never commit them.
