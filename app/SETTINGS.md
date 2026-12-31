# Settings layout and components

Use [Appearance](lib/widgets/profile/appearance_settings_section.dart) as the
visual reference for Settings, including nested pages. Compare the page title
and the outer edges of the first row or card. A card title and a row label have
different internal padding.

## Page layout

[ProfilePage](lib/pages/profile_page.dart) owns the breakpoint, navigation,
safe area, title, scrolling, width and page padding. Give it content without a
second scaffold, scroll view, title, back button or outer padding.

| | Compact, below `Breakpoints.desktopSmall` | Wide, from `Breakpoints.desktopSmall` |
| --- | --- | --- |
| Navigation | Settings index opens a page with `AppPageBar` and `AppBackButton` | Keep the sidebar visible and the parent section selected |
| Title | Show once in the app bar | Use the panel's `headlineMedium` title followed by `Spacing.md` |
| Content | Flat rows in the page list | Top-left aligned column, at most 600 logical pixels wide |
| Insets | `Spacing.md` on each side, `sm` above, `lg` below | `Spacing.lg` on each side and below, `md` above |
| Groups | Start a single group directly with its first row. Use `SettingsSectionHeader` for distinct groups such as Reader preferences and Statistics | Use one `SettingsCard` per group with `Spacing.lg` between cards. Omit a card title that would repeat the page title |

Use [design tokens](lib/themes/design_tokens.dart) when composing groups.
The current breakpoint is 840 logical pixels. The shell already applies the
insets above. Keep the first row or card flush with the content bounds.
Leave `Spacing.sm` between a group heading and its first row on both layouts.
If the group starts with an outlined field, allow `Spacing.md` in total so the
floating label has room above the border.

## Choose a component

| Need | Reuse |
| --- | --- |
| Top-level section | Add a `ProfileSection`, wire the index and sidebar, and pass the shell's `isDesktop` to the section. Use `showHeader: false` where supported |
| Nested list | Pass `section` and `detail` to `ProfilePage`. Supply a page title, optional wide card title and rows. The shell chooses the compact list or wide card |
| Navigation or picker | [SettingsRow](lib/widgets/settings/settings_row.dart) with `label`, optional `value` and `onTap`. The row supplies the chevron. Use [showProfilePickerSheet](lib/widgets/profile/profile_picker_sheet.dart) for a list of choices |
| Read-only value | `SettingsRow` with `value`, `showChevron: false` and no tap handler |
| Status or action | Use `SettingsRow.trailing` for the indicator, button or menu. Keep the row's standard label, padding and touch target |
| Boolean preference | `SettingsToggleRow` makes the label and switch one control. Preserve keyboard focus and semantics without ripple, pressed or hover overlays |
| Group heading or card | [SettingsSectionHeader and SettingsCard](lib/widgets/settings/settings_section.dart) own typography, spacing, border and radius |

For a nested list, follow [Dictionaries](lib/pages/dictionaries_page.dart).
The compact page starts with the first dictionary. The wide page places the
same rows in a Downloads card.

```dart
return ProfilePage(
  section: ProfileSection.reading,
  detail: (title: 'Dictionaries', cardTitle: 'Downloads', rows: rows),
);
```

## Navigation and loading

- Register settings routes under `/profile` in [app_router.dart](lib/config/app_router.dart)
  with `NoTransitionPage`. Use `AppMotion` for dialogs and sheets so e-ink
  and reduced-motion preferences apply.
- Open the destination immediately. Show the title and known rows on the first
  frame, including on direct entry with an empty cache. Keep row order stable.
- Update the affected value or action in place. Reserve enough trailing space
  for its widest state so labels wrap consistently. Show progress, errors and
  retry actions beside the affected item. Avoid page-wide loading screens
  and animations that replace the list when a check finishes.

## Verify a change

[Profile tests](test/pages/profile_page_test.dart) check compact content insets
and wide title and card alignment across sections. For a nested page, follow
the [dictionary tests](test/pages/dictionaries_page_test.dart). Compare with
Appearance on the first frame, hold the asynchronous check open, then verify
row bounds again after it completes. Check narrow screens with enlarged text,
keyboard focus, dark and e-ink themes, and Back navigation.

Run from the repository root.

```sh
tools/papyrus test client -- test/pages/profile_page_test.dart test/pages/dictionaries_page_test.dart test/widgets/profile
```
