#!/bin/bash
# Опис компонента для IBus. linux/component.sh <тека з ibus-engine-perekladka> [версія]
DIR="${1:?тека}"; VER="${2:-0.1.0}"
cat <<XML
<?xml version="1.0" encoding="utf-8"?>
<component>
  <name>org.freedesktop.IBus.Perekladka</name>
  <description>Перекладка: укр/англ без перемикання розкладки</description>
  <exec>$DIR/ibus-engine-perekladka --ibus</exec>
  <version>$VER</version>
  <author>Perekladka</author>
  <license>MIT</license>
  <homepage>https://github.com/hzhurakovskyi/perekladka</homepage>
  <textdomain>perekladka</textdomain>
  <engines>
    <engine>
      <name>perekladka</name>
      <language>uk</language>
      <license>MIT</license>
      <author>Perekladka</author>
      <icon>$DIR/perekladka.svg</icon>
      <layout>us</layout>
      <longname>Перекладка</longname>
      <description>Слово, набране не в тій розкладці, на пробілі стає правильним</description>
      <symbol>Аa</symbol>
      <rank>0</rank>
    </engine>
  </engines>
</component>
XML
