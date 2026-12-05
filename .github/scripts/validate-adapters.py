#!/usr/bin/env python3
"""Fail if any generated or source adapter file does not parse. Needs PyYAML (preinstalled on ubuntu runners)."""
import json, os, sys, tomllib
import yaml

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
bad = 0
checked = 0
for top in (".agents", "agents-src", "rules-src", ".claude", ".codex", ".cursor", ".gemini", "dist", "examples", ".claude-plugin"):
    for dp, _, fs in os.walk(top):
        for fn in fs:
            f = os.path.join(dp, fn)
            try:
                text = open(f, encoding="utf-8").read()
                if fn.endswith((".md", ".mdc")) and text.startswith("---\n"):
                    head = text.split("---\n", 2)[1]
                    if fn.endswith(".mdc"):  # Cursor writes unquoted glob lists, which strict YAML rejects
                        head = "\n".join(l for l in head.splitlines() if not l.startswith("globs:"))
                    yaml.safe_load(head)
                elif fn.endswith((".yaml", ".yml")):
                    yaml.safe_load(text)
                elif fn.endswith(".toml"):
                    tomllib.loads(text)
                elif fn.endswith(".json"):
                    json.loads(text)
                else:
                    continue
                checked += 1
            except Exception as e:
                print(f"PARSE ERROR {f}: {e}")
                bad = 1
print(f"parsed {checked} adapter and manifest files")
if checked == 0:
    print("no files checked")
    bad = 1
sys.exit(bad)
