# Design resources for the polish phase

Collected 2026-12-22. Suggestions, not decisions: nothing here is installed or tested in this app.
Page layout and navigation come first (see the Parking lot in [PROGRESS.md](../PROGRESS.md)), then visual style.

## Direction

Notice-board look: pinned parchment cards, campaign tags, seat dots, original rather than copied
([HANDOFF.md](HANDOFF.md)). Cream backgrounds, serif headings and orange-brown accents are also the common
"AI-generated" look, so parchment needs deliberate choices: real texture, a distinctive heading
font, a stronger accent palette, and a colour per campaign.

## Use first

| Need | Resource | Notes for this app |
|---|---|---|
| Fonts | [Google Fonts](https://fonts.google.com) through `next/font` | One characterful heading font, one very readable body font. No font files to commit. |
| Interface icons | [Lucide](https://lucide.dev) or [Phosphor](https://phosphoricons.com) | Pick one and use it everywhere. |
| Fantasy icons | [Game-icons.net](https://game-icons.net) | Dice, swords, scrolls, classes. CC BY 3.0: credit the artists somewhere in the app. |
| Style references | [Refero Styles](https://styles.refero.design), [Mobbin](https://mobbin.com) | Look for event, booking and card-board layouts on phones. |
| Parchment and rod art | An AI image model, e.g. [Kie.ai](https://kie.ai) (pay per use) | For the recap scroll in HANDOFF.md section 7. Keep to its size target. |
| Design review | [Impeccable](https://github.com/pbakaus/impeccable) | Third-party Claude plugin. Review what it installs before adding it. |

## Use with care

- [React Bits](https://reactbits.dev): animated components. Choose the plain CSS versions, since the
  app has no Tailwind. MIT + Commons Clause: fine inside an app, not for resale. Keep the notice.
- [21st.dev](https://21st.dev): React components. Many assume Tailwind, so mostly useful for ideas
  unless Tailwind is adopted. Decide that when the style is settled.
- [Fontshare](https://www.fontshare.com), [Fontesk](https://fontesk.com): free fonts. This repo is
  public, and committing a font file can count as redistributing it. Check each licence first.

## Skip

- [Canvas UI](https://canvasui.dev): some effects rely on experimental browser features.

## Suggested order

1. Settle page structure.
2. Collect three to five reference screenshots, noting what is liked about each.
3. Define colours, fonts, spacing, buttons, cards and tags as CSS variables in `globals.css`,
   for both light and dark mode.
4. Try three different versions of one session card on a phone-sized screen. Pick one.
5. Apply it across the app, then build the static recap scroll.
6. Check contrast, 44px tap targets, keyboard use and `prefers-reduced-motion`.
