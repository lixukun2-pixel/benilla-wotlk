# Keep GameActivity, GameTextInput, and native JNI entry points intact under R8/ProGuard.
-keep class com.google.androidgamesdk.** { *; }
-dontwarn com.google.androidgamesdk.**

# Keep Android components declared in AndroidManifest.xml and all Rust <-> Java JNI methods.
-keep class com.anilla.wotlk.MainActivity { *; }
-keep class com.anilla.wotlk.KeepAliveService { *; }
-keepclasseswithmembernames class com.anilla.wotlk.** {
    native <methods>;
}
