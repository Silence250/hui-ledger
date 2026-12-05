#!/usr/bin/env python3
"""App Store Connect 小助手：用 App Store Connect API 代你操作，需要你决定的地方弹对话框。

用法（在项目目录下）：
  python3 scripts/asc/asc.py setup        第一次用：填 API 密钥信息（只需一次）
  python3 scripts/asc/asc.py status       看看账号里的 App 和最近上传的版本处理好了没
  python3 scripts/asc/asc.py testflight   把你自己加进 TestFlight 内部测试（手机上就能装）
  python3 scripts/asc/asc.py bundle-id    登记一个新的 Bundle ID
  python3 scripts/asc/asc.py new-app      新建 App（API 不允许时，会打开网页并告诉你每一栏填什么）

密钥信息保存在 ~/.appstoreconnect/（不在项目里，不会被提交到 GitHub）。
只用 Python 自带模块 + 系统的 openssl，不需要安装任何东西。
"""
import base64
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

CONF_DIR = os.path.expanduser("~/.appstoreconnect")
CONF = os.path.join(CONF_DIR, "config.json")
API = "https://api.appstoreconnect.apple.com"
DEFAULT_BUNDLE = "com.chenxilin.HuiLedger"
TITLE = "App Store Connect 助手"


# ---------------- 对话框（macOS 自带的 osascript） ----------------

def _osa(script, *args):
    r = subprocess.run(["osascript", "-e", script, *args], capture_output=True, text=True)
    if r.returncode != 0:
        if "-128" in r.stderr:  # 用户点了「取消」
            print("已取消。")
            sys.exit(1)
        raise RuntimeError(r.stderr.strip())
    return r.stdout.strip()


def ask(prompt, default=""):
    """弹出输入框，返回填写的内容"""
    return _osa('on run argv\n'
                'display dialog (item 1 of argv) default answer (item 2 of argv) with title (item 3 of argv) '
                'buttons {"取消", "确定"} default button "确定"\n'
                'return text returned of result\nend run', prompt, default, TITLE)


def choose(prompt, options, default=None):
    """弹出列表让你选一个"""
    script = ('on run argv\n'
              'set opts to items 3 thru -1 of argv\n'
              'set r to choose from list opts with prompt (item 1 of argv) with title (item 2 of argv) '
              'default items {item 3 of argv} OK button name "确定" cancel button name "取消"\n'
              'if r is false then error number -128\n'
              'return item 1 of r\nend run')
    opts = list(options)
    if default in opts:
        opts.remove(default)
        opts.insert(0, default)
    return _osa(script, prompt, TITLE, *opts)


def confirm(message, ok="继续"):
    _osa('on run argv\n'
         'display dialog (item 1 of argv) with title (item 2 of argv) buttons {"取消", (item 3 of argv)} '
         'default button (item 3 of argv)\nend run', message, TITLE, ok)


def notify(message):
    _osa('on run argv\ndisplay dialog (item 1 of argv) with title (item 2 of argv) buttons {"好"} default button "好"\nend run',
         message, TITLE)


def choose_file(prompt):
    return _osa('on run argv\nreturn POSIX path of (choose file with prompt (item 1 of argv))\nend run', prompt)


# ---------------- API 密钥和请求 ----------------

def load_conf():
    if not os.path.exists(CONF):
        print("还没设置 API 密钥，先运行：python3 scripts/asc/asc.py setup")
        sys.exit(1)
    with open(CONF) as f:
        return json.load(f)


def _b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def _der_to_raw(der):
    """openssl 输出的 ECDSA 签名是 DER 格式，JWT 需要 r||s 各 32 字节"""
    assert der[0] == 0x30
    i = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert der[i] == 0x02
        n = der[i + 1]
        v = der[i + 2:i + 2 + n].lstrip(b"\x00")
        out += v.rjust(32, b"\x00")
        i += 2 + n
    return out


def make_token(conf):
    header = {"alg": "ES256", "kid": conf["key_id"], "typ": "JWT"}
    now = int(time.time())
    payload = {"iss": conf["issuer_id"], "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1"}
    signing = (_b64(json.dumps(header).encode()) + "." + _b64(json.dumps(payload).encode())).encode()
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", conf["key_path"]],
                         input=signing, capture_output=True, check=True).stdout
    return signing.decode() + "." + _b64(_der_to_raw(der))


