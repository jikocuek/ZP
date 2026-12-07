package com.grimfox.zperf;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ComponentName;
import android.content.Intent;
import android.content.ServiceConnection;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;

import rikka.shizuku.Shizuku;

public class MainActivity extends Activity {
    static final String MODID = "grim_render_freeze_pro";
    static final String BASE = "/data/local/tmp/zperf";
    static final String MODDIR = BASE + "/plugins/" + MODID;
    private static final int REQ = 4107;
    private static final String[] FILES = {
            "scripts/grimrf.sh", "system/bin/grimrf", "module.prop",
            "service.sh", "action.sh", "uninstall.sh"
    };

    private final Handler ui = new Handler(Looper.getMainLooper());
    private volatile IUserService service;
    private boolean binding;
    private boolean installing;
    private boolean shellMode;
    private Shizuku.UserServiceArgs args;
    // UserService tidak menyambung dalam 12 detik -> pakai jalur cadangan
    private final Runnable bindTimeout = this::useShell;
    private boolean pageLoaded;

    private WebView web;
    private LinearLayout overlay;
    private TextView status;
    private Button btnMain;
    private Button btnShizuku;
    private LoaderView loader;
    private boolean fading;
    private final Runnable poll = this::refresh;

    private final Shizuku.OnBinderReceivedListener onBinder = this::refresh;
    private final Shizuku.OnBinderDeadListener onDead = () -> {
        ui.removeCallbacks(bindTimeout);
        service = null;
        binding = false;
        installing = false;
        refresh();
    };
    private final Shizuku.OnRequestPermissionResultListener onPerm = (code, result) -> refresh();

    private final ServiceConnection conn = new ServiceConnection() {
        @Override
        public void onServiceConnected(ComponentName name, IBinder binder) {
            if (!binding || installing) return;
            ui.removeCallbacks(bindTimeout);
            install(IUserService.Stub.asInterface(binder));
        }

        @Override
        public void onServiceDisconnected(ComponentName name) {
            if (shellMode) return;
            service = null;
            binding = false;
            installing = false;
            ui.post(MainActivity.this::refresh);
        }
    };

    private void install(final IUserService svc) {
            installing = true;
            new Thread(() -> {
                String err = deploy(svc);
                ui.post(() -> {
                    binding = false;
                    installing = false;
                    if (err.isEmpty()) {
                        service = svc;
                        showApp();
                    } else {
                        service = null;
                        show("Gagal memasang engine:\n" + err, "Coba lagi");
                    }
                });
            }).start();
    }

    private void useShell() {
        if (!binding || installing) return;
        shellMode = true;
        try {
            Shizuku.unbindUserService(args, conn, true);
        } catch (Throwable e) {
            android.util.Log.w("ZPERF", "unbind", e);
        }
        android.util.Log.w("ZPERF", "UserService tidak tersambung, pakai shell");
        install(new ShellService());
    }

    IUserService service() {
        return service;
    }

    @SuppressLint("SetJavaScriptEnabled")
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().setStatusBarColor(Color.parseColor("#0F172A"));
        getWindow().setNavigationBarColor(Color.parseColor("#0F172A"));

        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(Color.parseColor("#0F172A"));

        web = new WebView(this);
        web.setBackgroundColor(Color.parseColor("#0F172A"));
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setAllowFileAccess(true);
        web.addJavascriptInterface(new KsuBridge(this, web), "ksu");
        web.setWebViewClient(new WebViewClient() {
            @Override
            public void onPageFinished(WebView v, String url) {
                ui.postDelayed(MainActivity.this::fadeOutOverlay, 350);
            }

            @Override
            public WebResourceResponse shouldInterceptRequest(WebView v, WebResourceRequest r) {
                if ("ksu".equals(r.getUrl().getScheme()) && "icon".equals(r.getUrl().getHost())) {
                    return icon(r.getUrl().getLastPathSegment());
                }
                return null;
            }
        });
        web.setVisibility(View.INVISIBLE);
        root.addView(web, new FrameLayout.LayoutParams(-1, -1));

