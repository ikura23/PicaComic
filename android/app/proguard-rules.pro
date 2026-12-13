# PicaComic Android Release R8 / ProGuard 保活规则

-keepattributes Signature,InnerClasses,EnclosingMethod,*Annotation*

# 1. 应用自身原生组件、MethodChannel 与桌面小组件
-keep class com.github.pacalini.pica_comic.** { *; }

# 2. Flutter 引擎与插件注册
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugins.** { *; }

# 3. flutter_local_notifications（依赖 Gson 反射与 TypeToken）
-keep class com.dexterous.flutterlocalnotifications.** { *; }
-keep class com.google.gson.** { *; }

# 4. flutter_onnxruntime 与 ONNX Runtime JNI
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**
-keep class com.masicai.flutteronnxruntime.** { *; }

# 5. workmanager 后台任务（由 WorkManager 反射实例化）
-keep class dev.fluttercommunity.workmanager.** { *; }

# 6. AndroidX Glance 桌面小组件
-keep class androidx.glance.** { *; }
-dontwarn androidx.glance.**

# 7. 避免第三方依赖中可选桌面/平台引用触发 R8 警告中断
-dontwarn javax.annotation.**
-dontwarn org.codehaus.mojo.animal_sniffer.**
-dontwarn java.lang.invoke.StringConcatFactory