def api(method, path, body=None, conf=None):
    conf = conf or load_conf()
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "Bearer " + make_token(conf),
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        try:
            errs = json.loads(e.read()).get("errors", [])
            msg = "；".join(f"{x.get('title')}: {x.get('detail')}" for x in errs)
        except Exception:
            msg = str(e)
        raise ApiError(e.code, msg)


class ApiError(Exception):
    def __init__(self, code, msg):
        super().__init__(f"HTTP {code}：{msg}")
        self.code = code


def find_app(bundle):
    data = api("GET", f"/v1/apps?filter[bundleId]={bundle}").get("data", [])
    return data[0] if data else None


# ---------------- 命令 ----------------

def cmd_setup():
    confirm("第一次使用需要一把 App Store Connect API 密钥（只需做一次）：\n\n"
            "1. 接下来会打开「用户和访问 → 集成 → App Store Connect API」页面\n"
            "2. 点「生成 API 密钥」（第一次要先点「请求访问」并同意）\n"
            "3. 名称随便填（如 HuiLedger 脚本），访问权限选「App 管理」\n"
            "4. 生成后点「下载 API 密钥」，得到 AuthKey_XXXX.p8（只能下载一次，请保管好）\n"
            "5. 回到这里，按提示填写页面上的 Issuer ID 和密钥 ID",
            ok="打开网页")
    subprocess.run(["open", "https://appstoreconnect.apple.com/access/integrations/api"])
    confirm("在网页上生成并下载好 .p8 文件后，点「继续」。", ok="继续")
    issuer = ask("Issuer ID（在密钥列表上方，形如 xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx）：").strip()
    key_id = ask("密钥 ID（Key ID，10 位左右的字母数字）：").strip()
    p8 = choose_file("选择刚下载的 AuthKey_XXXX.p8 文件")
    os.makedirs(CONF_DIR, mode=0o700, exist_ok=True)
    dest = os.path.join(CONF_DIR, os.path.basename(p8))
    shutil.copy(p8, dest)
    os.chmod(dest, 0o600)
    conf = {"issuer_id": issuer, "key_id": key_id, "key_path": dest}
    try:
        apps = api("GET", "/v1/apps?limit=50", conf=conf).get("data", [])
    except Exception as e:
        notify(f"密钥验证失败：{e}\n\n请检查 Issuer ID / 密钥 ID 是否填对，然后重新运行 setup。")
        sys.exit(1)
    with open(CONF, "w") as f:
        json.dump(conf, f, indent=2)
    os.chmod(CONF, 0o600)
    names = "、".join(a["attributes"]["name"] for a in apps) or "（还没有 App）"
    notify(f"设置成功！账号里的 App：{names}\n\n密钥保存在 {CONF_DIR}（不在项目里）。")


def cmd_status():
    for app in api("GET", "/v1/apps?limit=50").get("data", []):
        a = app["attributes"]
        print(f"■ {a['name']}  ({a['bundleId']})")
        builds = api("GET", f"/v1/builds?filter[app]={app['id']}&sort=-uploadedDate&limit=5").get("data", [])
        if not builds:
            print("   还没有上传过版本")
        for b in builds:
            ba = b["attributes"]
            state = {"PROCESSING": "苹果处理中", "VALID": "可以测试了", "FAILED": "处理失败", "INVALID": "无效"}.get(
                ba.get("processingState"), ba.get("processingState"))
            print(f"   build {ba['version']}  上传于 {ba['uploadedDate'][:16].replace('T', ' ')}  {state}")


def cmd_bundle_id():
    ident = ask("要登记的 Bundle ID：", DEFAULT_BUNDLE).strip()
    name = ask("描述（只能用英文字母、数字和空格）：", "Hui Ledger").strip()
    try:
        api("POST", "/v1/bundleIds", {"data": {"type": "bundleIds", "attributes": {
            "identifier": ident, "name": name, "platform": "UNIVERSAL"}}})
        notify(f"已登记 Bundle ID：{ident}")
    except ApiError as e:
        if e.code == 409:
            notify(f"{ident} 已经登记过了，不用再登记。")
        else:
            raise


