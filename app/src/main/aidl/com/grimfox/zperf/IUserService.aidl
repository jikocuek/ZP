package com.grimfox.zperf;

interface IUserService {
    void destroy() = 16777114;
    String[] exec(String cmd, long timeoutMs) = 1;
    String writeFile(String path, String content, boolean executable) = 2;
}
