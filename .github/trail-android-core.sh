#!/usr/bin/env bash
# The upstream 6.0.0 archives were removed. Keep the exact native libraries
# shipped with Trail 6.0.1 and generate only their Java bindings.
set -euo pipefail
out="$PWD/android/app/libs"
mkdir -p "$out"
core=$(git rev-parse HEAD:hiddify-core)
test "$core" = e2975bc3daf6a7571623637deebd9beb54fcfaba
work=$(mktemp -d)
cd "$work"
curl --fail --location --retry 4 -o trail.apk https://github.com/Anchifa/hiddify-app/releases/download/v6.0.1/Hiddify-Android-universal.apk
echo 'e385259c994982f4bfe3dd51fb1aa8b6c854e056608878d7c3da16bf0bd0c2cb  trail.apk' | sha256sum -c -
mkdir aar
for abi in arm64-v8a armeabi-v7a x86_64; do
  mkdir -p "aar/jni/$abi"
  unzip -p trail.apk "lib/$abi/libhiddify-core.so" > "aar/jni/$abi/libhiddify-core.so"
done
git init -q source
cd source
git fetch --depth 1 https://github.com/hiddify/hiddify-core.git "$core"
git checkout -q --detach "$core"
git -c url.https://github.com/.insteadOf=git@github.com: submodule update --init --recursive --depth 1 --jobs 4
go install github.com/sagernet/gomobile/cmd/gobind@v0.1.11
tags=$(make -s print-TAGS)
GOOS=android CGO_ENABLED=1 "$(go env GOPATH)/bin/gobind" -lang=go,java -outdir="$work/gen" -tags="$tags" -javapkg=com.hiddify.core -libname=hiddify-core github.com/sagernet/sing-box/experimental/libbox github.com/hiddify/hiddify-core/platform/mobile
cd "$work"
# gobind may silently omit constants imported from a missing nested module.
grep -q DNSModeDisabled gen/java/com/hiddify/core/libbox/Libbox.java
mkdir classes headers
find gen/java -name '*.java' > files
javac -encoding UTF-8 -source 8 -target 8 -classpath "$ANDROID_HOME/platforms/android-36/android.jar" -d classes -h headers @files
# Reject a mismatch before packaging or signing the APK.
grep -hoE 'Java_[a-zA-Z0-9_]+' headers/*.h | sort -u > required
test -s required
for lib in aar/jni/*/*.so; do
  nm -D --defined-only "$lib" | awk '{print $NF}' | sort -u > exported
  comm -23 required exported > missing
  if test -s missing; then head missing; exit 1; fi
done
jar cf aar/classes.jar -C classes .
cd aar
echo '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="go.libbox.gojni"><uses-sdk android:minSdkVersion="21"/></manifest>' > AndroidManifest.xml
printf '%s\n' '-keep class go.** { *; }' '-keep class com.hiddify.core.** { *; }' > proguard.txt
touch R.txt
zip -qr "$out/hiddify-core.aar" .