        overlay = new LinearLayout(this);
        overlay.setOrientation(LinearLayout.VERTICAL);
        overlay.setGravity(Gravity.CENTER);
        overlay.setPadding(dp(28), dp(28), dp(28), dp(28));
        overlay.setBackgroundColor(Color.parseColor("#0F172A"));

        TextView title = new TextView(this);
        title.setText("ZPERFOMANCE");
        title.setTextColor(Color.parseColor("#22D3EE"));
        title.setTextSize(26);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setGravity(Gravity.CENTER);
        overlay.addView(title);

        loader = new LoaderView(this);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(84), dp(84));
        lp.topMargin = dp(28);
        overlay.addView(loader, lp);

        status = new TextView(this);
        status.setTextColor(Color.WHITE);
        status.setTextSize(15);
        status.setGravity(Gravity.CENTER);
        status.setPadding(0, dp(18), 0, dp(24));
        overlay.addView(status);

        btnMain = new Button(this);
        btnMain.setOnClickListener(v -> onMainClick());
        overlay.addView(btnMain, new LinearLayout.LayoutParams(-1, -2));

        btnShizuku = new Button(this);
        btnShizuku.setText("Buka Shizuku");
        btnShizuku.setOnClickListener(v -> openShizuku());
        overlay.addView(btnShizuku, new LinearLayout.LayoutParams(-1, -2));

        root.addView(overlay, new FrameLayout.LayoutParams(-1, -1));
        setContentView(root);

        Shizuku.addBinderReceivedListenerSticky(onBinder);
        Shizuku.addBinderDeadListener(onDead);
        Shizuku.addRequestPermissionResultListener(onPerm);
        refresh();
    }

    @Override
    protected void onResume() {
        super.onResume();
        refresh();
    }

    @Override
    protected void onDestroy() {
        Shizuku.removeBinderReceivedListener(onBinder);
        Shizuku.removeBinderDeadListener(onDead);
        Shizuku.removeRequestPermissionResultListener(onPerm);
        ui.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    @Override
    public void onBackPressed() {
        if (pageLoaded && web.canGoBack()) web.goBack();
        else super.onBackPressed();
    }

    private void refresh() {
        if (service != null || binding) return;
        if (!Shizuku.pingBinder()) {
            ui.removeCallbacks(poll);
            ui.postDelayed(poll, 1500);
            btnShizuku.setVisibility(View.VISIBLE);
            show("Shizuku belum aktif.\n\nBuka aplikasi Shizuku lalu mulai lewat Wireless debugging atau ADB, kemudian kembali ke sini.",
                    "Cek lagi");
            return;
        }
        if (Shizuku.isPreV11()) {
            show("Versi Shizuku terlalu lama. Perbarui aplikasi Shizuku.", "Cek lagi");
            return;
        }
        if (Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED) {
            if (Shizuku.shouldShowRequestPermissionRationale()) {
                show("Izin Shizuku ditolak permanen. Aktifkan lagi lewat aplikasi Shizuku > Aplikasi yang diotorisasi.",
                        "Cek lagi");
            } else {
                show("Shizuku aktif. Berikan izin agar ZPERFOMANCE bisa menjalankan engine.", "Aktifkan");
            }
            return;
        }
        bind();
    }

    private void onMainClick() {
        if (Shizuku.pingBinder() && !Shizuku.isPreV11()
                && Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED
                && !Shizuku.shouldShowRequestPermissionRationale()) {
            Shizuku.requestPermission(REQ);
        } else {
            refresh();
        }
    }

    private void bind() {
        binding = true;
        show("Memasang engine ZPERFOMANCE lewat Shizuku...", null);
        args = new Shizuku.UserServiceArgs(
                new ComponentName(getPackageName(), UserService.class.getName()))
                .daemon(false)
                .processNameSuffix("engine")
                .debuggable(BuildConfig.DEBUG)
                .version(BuildConfig.VERSION_CODE);
        shellMode = false;
        ui.postDelayed(bindTimeout, 12000);
        try {
            Shizuku.bindUserService(args, conn);
        } catch (Throwable e) {
            android.util.Log.w("ZPERF", "bind gagal", e);
            ui.removeCallbacks(bindTimeout);
            useShell();
        }
    }

    private String deploy(IUserService svc) {
        try {
            for (String f : FILES) {
                String content = readAsset("plugin/" + f);
                boolean exec = f.endsWith(".sh") || f.startsWith("system/bin/");
                String err = svc.writeFile(MODDIR + "/" + f, content, exec);
                if (!err.isEmpty()) return f + ": " + err;
            }
            String[] r = svc.exec("chmod -R 755 '" + MODDIR + "' && mkdir -p '" + BASE + "/data/" + MODID + "'", 15000L);
            return "0".equals(r[0]) ? "" : "chmod: " + r[2];
        } catch (Throwable e) {
            return String.valueOf(e);
        }
    }

    private String readAsset(String name) throws Exception {
        try (InputStream in = getAssets().open(name)) {
            ByteArrayOutputStream bo = new ByteArrayOutputStream();
            byte[] buf = new byte[16384];
            int n;
            while ((n = in.read(buf)) > 0) bo.write(buf, 0, n);
            return bo.toString("UTF-8");
        }
    }

    private void showApp() {
        status.setText("Menyiapkan tampilan...");
        btnMain.setVisibility(View.GONE);
        btnShizuku.setVisibility(View.GONE);
        web.setVisibility(View.VISIBLE);
        if (!pageLoaded) {
            pageLoaded = true;
            web.loadUrl("file:///android_asset/webroot/index.html");
            ui.postDelayed(this::fadeOutOverlay, 4000);
        } else {
            fadeOutOverlay();
        }
    }

    private void fadeOutOverlay() {
        if (fading || overlay.getVisibility() != View.VISIBLE || service == null) return;
        fading = true;
        overlay.animate().alpha(0f).setDuration(380).withEndAction(() -> {
            overlay.setVisibility(View.GONE);
            fading = false;
        }).start();
    }

    private void show(String msg, String button) {
        if (service != null && overlay.getVisibility() != View.VISIBLE) return;
        overlay.animate().cancel();
        fading = false;
        overlay.setAlpha(1f);
        overlay.setVisibility(View.VISIBLE);
        web.setVisibility(View.INVISIBLE);
        status.setText(msg);
        if (button == null) btnMain.setVisibility(View.GONE);
        else {
            btnMain.setText(button);
            btnMain.setVisibility(View.VISIBLE);
        }
        if (msg.startsWith("Shizuku belum aktif")) btnShizuku.setVisibility(View.VISIBLE);
        else btnShizuku.setVisibility(View.GONE);
    }

    private void openShizuku() {
        Intent i = getPackageManager().getLaunchIntentForPackage("moe.shizuku.privileged.api");
        if (i != null) startActivity(i);
        else status.setText("Aplikasi Shizuku belum terpasang. Pasang dari Play Store atau GitHub RikkaApps/Shizuku.");
    }

    private WebResourceResponse icon(String pkg) {
        try {
            Drawable d = getPackageManager().getApplicationIcon(pkg);
            int sz = 96;
            Bitmap bmp = Bitmap.createBitmap(sz, sz, Bitmap.Config.ARGB_8888);
            Canvas c = new Canvas(bmp);
            d.setBounds(0, 0, sz, sz);
            d.draw(c);
            ByteArrayOutputStream bo = new ByteArrayOutputStream();
            bmp.compress(Bitmap.CompressFormat.PNG, 100, bo);
            return new WebResourceResponse("image/png", null, new ByteArrayInputStream(bo.toByteArray()));
        } catch (Throwable e) {
            return new WebResourceResponse("image/png", null, 404, "Not Found",
                    null, new ByteArrayInputStream(new byte[0]));
        }
    }

    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }
}
