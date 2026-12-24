# The engine and its generated bindings find each other by name.
-keep class com.tiptopremote.engine.** { *; }
-keep class com.sun.jna.** { *; }
-keepclassmembers class * extends com.sun.jna.** { public *; }
-dontwarn java.awt.**
