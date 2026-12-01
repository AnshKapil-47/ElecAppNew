# Set up a new Windows PC for the ElecSarthi web builder

The builder makes one encrypted customer APK from one ward `.db` file. This page gets a fresh
PC ready for it. The builder and the apps stay fully offline; the **internet is needed only
while the setup runs** (and for the very first build, which lets Gradle download its parts).

## What you need
- Windows 10 or 11
- about **10 GB** free disk space (Flutter, the Android SDK, Gradle)
- an internet connection for the setup
- the **official ElecSarthi keystore** (the signing key) from the owner - see step 3

You do **not** need to set any PATH or environment variable. The builder finds its tools by
itself (Flutter, Android SDK, Java 17, Python) and remembers them in `builder_config.json`.

## Steps
1. **Download the project** from GitHub (Code -> Download ZIP), unzip it to a short folder such
   as `C:\ElecSarthi` (not inside "Program Files").
2. **Double-click `setup_builder.bat`.** It looks for Git, Python 3, Java 17, Flutter and the
   Android SDK. For every missing one it explains what it is and asks **Y/N** before installing:
   - Git, Python 3 and Java 17 with `winget` (built into Windows 10/11),
   - Flutter (stable) into `C:\flutter`, then `flutter precache --android`,
   - the Android command-line tools, platform-tools, build-tools, platform and NDK with
     `sdkmanager`, then it accepts the Android licences,
   - the Python packages `flask pillow openpyxl sqlcipher3-wheels`, and `flutter pub get`.
   If something cannot be installed automatically it prints the exact download link and steps.
   You can run it again at any time: it skips whatever already works.
   (`setup_builder.bat /yes` answers Y to everything, `setup_builder.bat /check` only reports.)
3. **Signing key.** Get the official keystore file (`.jks`) and its passwords from the owner.
   When `setup_builder.bat` asks, give it the path of the file and the password (typing is
   hidden). It copies the keystore to `%USERPROFILE%\ElecSarthiKeys\` (outside the project) and
   writes `android\key.properties`. Both are ignored by git.
   - **Never create a new keystore.** An app signed with a different key cannot be updated over
     the customers' existing apps. If you have no keystore the setup stops with
     *"This PC has no signing key. Get the official ElecSarthi keystore from the owner."*
   - A customer build is never signed with the debug key; it is refused instead.
4. The setup ends with a green / red **summary**. When everything is green, **double-click
   `start_builder.bat`**. The page opens in your browser.

The builder page starts with a **System check** (Flutter, Android SDK, Java, Python packages,
signing key). If anything is red it says what to do (usually "run setup_builder.bat") and
**Generate APK stays switched off** until everything is green. Press *Check again* after fixing.

## Making a customer APK
Excel (one ward) -> `py -3 tools\excel_to_db.py Ward28.xlsx` -> upload the `.db` in the builder
-> Generate APK. See `HOW_TO_BUILD_CUSTOMER.md`.

## Troubleshooting
| What you see | What to do |
|---|---|
| "Python 3 was not found" when starting | Run `setup_builder.bat`. If winget is missing, install Python from https://www.python.org/downloads/windows/ and tick "Add python.exe to PATH". |
| "Flutter was not found" | Run `setup_builder.bat`. Manual: unzip the Flutter SDK so that `C:\flutter\bin\flutter.bat` exists, run it again. The folder must not be in "Program Files". |
| Flutter found but "does not work" | Open a normal Command Prompt, run `C:\flutter\bin\flutter doctor` and read the message; Git must be installed. |
| "Java 17 is missing" | Run `setup_builder.bat`, or install https://adoptium.net/temurin/releases/?version=17 . Android Studio's bundled Java is also found. Java 8 is not enough. |
| "Android SDK ... missing build-tools" or "licences not accepted" | Run `setup_builder.bat` again; it installs the parts and accepts the licences (`flutter doctor --android-licenses`). |
| "Gradle could not download something" | Connect to the internet and press Generate again. The first build on a PC downloads about 1 GB. |
| Keystore did not open with that password | Check the password / alias with the owner. Nothing is written until the keystore opens. |
| A tool is installed but not found | Delete `builder_config.json` and run `setup_builder.bat` (or press *Check again* in the builder). If it still fails, set the environment variable `FLUTTER_ROOT` / `JAVA_HOME` / `ANDROID_HOME` to the folder. |
| Antivirus blocks a download | Allow it, or install the tool by hand from the link the setup prints. |
| "running scripts is disabled" | The `.bat` files start PowerShell with `-ExecutionPolicy Bypass`; always start the builder through `setup_builder.bat` / `start_builder.bat`. |

What the scripts are: `tools\find_tools.ps1` (finds and checks the tools), `tools\setup_builder.ps1`
(the setup), `tools\build_customer.ps1` (the build; it sets `JAVA_HOME` / `ANDROID_HOME` for its own
process only), `builder_config.json` (what was found; machine specific, git-ignored).
