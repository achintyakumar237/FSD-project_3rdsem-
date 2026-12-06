# Accessibility

Restaurant IMS aims to meet **WCAG 2.2 level AA**, the standard most accessibility laws refer to (including India's Rights of Persons with Disabilities Act guidelines and the EU's EN 301 549).

## What was checked (version 1.8.0)

Every screen was checked in **light and dark mode**: sign-in, sign-up, all receptionist and kitchen pages, the order pop-up, every manager tab, and the manager's dialogs.

| Check | WCAG | Result |
|---|---|---|
| Text contrast at least 4.5:1 (3:1 for large text), measured against the real background | 1.4.3 | Pass, both themes |
| Every input, list and button has a name a screen reader can read | 1.3.1, 4.1.2 | Pass |
| Everything works with the keyboard alone, with a visible focus outline | 2.1.1, 2.4.7 | Pass |
| "Skip to main content" link as the first Tab stop | 2.4.1 | Pass |
| Pop-ups are announced as dialogs; focus moves in, stays in, Escape closes, focus returns | 2.4.3, 4.1.2 | Pass |
| Messages and errors are announced (live regions, `role="alert"`) | 4.1.3 | Pass |
| Page language set; each screen has a main region and a top heading | 3.1.1, 1.3.1 | Pass |
| Click/tap targets at least 24 × 24 px | 2.5.8 | Pass |
| Works at 320 px wide (400% zoom) without sideways scrolling | 1.4.10 | Pass |
| Zoom with Ctrl + / Ctrl − / Ctrl 0 (View menu) | 1.4.4 | Pass |
| Colour is never the only signal (badges and alerts always have words) | 1.4.1 | Pass |
| Animations turned off when Windows "Show animations" is off | 2.3.3 | Pass |
| Hints under form fields are read with the field (`aria-describedby`) | 1.3.1 | Pass |

## Fixed in 1.8.0
- The order pop-up on the receptionist and kitchen screens wasn't a dialog for screen readers, didn't take focus and didn't close with Escape.
- The Inventory page's search box and status filter had no readable names.
- The sign-in page had no main region or top heading.
- The "View all" link and the manager's title link were smaller than 24 px.
- Pages scrolled sideways at 320 px wide.
- In dark mode, the blue and red text and the count badges were slightly below the contrast minimum.
- Checkbox focus outlines were hidden.
- Decorative navigation icons were read out by screen readers.
- Toast messages could be missed by screen readers.

## Still to check by hand
Automated checks can't judge everything. Before release, also:
1. Use the app with **NVDA** (free) or **Windows Narrator** (Ctrl + Win + Enter) on each role.
2. Use it with **Windows High Contrast / Contrast themes** turned on.
3. Use it with **Windows text size at 150–200%** (Settings → Accessibility → Text size).
4. Check with real users, if possible.

## Known limits
- The date pickers are the ones built into Windows/Chromium; they work with the keyboard and screen readers but their look can't be themed.
- Count badges in the manager's navigation (e.g. "Batches 4") are read as part of the link name.
