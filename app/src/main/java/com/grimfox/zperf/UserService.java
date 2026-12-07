package com.grimfox.zperf;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** Berjalan di proses Shizuku (shell uid 2000 / root), bukan di proses aplikasi. */
public class UserService extends IUserService.Stub {

    public UserService() {}

    @Override
    public void destroy() {
        System.exit(0);
    }

    @Override
    public String[] exec(String cmd, long timeoutMs) {
        final StringBuffer out = new StringBuffer();
        final StringBuffer err = new StringBuffer();
        int code;
        try {
            Process p = start(cmd);
            p.getOutputStream().close();
            Thread t1 = pump(p.getInputStream(), out);
            Thread t2 = pump(p.getErrorStream(), err);
            Thread w = new Thread(() -> {
                try {
                    p.waitFor();
                } catch (Throwable ignored) {
                }
            });
            w.setDaemon(true);
            w.start();
            w.join(timeoutMs > 0 ? timeoutMs : 30000);
            boolean done = !w.isAlive();
            if (!done) {
                p.destroy();
                code = -2;
                err.append("timeout");
            } else {
                code = p.exitValue();
            }
            // daemon latar belakang bisa menahan pipe tetap terbuka -> jangan tunggu selamanya
            t1.join(1500);
            t2.join(1500);
        } catch (Throwable e) {
            code = -1;
            err.append(String.valueOf(e));
        }
        return new String[] {String.valueOf(code), out.toString(), err.toString()};
    }

    protected Process start(String cmd) throws Exception {
        return new ProcessBuilder("sh", "-c", cmd).start();
    }

    @Override
    public String writeFile(String path, String content, boolean executable) {
        try {
            File f = new File(path);
            File dir = f.getParentFile();
            if (dir != null && !dir.isDirectory() && !dir.mkdirs()) return "mkdir gagal: " + dir;
            try (FileOutputStream os = new FileOutputStream(f, false)) {
                os.write(content.getBytes(StandardCharsets.UTF_8));
            }
            f.setReadable(true, false);
            f.setExecutable(executable, false);
            return "";
        } catch (Throwable e) {
            return String.valueOf(e);
        }
    }

    private static Thread pump(final InputStream in, final StringBuffer sink) {
        Thread t = new Thread(() -> {
            byte[] buf = new byte[8192];
            try {
                int n;
                while ((n = in.read(buf)) > 0) {
                    sink.append(new String(buf, 0, n, StandardCharsets.UTF_8));
                }
            } catch (Throwable ignored) {
            }
        });
        t.setDaemon(true);
        t.start();
        return t;
    }
}
