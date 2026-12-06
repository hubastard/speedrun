#!/usr/bin/env bash
# Writes host/js/intl/data.json, the ICU data of flow scripts' Intl.DateTimeFormat, with
# IntlData.java and ICU4J 76.1 (the ICU of GraalJS 24.2): run it after changing either. Needs a
# JDK (17+) and curl; the jar is downloaded once into dev/intl/build.
set -euo pipefail
cd "$(dirname "$0")"
ICU=76.1
JAR=build/icu4j-$ICU.jar
mkdir -p build
if [[ ! -f $JAR ]]; then
  curl -fsSL -o "$JAR.part" "https://repo1.maven.org/maven2/com/ibm/icu/icu4j/$ICU/icu4j-$ICU.jar"
  mv "$JAR.part" "$JAR"
fi
javac -nowarn -cp "$JAR" -d build IntlData.java
java -cp "$JAR:build" IntlData ../../host/js/intl/data.json
