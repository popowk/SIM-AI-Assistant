package com.popowk.simai.companion;

import org.junit.Test;
import java.nio.charset.StandardCharsets;
import static org.junit.Assert.*;

public class WebhookProviderTest {
    @Test public void acceptsOnlyOfficialBotEndpoints() {
        assertEquals(WebhookProvider.FEISHU, WebhookProvider.detect("https://open.feishu.cn/open-apis/bot/v2/hook/example-1234"));
        assertEquals(WebhookProvider.FEISHU, WebhookProvider.detect("https://open.larksuite.com/open-apis/bot/v2/hook/example-1234"));
        assertEquals(WebhookProvider.WECOM, WebhookProvider.detect("https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234"));
        for (String invalid : new String[] {
                "http://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234",
                "https://qyapi.weixin.qq.com.evil.invalid/cgi-bin/webhook/send?key=example-1234",
                "https://qyapi.weixin.qq.com@evil.invalid/cgi-bin/webhook/send?key=example-1234",
                "https://qyapi.weixin.qq.com:8443/cgi-bin/webhook/send?key=example-1234",
                "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234&key=other-1234",
                "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234#fragment",
                "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example%2d1234",
                "https://open.feishu.cn/open-apis/bot/v2/hook/example-1234?key=example-1234"
        }) assertNull(WebhookProvider.detect(invalid));
    }
    @Test public void wecomLimitCountsUTF8Bytes() {
        String text = String.join("", java.util.Collections.nCopies(1000, "中文🙂"));
        String bounded = WebhookProvider.WECOM.boundedText(text);
        assertTrue(bounded.getBytes(StandardCharsets.UTF_8).length <= 2048);
        assertTrue(bounded.endsWith("（文字过长，已截断）"));
        assertEquals("短消息", WebhookProvider.WECOM.boundedText("短消息"));
        assertEquals(text, WebhookProvider.FEISHU.boundedText(text));
    }
}
