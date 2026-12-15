#!/bin/zsh
# 在全新的模拟器上截 App Store 图，中英文各一套，输出到 $1/en、$1/zh-Hans。
# $2 是机型，默认 iPhone 17 Pro（1206×2622）；iPad 截图传 "iPad Pro 13-inch (M5)"（2064×2752）。
# 截图内容见 Screenshots/Screenshots.swift；会在正式中枢上各注册一个用户。
set -euo pipefail
out=${${1:?用法：scripts/app-store-screenshots.sh <输出目录> [机型]}:A}  # 转成绝对路径：下面会 cd，测试进程也要写这个目录
device=${2:-iPhone 17 Pro}
cd "${0:A:h}/.."
xcodegen -q

for lang in en zh-Hans; do
  id=$(xcrun simctl create "Latch Shots $lang" "$device")
  xcrun simctl boot $id
  xcrun simctl spawn $id defaults write -g AppleLanguages -array $lang
  xcrun simctl spawn $id defaults write -g AppleLocale $([[ $lang == en ]] && echo en_US || echo zh_CN)
  xcrun simctl shutdown $id && xcrun simctl boot $id
  # 状态栏时间跟着真实时间走，和 App 里显示的锁定时间对得上
  (while true; do
    xcrun simctl status_bar $id override --time "$(date +%H:%M)" --dataNetwork wifi --wifiMode active \
      --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 2>/dev/null || true
    sleep 10
  done) &
  ticker=$!
  mkdir -p "$out/$lang"
  TEST_RUNNER_SHOT_DIR="$out/$lang" TEST_RUNNER_SHOT_LANG=$lang \
    xcodebuild test -project Latch.xcodeproj -scheme LatchScreenshots -destination "id=$id" -quiet || true
  kill $ticker
  xcrun simctl delete $id
done
ls "$out"/*
