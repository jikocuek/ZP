package com.grimfox.zperf;

import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebView;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.regex.Pattern;

/** Meniru API `ksu` (KernelSU WebUI) yang dipakai index.html, tapi dijalankan lewat Shizuku. */
public class KsuBridge {
    private static final Pattern CB = Pattern.compile("^[A-Za-z0-9_]+$");

    private final MainActivity act;
    private final WebView web;
    private final ExecutorService pool = Executors.newFixedThreadPool(4);

    public KsuBridge(MainActivity act, WebView web) {
        this.act = act;
        this.web = web;
    }

    @JavascriptInterface
    public void exec(final String cmd, String options, final String callback) {
        if (callback == null || !CB.matcher(callback).matches()) return;
        pool.execute(() -> {
            String[] r;
            IUserService svc = act.service();
            if (svc == null) {
                r = new String[] {"-1", "", "Shizuku belum terhubung"};
            } else {
                try {
                    r = svc.exec(cmd, 180000L);
                } catch (Throwable e) {
                    r = new String[] {"-1", "", String.valueOf(e)};
                }
            }
            final String js = "(function(){var f=window['" + callback + "'];if(f)f("
                    + r[0] + "," + JSONObject.quote(r[1]) + "," + JSONObject.quote(r[2]) + ");})()";
            act.runOnUiThread(() -> web.evaluateJavascript(js, null));
        });
    }

    @JavascriptInterface
    public String moduleInfo() {
        try {
            return new JSONObject().put("moduleDir", MainActivity.MODDIR).toString();
        } catch (Throwable e) {
            return "{}";
        }
    }

    @JavascriptInterface
    public String listPackages(String type) {
        JSONArray a = new JSONArray();
        try {
            PackageManager pm = act.getPackageManager();
            List<ApplicationInfo> all = pm.getInstalledApplications(0);
            for (ApplicationInfo ai : all) {
                boolean sys = (ai.flags & ApplicationInfo.FLAG_SYSTEM) != 0
                        && (ai.flags & ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0;
                if ("system".equals(type) ? sys : ("all".equals(type) || !sys)) a.put(ai.packageName);
            }
        } catch (Throwable ignored) {
        }
        return a.toString();
    }

    @JavascriptInterface
    public String getPackagesInfo(String json) {
        JSONArray out = new JSONArray();
        try {
            PackageManager pm = act.getPackageManager();
            JSONArray in = new JSONArray(json);
            for (int i = 0; i < in.length(); i++) {
                String p = in.optString(i);
                JSONObject o = new JSONObject().put("packageName", p);
                try {
                    ApplicationInfo ai = pm.getApplicationInfo(p, 0);
                    o.put("appLabel", String.valueOf(pm.getApplicationLabel(ai)));
                    o.put("isSystem", (ai.flags & ApplicationInfo.FLAG_SYSTEM) != 0);
                } catch (Throwable e) {
                    o.put("error", "not found");
                }
                out.put(o);
            }
        } catch (Throwable ignored) {
        }
        return out.toString();
    }
}
