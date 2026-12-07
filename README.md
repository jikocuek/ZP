# ZPERFOMANCE v1.7.0 (APK native, aktivasi via Shizuku)

Build (butuh JDK 17 + Android SDK, atau cukup buka folder ini di Android Studio):

    gradle assembleRelease        # atau ./gradlew assembleRelease
    -> app/build/outputs/apk/release/app-release.apk  (sudah ditandatangani debug key, langsung bisa dipasang)

Alur app: cek Shizuku -> minta izin -> bind UserService (proses shell) -> salin engine grimrf.sh ke
/data/local/tmp/zperf/plugins/grim_render_freeze_pro -> muat WebUI. Shizuku harus aktif lagi setiap reboot.
