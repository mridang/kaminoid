# Rules for R8 and ProGuard. The Android Gradle plugin reads them from the jar, so an app that uses
# this SDK declares none of its own.

# Android has no java.net.http. The SDK sends with AndroidApiClient there and never loads
# DefaultApiClient, the one class that names those types.
-dontwarn java.net.http.**

# A compile-time annotation library and an optional dependency: neither is on a runtime classpath
# unless the app adds it.
-dontwarn edu.umd.cs.findbugs.annotations.**
-dontwarn io.opentelemetry.**

# Jackson reads the type a call returns from the generic signature of an anonymous TypeReference,
# which R8 drops unless it is kept. Without these rules every call in a shrunk build fails with
# "TypeReference constructed without actual type information".
-keepattributes Signature,InnerClasses,EnclosingMethod
-keep,allowobfuscation,allowshrinking class com.fasterxml.jackson.core.type.TypeReference
-keep,allowobfuscation,allowshrinking class * extends com.fasterxml.jackson.core.type.TypeReference

# Jackson builds a model through the builder, constructor and annotations of its class and reads and
# writes its members by the names those annotations give. A shrunk build that drops them fails with
# "no Creators, like default constructor, exist". Their names stay as they are, which is also what the errors of a model show.
-keepattributes *Annotation*
-keep class com.example.petstore.models.** { *; }
