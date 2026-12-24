# The engine and its generated bindings find each other by name.
-keep class com.biskremer.tiptop.engine.** { *; }
-keep class com.sun.jna.** { *; }
-keepclassmembers class * extends com.sun.jna.** { public *; }
-dontwarn java.awt.**
