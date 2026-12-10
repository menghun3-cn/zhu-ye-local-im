# Agent Note: The site contact menu adds a WeChat group

Status: implemented

## Problem

The only community entry — in the app's My page and in the site's 联系 dropdown — was the QQ group. Users who prefer WeChat had no route to the project community, and the app card's summary ("打开 QQ 交流群页面") described the tap instead of naming the destination.

## Decision

The site's 联系 dropdown gains a second item, 微信群, linking to `https://contact.menghun3.cc`; the narrow-screen menu mirrors the same two entries, each titled by group name. The app card's summary is shortened to name the destination directly: `myCardFeedbackSummary` is now 「QQ交流群」 in Chinese and `QQ group` in English. The QQ group URL in `my_page.dart` and the widget test that pins it are unchanged.

## Alternatives considered

**Link the WeChat group from the app too.** Rejected for now: the request covered the site's contact menu; adding a second card or a chooser would need a new in-app surface decision, and one community link per platform keeps the My card list short.

**Keep the longer summary phrasing.** Rejected: the card title already says 「反馈问题或建议」, so the summary's job is to name where the tap goes; 「QQ交流群」 does that in fewer words.

**A separate 联系 page on the site.** Rejected: the dropdown already exists for exactly this purpose; a page would add a navigation hop for two links.

## Consequences

- Mobile readers reach both groups through the same flat menu items as desktop readers.
- `contact.menghun3.cc` is an external short-link page outside this repository; if it moves, only `site/index.html` needs the new address.
- Both entries carry 「反馈问题或建议」 as their description; the QQ and WeChat groups are parallel feedback channels.
