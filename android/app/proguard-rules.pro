# R8 rules for the release build. Plugins that find classes by name or call
# them from native/Flutter code must not be renamed or removed.

# sqflite_sqlcipher: method-channel classes + SQLCipher (its JNI code looks up
# these Java classes and methods by name, so R8 must not rename or remove them)
-keep class com.davidmartos96.sqflite_sqlcipher.** { *; }
-keep class net.zetetic.database.** { *; }

# flutter_secure_storage (Android Keystore) and cryptography_flutter (native PBKDF2)
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-keep class dev.dint.cryptography_flutter.** { *; }

# printing: also ships PdfConvert inside the android.print package, which
# reaches into framework internals and must keep its exact name.
-keep class net.nfet.flutter.printing.** { *; }
-keep class android.print.PdfConvert { *; }
-keep class android.print.PdfConvert$* { *; }

# share_plus (Kotlin) and its FileProvider
-keep class dev.fluttercommunity.plus.share.** { *; }

# Flutter's optional Play Store deferred-components classes are not used here.
-dontwarn com.google.android.play.core.**

# Bluetooth printing: our own Kotlin MethodChannel code, and the reflective
# createRfcommSocket(int) fallback on BluetoothDevice (framework class, kept by default).
-keep class com.elecsarthi.elecsarthi.BluetoothPrinterChannel { *; }

# WhatsApp slip: our own MethodChannel code and the FileProvider that hands the slip
# image to WhatsApp (named in the manifest, so also kept automatically).
-keep class com.elecsarthi.elecsarthi.WhatsAppChannel { *; }
-keep class androidx.core.content.FileProvider { *; }
