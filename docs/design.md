# Design direction

Threadboard is a dense working board, not a glass showcase. Keep the header
compact, content legible, and the most recent work easy to scan.

- Use native Liquid Glass for grouped, interactive navigation and controls on
  macOS 26+, with material fallbacks on macOS 14/15.
- Keep chat cards calm and substantially opaque. Avoid per-card refraction,
  nested glass surfaces, animated blur and perpetual decorative motion.
- Respect Reduce Motion and Reduce Transparency, system appearance, focus
  indicators, semantic colors and keyboard navigation.
- Use a restrained ice/cobalt palette, system typography and a single clear
  action hierarchy. Interaction feedback should be brief and purposeful.
- Website imagery and the interactive demo are fictional, self-contained data.
  Never connect the marketing site to a visitor's sessions or accounts.

## References consulted

- [Apple HIG: Materials](https://developer.apple.com/design/human-interface-guidelines/materials)
- [Apple: Applying Liquid Glass to custom views](https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views)
- [OpenAI SwiftUI Liquid Glass skill](https://github.com/openai/plugins/blob/main/plugins/build-ios-apps/skills/swiftui-liquid-glass/SKILL.md)
- [SwiftUI Expert skill](https://skills.sh/avdlee/swiftui-agent-skill/swiftui-expert-skill)
- [Grok Bot](https://x.ai/bot), [Raycast](https://www.raycast.com/) and [Things](https://culturedcode.com/things/) for product-led storytelling, restrained hierarchy and showing the workflow through an interactive example.

The public skills were consulted as implementation guidance, not installed as
project dependencies. The product design is original; no third-party product
screenshots, logos or site assets are copied.
