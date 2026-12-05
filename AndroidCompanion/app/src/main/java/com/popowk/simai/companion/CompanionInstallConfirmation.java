package com.popowk.simai.companion;

/** Identical conservative scanner to the macOS ADB installer.
 * It returns a single candidate only for a normal system installer question.
 * Never accept risk, authentication, permission or other security dialogs. */
final class CompanionInstallConfirmation {
    private CompanionInstallConfirmation() {}
    static final String SCANNER = """
set -eu
focus="$(dumpsys window windows | grep -m 1 'mCurrentFocus=' || true)"
pkg="$(printf '%s\\n' "$focus" | sed -n 's/.* u[0-9][0-9]* \\([A-Za-z0-9_.]*\\)\\/.*/\\1/p')"
case "$pkg" in
  com.android.packageinstaller|com.google.android.packageinstaller|com.vivo.packageinstaller|com.bbk.packageinstaller) ;;
  *) exit 0 ;;
esac
[ "$(pm list packages -s "$pkg" | grep -Fx "package:$pkg" || true)" = "package:$pkg" ] || exit 0
umask 077
f="/data/local/tmp/simai-install-confirm-$$.xml"
trap 'rm -f "$f"' EXIT
uiautomator dump --compressed "$f" >/dev/null 2>&1 || exit 0
[ -f "$f" ] || exit 0
[ "$(wc -c < "$f")" -le 65536 ] || exit 0
nodes="$(tr '>' '\\n' < "$f" | grep -F "package=\\"$pkg\\"" || true)"
printf '%s\\n' "$nodes" | grep -Fq 'text="SIM AI Companion"' || exit 0
# Never tap a security dialog. Report only a fixed status for the known app.
if printf '%s\\n' "$nodes" | grep -Ei 'text="[^"]*(风险|警告|安全验证|密码|未知来源|身份验证|权限|阻止|风险提示|risk|warning|password|unknown source|verify your identity|blocked|permission)[^"]*"' >/dev/null; then echo MANUAL_CONFIRMATION; exit 0; fi
# A non-standard question is never an automatic click candidate.
printf '%s\\n' "$nodes" | grep -Eiq 'text="((是否(要|确认)?|您?要)(安装|更新)(此|该)应用(的更新)?(吗)?[？?]?|Do you want to install this (app|application)\\?|Do you want to update this (app|application)\\?|Do you want to install an update to this existing application\\?.*)"' || exit 0
btn="$(printf '%s\\n' "$nodes" | grep -Ei 'text="(安装|更新|继续安装|Install|Update|Continue installing)"' | grep -F 'class="android.widget.Button"' | grep -F 'clickable="true"' | grep -F 'enabled="true"' || true)"
[ -n "$btn" ] && [ "$(printf '%s\\n' "$btn" | wc -l)" -eq 1 ] || exit 0
bounds="$(printf '%s\\n' "$btn" | sed -n 's/.*bounds="\\[\\([0-9][0-9]*\\),\\([0-9][0-9]*\\)\\]\\[\\([0-9][0-9]*\\),\\([0-9][0-9]*\\)\\]".*/\\1 \\2 \\3 \\4/p')"
set -- $bounds
[ "$#" -eq 4 ] || exit 0
[ "$1" -lt "$3" ] && [ "$2" -lt "$4" ] && [ "$3" -le 10000 ] && [ "$4" -le 10000 ] || exit 0
[ "$(dumpsys window windows | grep -m 1 'mCurrentFocus=' || true)" = "$focus" ] || exit 0
printf '%s %s %s\\n' "$pkg" "$((($1+$3)/2))" "$((($2+$4)/2))"
""";

    static boolean isInstaller(String pkg) {
        return "com.android.packageinstaller".equals(pkg) ||
                "com.google.android.packageinstaller".equals(pkg) ||
                "com.vivo.packageinstaller".equals(pkg) ||
                "com.bbk.packageinstaller".equals(pkg);
    }
}
