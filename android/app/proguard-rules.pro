# Firebase 根据清单里的类名反射调用无参构造函数来注册组件。
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
}

# HcppOverlayWorkaroundFlutterJNI 覆写的回调由 libflutter.so 通过 JNI 虚方法调用，
# 保留该类与公开方法，避免 R8 优化或裁剪导致 HCPP 双层浮层修复失效。
-keep class com.github.lingyan000.fluxdo.HcppOverlayWorkaroundFlutterJNI {
    public <init>();
    public *;
}
