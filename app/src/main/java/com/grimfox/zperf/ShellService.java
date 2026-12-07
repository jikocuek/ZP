package com.grimfox.zperf;

import java.io.OutputStream;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;

import rikka.shizuku.Shizuku;

/** Cadangan kalau UserService gagal: jalankan perintah lewat Shizuku.newProcess. */
class ShellService extends UserService {

    @Override
    protected Process start(String cmd) throws Exception {
        Method m = Shizuku.class.getDeclaredMethod(
                "newProcess", String[].class, String[].class, String.class);
        m.setAccessible(true);
        return (Process) m.invoke(null, new String[] {"sh", "-c", cmd}, null, null);
    }

    @Override
    public void destroy() {
        // jangan System.exit: objek ini hidup di proses aplikasi
    }

    @Override
    public String writeFile(String path, String content, boolean executable) {
        try {
            String q = "'" + path.replace("'", "'\\''") + "'";
            Process p = start("mkdir -p \"$(dirname " + q + ")\" && cat > " + q
                    + (executable ? " && chmod 755 " + q : ""));
            try (OutputStream os = p.getOutputStream()) {
                os.write(content.getBytes(StandardCharsets.UTF_8));
            }
            int code = p.waitFor();
            return code == 0 ? "" : "tulis gagal, kode " + code;
        } catch (Throwable e) {
            return String.valueOf(e);
        }
    }
}
