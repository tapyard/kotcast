# Kotcast

Приложение для подкастов на iPhone: звук, который не пропадает без сети, расшифровки прямо на телефоне, своя скорость и высота голоса для каждого подкаста. Без регистрации, рекламы и покупок, данные о слушателе не собираются.

A podcast app for iPhone. It plays from the file on the phone while the rest is still being loaded, so a lost connection does not stop the sound; it makes transcripts on the device and keeps a speed and a pitch for each podcast. No account, no ads, no purchases, no data collected.

Сайт и поддержка / site and support: https://dzamataev.github.io/kotcast/

## Build

iOS 18 or later, Xcode 26, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
cd ios && xcodegen
xcodebuild -scheme Kotcast -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```

For a phone set your own `DEVELOPMENT_TEAM` and bundle id in `ios/project.yml`. Tests of the packages run on the Mac: `scripts/test.sh`, or `scripts/test.sh Library` for one.

## What is where

- `ios/App`: the app and its screens.
- `ios/Packages/AudioCore`: player, fetcher, network, proxy.
- `ios/Packages/Library`: database, feeds, search, queue, import and export.
- `ios/Packages/Transcription`: speech recognition and voices.
- `ios/Packages/DesignSystem`: components in four themes, see its [README](ios/Packages/DesignSystem/README.md).
- `docs/kotcast-format.md`: the file `.kotcast` with everything the listener has made.

This repository gets one commit for each release; development goes on elsewhere. The UI tests need a demo library that is not published, because it holds covers of other people's podcasts.

## License

[MIT](LICENSE). The typeface Handjet is under the SIL Open Font License, its text is beside it.
