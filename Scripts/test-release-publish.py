#!/usr/bin/env python3
"""Simulate recovery of a draft release with a numeric ID, without network access."""
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

SCRIPTS = pathlib.Path(__file__).resolve().parent
FAKE = r'''#!/usr/bin/env python3
import hashlib,json,os,pathlib,sys,urllib.parse
args=sys.argv[1:]
tool=pathlib.Path(sys.argv[0]).name
state_path=pathlib.Path(os.environ["FAKE_STATE"])
s=json.loads(state_path.read_text())
def save(): state_path.write_text(json.dumps(s))
def value(key): return args[args.index(key)+1]
def fail(): raise SystemExit("unexpected " + tool + " " + repr(args))
if tool=="git":
    if args[0]=="ls-remote":
        if s.get("tag"): print(s["tag"]+"\trefs/tags/stable-latest")
    elif args[0]=="push": s["tag"]="a"*40;save()
    else: fail()
elif tool=="curl":
    sys.stdin.read()
    url=urllib.parse.urlparse(args[-1])
    assert url.netloc=="uploads.github.com" and "/releases/42/assets" in url.path
    name=urllib.parse.parse_qs(url.query)["name"][0]
    if s.get("fail_upload"): raise SystemExit(22)
    data=pathlib.Path(value("--data-binary")[1:]).read_bytes()
    assert name not in s["assets"]
    s["assets"][name]={"id":100+len(s["assets"]),"size":len(data),"digest":"sha256:"+hashlib.sha256(data).hexdigest()}
    save()
elif tool=="gh":
    assert args[0]=="api", "no tag-based CLI commands allowed"
    endpoint=next(a for a in args if a.startswith("repos/"))
    jq=value("--jq") if "--jq" in args else ""
    method=value("--method") if "--method" in args else "GET"
    if endpoint.endswith("/git/ref/heads/main"): print("a"*40)
    elif endpoint.endswith("/releases?per_page=100"):
        if ".assets[].name" in jq:
            if not s["draft"]: print("\n".join(s["assets"]))
        elif s.get("exists",True): print(42)
    elif endpoint.endswith("/releases") and method=="POST":
        assert not s.get("exists",True)
        s["exists"]=True; s["draft"]=True;save();print(42)
    elif endpoint.endswith("/releases/42/assets?per_page=100"):
        for n,a in s["assets"].items():
            print(n if jq==".[].name" else "\t".join(map(str,[a["id"],n,a["size"],"uploaded",a["digest"]])))
    elif endpoint.endswith("/releases/42") and method=="PATCH":
        assert "draft=false" in args and "prerelease=false" in args and "make_latest=true" in args
        assert "SIMAI-update-build-163.json" in s["assets"] and s["tag"]=="a"*40
        s["draft"]=False;save();print("published")
    elif endpoint.endswith("/releases/42"): print("stable-latest")
    elif endpoint.endswith("/releases/tags/stable-latest"):
        assert not s["draft"];print(42)
    else: fail()
else: fail()
'''

class PublishTests(unittest.TestCase):
    def exercise(self, exists=True, fail_upload=False):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp)
            (root/"Scripts").mkdir(); (root/"dist").mkdir(); (root/"bin").mkdir()
            for name in ("prune-dev-latest.sh","release-inventory.py"):
                shutil.copy(SCRIPTS/name,root/"Scripts"/name)
            dist=root/"dist"
            data=b"bundle"; digest=hashlib.sha256(data).hexdigest()
            (dist/f"SIMAI-file-{digest}.bin").write_bytes(data)
            entries=[dict(kind="file",path=p,size=len(data),sha256=digest,mode=m) for p,m in (
                ("Contents/Info.plist",420),("Contents/MacOS/SIMAIAssistant",493),
                ("Contents/_CodeSignature/CodeResources",420))]
            (dist/"SIMAI-update-manifest.json").write_text(json.dumps(dict(schema=1,version="0.5.46",
                build=163,bundleIdentifier="com.simai.assistant",architecture="arm64",entries=entries)))
            mac="SIM-AI-Assistant-v0.5.46-macos-arm64.zip"; android="SIMAI-Companion-v0.3.64-debug.apk"
            for n in (mac,mac+".sha256",android,android+".sha256","SIMAI-Audio-Probe.jar","SIMAI-Android-Signing.txt"):
                (dist/n).write_bytes(b"test")
            for n in ("gh","git","curl"):
                f=root/"bin"/n; f.write_text(FAKE);f.chmod(0o755)
            state=root/"state.json";state.write_text(json.dumps(dict(exists=exists,draft=True,assets={},fail_upload=fail_upload)))
            env=dict(os.environ,PATH=str(root/"bin")+os.pathsep+os.environ["PATH"],FAKE_STATE=str(state),
                GITHUB_REPOSITORY="test/repo",GITHUB_SHA="a"*40,GH_TOKEN="fake",MAC_VERSION="0.5.46",
                ANDROID_VERSION="0.3.64",MAC_PACKAGE=mac,ANDROID_PACKAGE=android,SIMAI_RELEASE_TAG="stable-latest")
            result=subprocess.run(["bash","Scripts/prune-dev-latest.sh"],cwd=root,env=env,capture_output=True,text=True)
            final=json.loads(state.read_text())
            if fail_upload:
                self.assertNotEqual(result.returncode,0)
                self.assertTrue(final["draft"])
            else:
                self.assertEqual(result.returncode,0,result.stdout+result.stderr)
                self.assertFalse(final["draft"])
                self.assertEqual(len(final["assets"]),9)
                result=subprocess.run(["bash","Scripts/prune-dev-latest.sh"],cwd=root,env=env,capture_output=True,text=True)
                self.assertEqual(result.returncode,0,result.stdout+result.stderr)
                self.assertEqual(json.loads(state.read_text()),final)
    def test_existing_draft(self): self.exercise()
    def test_create_draft(self): self.exercise(exists=False)
    def test_failed_upload_keeps_draft(self): self.exercise(fail_upload=True)

if __name__=="__main__": unittest.main()
