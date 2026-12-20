#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
jar=${1:?Pass FML loader-10.0.36.jar}
cat >"$work/Check.java" <<'JAVA'
import java.util.jar.*;
import java.nio.file.*;
import net.kdt.patchjna.PatchJNAAgent;
class Check {
 public static void main(String[] args) throws Exception {
  String name="net/neoforged/fml/loading/ImmediateWindowHandler";
  try (JarFile jar=new JarFile(args[0])) {
   byte[] b=jar.getInputStream(jar.getEntry(name+".class")).readAllBytes();
   PatchJNAAgent agent=new PatchJNAAgent();
   assert agent.transform(null,name,null,null,b)==b;
   System.setProperty("pocketj.neo.vanillaSplash","true");
   assert agent.transform(null,"other",null,null,b)==b;
   byte[] out=agent.transform(null,name,null,null,b);
   assert out!=b && out.length==b.length;
   assert agent.transform(null,name,null,null,out)==out;
   Files.write(Path.of(args[1]),out);
  }
 }
}
JAVA
javac -d "$work" JavaApp/src/patchjna_agent/net/kdt/patchjna/PatchJNAAgent.java "$work/Check.java"
java -ea -cp "$work" Check "$jar" "$work/ImmediateWindowHandler.class"
javap -c -p "$work/ImmediateWindowHandler.class" > "$work/code"
grep -q '39: iconst_0' "$work/code"
grep -q 'ImmediateWindowProvider not loading because splash screen is disabled' "$work/code"
echo 'PASS: FML 10.0.36 uses disabled-display branch only with opt-in'
