package com.popowk.simai.companion;

import java.net.URI;
import java.nio.charset.StandardCharsets;

enum WebhookProvider {
    FEISHU, WECOM;

    static WebhookProvider detect(String input) {
        if (input == null) return null;
        String value = input.trim();
        if (value.getBytes(StandardCharsets.UTF_8).length > 512) return null;
        try {
            URI uri = new URI(value);
            String host = uri.getHost();
            String path = uri.getRawPath();
            String query = uri.getRawQuery();
            if (!"https".equalsIgnoreCase(uri.getScheme()) || host == null
                    || (uri.getPort() != -1 && uri.getPort() != 443)
                    || uri.getRawUserInfo() != null || uri.getRawFragment() != null) return null;
            if ("open.feishu.cn".equalsIgnoreCase(host) || "open.larksuite.com".equalsIgnoreCase(host)) {
                return query == null && path != null
                        && path.matches("/open-apis/bot/v2/hook/[A-Za-z0-9-]{8,100}") ? FEISHU : null;
            }
            if ("qyapi.weixin.qq.com".equalsIgnoreCase(host)
                    && "/cgi-bin/webhook/send".equals(path) && query != null
                    && query.matches("key=[A-Za-z0-9-]{8,100}")) return WECOM;
        } catch (Exception invalid) { return null; }
        return null;
    }

    String label() { return this == WECOM ? "企业微信" : "飞书"; }

    String boundedText(String text) {
        if (this != WECOM || text.getBytes(StandardCharsets.UTF_8).length <= 2048) return text;
        String suffix = "\n（文字过长，已截断）";
        int budget = 2048 - suffix.getBytes(StandardCharsets.UTF_8).length;
        StringBuilder result = new StringBuilder();
        int used = 0;
        for (int i = 0; i < text.length();) {
            int cp = text.codePointAt(i);
            String part = new String(Character.toChars(cp));
            int size = part.getBytes(StandardCharsets.UTF_8).length;
            if (used + size > budget) break;
            result.append(part);
            used += size;
            i += Character.charCount(cp);
        }
        return result.append(suffix).toString();
    }
}