def cmd_new_app():
    bundle = ask("App 的 Bundle ID：", DEFAULT_BUNDLE).strip()
    if find_app(bundle):
        notify(f"{bundle} 已经有 App 了，不用再建。")
        return
    name = ask("App 名称（显示在 App Store 上，不能和别人的重复）：", "汇账本").strip()
    lang = choose("主要语言：", ["日语 ja", "简体中文 zh-Hans", "英语 en-US"], "日语 ja").split()[-1]
    sku = ask("SKU（自己用的编号，随便填，以后不能改）：", "huiledger").strip()
    try:
        api("POST", "/v1/apps", {"data": {"type": "apps", "attributes": {
            "name": name, "bundleId": bundle, "primaryLocale": lang, "sku": sku}}})
        notify(f"已新建 App「{name}」。")
    except ApiError as e:
        # 苹果的 API 目前一般不允许新建 App，这时改为打开网页、把要填的内容告诉你
        lang_cn = {"ja": "日语", "zh-Hans": "简体中文", "en-US": "英语（美国）"}[lang]
        subprocess.run(["open", "https://appstoreconnect.apple.com/apps"])
        notify("苹果不允许脚本直接新建 App（" + str(e)[:80] + "），已为你打开网页。\n\n"
               "请点「+」→「新建 App」，按下面填写：\n"
               f"• 平台：iOS\n• 名称：{name}\n• 主要语言：{lang_cn}\n"
               f"• 套装 ID：{bundle}\n• SKU：{sku}\n• 用户访问权限：完全访问权限\n\n"
               "建好后点「好」，我来检查。")
        if find_app(bundle):
            notify("检查到 App 已建好 ✅")
        else:
            notify("还没检查到这个 App，建好后可以运行 status 再确认。")


def cmd_testflight():
    bundle = DEFAULT_BUNDLE
    app = find_app(bundle)
    if not app:
        notify(f"账号里还没有 {bundle} 的 App，先运行 new-app。")
        return
    app_id = app["id"]
    # 内部测试组（没有就建一个）
    groups = api("GET", f"/v1/apps/{app_id}/betaGroups").get("data", [])
    group = next((g for g in groups if g["attributes"].get("isInternalGroup")), None)
    if not group:
        gname = ask("内部测试组的名称：", "自己").strip()
        group = api("POST", "/v1/betaGroups", {"data": {"type": "betaGroups",
            "attributes": {"name": gname, "isInternalGroup": True, "hasAccessToAllBuilds": True},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}})["data"]
    # 把账号里的用户加进测试组（内部测试员必须是 App Store Connect 的用户）
    users = api("GET", "/v1/users?limit=50").get("data", [])
    if not users:
        notify("没读到账号里的用户（密钥权限可能不够，需要「App 管理」或「管理」）。")
        return
    label = {f"{u['attributes'].get('firstName','')} {u['attributes'].get('lastName','')} <{u['attributes']['username']}>": u
             for u in users}
    pick = choose("把谁加为 TestFlight 测试员？（用这个 Apple ID 登录 iPhone 上的 TestFlight）", list(label), list(label)[0])
    u = label[pick]["attributes"]
    try:
        api("POST", "/v1/betaTesters", {"data": {"type": "betaTesters",
            "attributes": {"email": u["username"], "firstName": u.get("firstName", ""), "lastName": u.get("lastName", "")},
            "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group["id"]}]}}}})
    except ApiError as e:
        if e.code != 409:
            raise
    notify(f"已把 {u['username']} 加进 TestFlight 内部测试组「{group['attributes']['name']}」。\n\n"
           "苹果处理完上传的版本后，iPhone 上的 TestFlight App 里就会出现汇账本，点「安装」即可。\n"
           "（处理进度可以运行 status 查看）")


COMMANDS = {"setup": cmd_setup, "status": cmd_status, "testflight": cmd_testflight,
            "bundle-id": cmd_bundle_id, "new-app": cmd_new_app}

if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        print(__doc__)
        sys.exit(1)
    try:
        COMMANDS[sys.argv[1]]()
    except ApiError as e:
        print("出错：", e)
        sys.exit(2)
