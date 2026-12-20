#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
client=${1:?Pass the Forge 1.20.1 SRG client jar}
agent=${2:-$tmp/patch.jar}
if [[ $# -lt 2 ]]; then
  javac -d "$tmp" JavaApp/src/patchjna_agent/net/kdt/patchjna/PatchJNAAgent.java
  echo 'Premain-Class: net.kdt.patchjna.PatchJNAAgent' > "$tmp/manifest"
  jar cfm "$agent" "$tmp/manifest" -C "$tmp" net
fi
cat >"$tmp/Icon.java" <<'JAVA'
import com.mojang.blaze3d.platform.MacosUtil;
public class Icon {
    public static void main(String[] args) throws Exception {
        MacosUtil.m_247671_(() -> { throw new AssertionError("desktop icon requested"); });
        System.out.println("PASS: Forge 1.20.1 SRG icon call skipped without JNA");
    }
}
JAVA
javac -proc:none -cp "$client" -d "$tmp" "$tmp/Icon.java"
java -Xverify:all -javaagent:"$agent" -cp "$tmp:$client" Icon
