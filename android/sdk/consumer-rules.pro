# SPDX-License-Identifier: MPL-2.0
#
# The Go core finds these classes and their members by name through JNI, so a
# shrinker must leave them alone.
-keep class go.** { *; }
-keep class org.openrung.sdk.binding.** { *; }
# The OkHttp helper is optional: an application without OkHttp never loads it.
-dontwarn okhttp3.**
